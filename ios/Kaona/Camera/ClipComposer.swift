import AVFoundation

/// A clip's kind as it is stored - "Video", "Slow motion 4×", "Time-lapse ×60" -
/// always in English, because the gallery tells slow motion and time-lapse
/// apart by it; and as it is shown, in the language of the moment.
enum ClipKind {
    static func display(_ kind: String) -> String {
        if kind.hasPrefix("Slow motion "), let factor = Int(kind.dropFirst("Slow motion ".count).dropLast()) {
            return String(localized: "Slow motion \(factor)×")
        }
        if kind.hasPrefix("Time-lapse ×"), let speed = Int(kind.dropFirst("Time-lapse ×".count)) {
            return String(localized: "Time-lapse ×\(speed)")
        }
        if kind == "Video" { return String(localized: "Video") }
        return kind
    }
}
import UIKit

/// How a clip is cut and timed: what is kept, and which part is slowed or sped.
///
/// Always relative to the clip it is applied to - the real-time recording a slow
/// motion was made from, or the library's original - so editing it again starts
/// from the whole of that clip rather than from an earlier cut of it.
struct ClipPlan: Codable, Equatable {
    /// Seconds of the source that are kept.
    var trimStart: Double
    var trimEnd: Double
    /// The part played at a different speed, in source seconds. Nil when the
    /// whole clip plays as filmed.
    var slowStart: Double?
    var slowEnd: Double?
    /// How many times longer that part plays: 4 is four times slower, 0.5 twice
    /// as fast.
    var factor: Double = 1
    /// Frames a second in the result; nil keeps the source's own.
    var playbackRate: Int?

    var hasSpeedChange: Bool {
        slowStart != nil && slowEnd != nil && abs(factor - 1) > 0.001
    }

    /// The whole clip, untouched.
    static func whole(_ duration: Double) -> ClipPlan {
        ClipPlan(trimStart: 0, trimEnd: duration)
    }

    /// Apple's shape for slow motion: a second at normal speed at each end - a
    /// fifth of the clip when it is short - and the middle slowed.
    static func slowMotion(duration: Double, factor: Double, ramp: Bool,
                           playbackRate: Int) -> ClipPlan {
        let edge = ramp && duration > 2 ? min(1.0, duration * 0.2) : 0
        return ClipPlan(trimStart: 0, trimEnd: duration,
                        slowStart: edge, slowEnd: duration - edge,
                        factor: factor, playbackRate: playbackRate)
    }

    /// How long the result plays.
    var resultDuration: Double {
        let kept = trimEnd - trimStart
        guard hasSpeedChange, let s = slowStart, let e = slowEnd else { return kept }
        let a = max(s, trimStart), b = min(e, trimEnd)
        return kept + max(0, b - a) * (factor - 1)
    }
}

/// Builds the composition a plan describes, plays it, and writes it out.
///
/// Slow motion is a time mapping on a composition, not a re-recording: the part
/// to slow is scaled, and the hardware encoder renders the result in seconds.
/// Its sound is kept where the clip plays at normal speed and left silent where
/// it is slowed - slowed eight times, a voice is a groan, which is why Apple's
/// camera fades it out there too.
enum ClipComposer {

    struct Built {
        let composition: AVMutableComposition
        let videoComposition: AVMutableVideoComposition
    }

    static func build(_ asset: AVAsset, plan: ClipPlan) async throws -> Built {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let duration = CMTimeGetSeconds(try await asset.load(.duration))
        let transform = try await track.load(.preferredTransform)
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first

        let start = max(0, min(plan.trimStart, duration))
        let end = max(start + 0.05, min(plan.trimEnd, duration))
        let kept = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 6000),
                               end: CMTime(seconds: end, preferredTimescale: 6000))

        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video,
                                                      preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CocoaError(.featureUnsupported) }
        try video.insertTimeRange(kept, of: track, at: .zero)
        video.preferredTransform = transform

        var audio: AVMutableCompositionTrack?
        if let audioTrack,
           let added = composition.addMutableTrack(withMediaType: .audio,
                                                   preferredTrackID: kCMPersistentTrackID_Invalid) {
            try added.insertTimeRange(kept, of: audioTrack, at: .zero)
            audio = added
        }

        if plan.hasSpeedChange, let s = plan.slowStart, let e = plan.slowEnd {
            let a = max(s, start), b = min(e, end)
            if b - a > 0.05 {
                let range = CMTimeRange(start: CMTime(seconds: a - start, preferredTimescale: 6000),
                                        duration: CMTime(seconds: b - a, preferredTimescale: 6000))
                let scaled = CMTimeMultiplyByFloat64(range.duration, multiplier: plan.factor)
                composition.scaleTimeRange(range, toDuration: scaled)
                // Silence where the clip is slowed down, sound where it is not.
                if let audio, plan.factor > 1 {
                    let slowed = CMTimeRange(start: range.start, duration: scaled)
                    audio.removeTimeRange(slowed)
                    audio.insertEmptyTimeRange(slowed)
                }
            }
        }

        let videoComposition = try await AVMutableVideoComposition
            .videoComposition(withPropertiesOf: composition)
        if let rate = plan.playbackRate {
            videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(rate))
        }
        return Built(composition: composition, videoComposition: videoComposition)
    }

    /// Something to play while editing - no rendering, the composition itself.
    static func playerItem(_ asset: AVAsset, plan: ClipPlan) async throws -> AVPlayerItem {
        let built = try await build(asset, plan: plan)
        let item = AVPlayerItem(asset: built.composition)
        item.videoComposition = built.videoComposition
        return item
    }

    /// Renders the plan to a file. Holds a little background time, so leaving
    /// the app straight after does not abandon it half-written.
    static func export(_ asset: AVAsset, plan: ClipPlan, to target: URL) async throws {
        let task = await MainActor.run {
            UIApplication.shared.beginBackgroundTask(withName: "Rendering a clip", expirationHandler: nil)
        }
        defer {
            Task { @MainActor in UIApplication.shared.endBackgroundTask(task) }
        }
        let built = try await build(asset, plan: plan)
        guard let session = AVAssetExportSession(asset: built.composition,
                                                 presetName: AVAssetExportPresetHEVCHighestQuality)
        else { throw CocoaError(.featureUnsupported) }
        session.videoComposition = built.videoComposition
        try? FileManager.default.removeItem(at: target)
        try await session.export(to: target, as: .mov)
    }
}
