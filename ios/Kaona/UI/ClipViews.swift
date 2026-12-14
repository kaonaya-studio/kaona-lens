import AVFoundation
import Photos
import SwiftUI
import UIKit

// MARK: - Playback

/// Plays one clip and reports where it is, for the gallery's own controls.
///
/// The system player was first used, and in a page of the gallery it came out
/// small, with a control bar squeezed to the width of the picture. This draws
/// the picture as large as the screen allows and puts the controls where a
/// thumb reaches them.
final class ClipPlayback: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var current: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var playing = false
    @Published var muted = false {
        didSet { player.isMuted = muted }
    }
    /// True while the scrubber is held, so the clock does not fight the thumb.
    var scrubbing = false

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    init() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            guard let self, !self.scrubbing else { return }
            self.current = CMTimeGetSeconds(time)
        }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    func load(_ item: AVPlayerItem?, keepingPosition: Bool = false) {
        let position = current
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        player.replaceCurrentItem(with: item)
        guard let item else { return }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            // Back to the start and stopped, as Photos does.
            self?.playing = false
            self?.player.seek(to: .zero)
            self?.current = 0
        }
        Task { @MainActor in
            let seconds = (try? await item.asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
            self.duration = seconds.isFinite ? seconds : 0
            if keepingPosition { self.seek(to: min(position, self.duration)) }
        }
    }

    func toggle() {
        if playing {
            player.pause()
        } else {
            if duration > 0, current >= duration - 0.05 { seek(to: 0) }
            player.play()
        }
        playing.toggle()
    }

    func pause() {
        player.pause()
        playing = false
    }

    func seek(to seconds: Double) {
        current = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 6000),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

/// The picture itself, drawn by an `AVPlayerLayer` at the size it is given.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}

/// Play, scrub, time, sound - one bar under the picture.
struct PlaybackBar: View {
    @ObservedObject var playback: ClipPlayback

    var body: some View {
        HStack(spacing: 12) {
            Button { playback.toggle() } label: {
                Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 34, height: 34)
            }
            Text(Self.time(playback.current))
                .font(.caption.monospacedDigit())
                .frame(width: 42, alignment: .leading)
            Slider(value: Binding(get: { playback.current },
                                  set: { playback.seek(to: $0) }),
                   in: 0...max(playback.duration, 0.1)) { editing in
                playback.scrubbing = editing
            }
            .tint(.yellow)
            Text("-" + Self.time(max(0, playback.duration - playback.current)))
                .font(.caption.monospacedDigit())
                .frame(width: 46, alignment: .trailing)
            Button { playback.muted.toggle() } label: {
                Image(systemName: playback.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.callout)
                    .frame(width: 30, height: 34)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    static func time(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Gallery page

/// A clip in the gallery: as large as the screen allows, controls underneath.
///
/// Paused when swiped away, so two clips never play over each other.
struct ClipDetail: View {
    let shot: CameraViewModel.Shot
    let isCurrent: Bool

    @StateObject private var playback = ClipPlayback()
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                PlayerLayerView(player: playback.player)
                if !playback.playing {
                    Image(systemName: "play.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 74, height: 74)
                        .background(.black.opacity(0.45), in: Circle())
                        .allowsHitTesting(false)
                }
                if !loaded { ProgressView().tint(.white) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { playback.toggle() }

            PlaybackBar(playback: playback)

            if let video = shot.video {
                Text(ClipKind.display(video.kind).uppercased() + " · " + PlaybackBar.time(video.duration))
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.bottom, 26)
            }
        }
        .task(id: shot.id) { reload() }
        .onChange(of: isCurrent) { _, current in
            if !current { playback.pause() }
        }
        .onChange(of: shot.video) { _, _ in reload() }
        .onDisappear { playback.pause() }
    }

    private func reload() {
        PhotoLibrary.playerItem(for: shot.assetID) { item in
            playback.load(item)
            loaded = true
        }
    }
}

// MARK: - Editing a clip

/// Cuts a clip, and for slow motion, moves and re-times the slowed part - as
/// in Photos, where a slow-motion clip's slow section is two handles on a bar.
///
/// Slow motion is re-timed from the real-time recording the app kept, so the
/// result is as smooth as the first render. Other clips are cut from the
/// library's original, and the edit is written back to the same item in Photos
/// - with Photos' own Revert still there to undo it.
struct ClipEditor: View {
    let shot: CameraViewModel.Shot
    let onSaved: (ShotStore.VideoNote) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var playback = ClipPlayback()

    @State private var input: PHContentEditingInput?
    @State private var base: AVAsset?
    @State private var plan = ClipPlan(trimStart: 0, trimEnd: 1)
    @State private var sourceDuration: Double = 1
    @State private var thumbnails: [UIImage] = []
    @State private var previewTask: Task<Void, Never>?
    @State private var saving = false
    @State private var message: String?

    private var sourceRate: Double? { shot.video?.sourceRate }
    /// Slow motion can be re-timed when its real-time recording was kept.
    private var retimable: Bool { sourceRate != nil && shot.sourceURL != nil }
    private var playbackRate: Int { plan.playbackRate ?? 30 }
    private var factors: [Int] {
        guard let sourceRate else { return [] }
        return [2, 4, 8].filter { Double($0) <= sourceRate / Double(playbackRate) + 0.01 }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                ZStack {
                    PlayerLayerView(player: playback.player)
                    if base == nil { ProgressView().tint(.white) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { playback.toggle() }

                PlaybackBar(playback: playback)

                timeline
                    .padding(.horizontal, 16)

                if retimable { speedControls.padding(.horizontal, 16) }

                Text(summary)
                    .font(.caption.monospaced())
                    .foregroundStyle(.white.opacity(0.6))
                if let message {
                    Text(message).font(.caption).foregroundStyle(.yellow)
                }
            }
            .padding(.bottom, 16)
            .background(Color.black)
            .navigationTitle(retimable ? String(localized: "Slow motion") : String(localized: "Trim"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(saving ? String(localized: "Saving…") : String(localized: "Save")) { save() }
                        .fontWeight(.semibold)
                        .disabled(saving || base == nil)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task { await load() }
        .onChange(of: plan) { _, _ in schedulePreview() }
    }

    // MARK: Timeline

    /// The clip as a strip of frames. Yellow brackets cut it; the bar below marks
    /// the slowed part, which slides and stretches with its two handles.
    private var timeline: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let x = { (t: Double) -> CGFloat in CGFloat(t / max(sourceDuration, 0.01)) * width }
            let t = { (x: CGFloat) -> Double in Double(min(max(x, 0), width) / max(width, 1)) * sourceDuration }

            VStack(spacing: 6) {
                ZStack(alignment: .leading) {
                    HStack(spacing: 0) {
                        ForEach(thumbnails.indices, id: \.self) { index in
                            Image(uiImage: thumbnails[index])
                                .resizable()
                                .scaledToFill()
                                .frame(width: width / CGFloat(max(thumbnails.count, 1)), height: 54)
                                .clipped()
                        }
                    }
                    .frame(width: width, height: 54, alignment: .leading)
                    .background(Color.white.opacity(0.08))

                    // Outside the cut, dimmed.
                    Rectangle().fill(.black.opacity(0.6))
                        .frame(width: x(plan.trimStart), height: 54)
                    Rectangle().fill(.black.opacity(0.6))
                        .frame(width: max(0, width - x(plan.trimEnd)), height: 54)
                        .offset(x: x(plan.trimEnd))

                    // The kept part, bracketed.
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.yellow, lineWidth: 3)
                        .frame(width: max(8, x(plan.trimEnd) - x(plan.trimStart)), height: 58)
                        .offset(x: x(plan.trimStart))
                        .allowsHitTesting(false)

                    handle(color: .yellow, height: 58)
                        .offset(x: x(plan.trimStart) - 11)
                        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                            let limit = (plan.slowStart ?? plan.trimEnd) - 0.2
                            plan.trimStart = min(max(0, t(value.location.x)), max(0, limit))
                            playback.seek(to: 0)
                        })
                    handle(color: .yellow, height: 58)
                        .offset(x: x(plan.trimEnd) - 11)
                        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                            let limit = (plan.slowEnd ?? plan.trimStart) + 0.2
                            plan.trimEnd = max(min(sourceDuration, t(value.location.x)),
                                               min(sourceDuration, limit))
                        })
                }
                .frame(height: 58)

                if retimable, let s = plan.slowStart, let e = plan.slowEnd, plan.factor > 1 {
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.12)).frame(height: 10)
                        Capsule().fill(Color.white)
                            .frame(width: max(6, x(e) - x(s)), height: 10)
                            .offset(x: x(s))
                        handle(color: .white, height: 26)
                            .offset(x: x(s) - 11)
                            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                                plan.slowStart = min(max(plan.trimStart, t(value.location.x)), e - 0.2)
                            })
                        handle(color: .white, height: 26)
                            .offset(x: x(e) - 11)
                            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                                plan.slowEnd = max(min(plan.trimEnd, t(value.location.x)), s + 0.2)
                            })
                    }
                    .frame(height: 26)
                }
            }
        }
        .frame(height: retimable ? 92 : 58)
    }

    private func handle(color: Color, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(color)
            .frame(width: 8, height: height)
            .frame(width: 22, height: height)   // a wider target than it looks
            .contentShape(Rectangle())
    }

    private var speedControls: some View {
        HStack(spacing: 8) {
            Text("Slower")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))
            ForEach([1] + factors, id: \.self) { factor in
                Button {
                    plan.factor = Double(factor)
                    if factor > 1, plan.slowStart == nil {
                        let middle = ClipPlan.slowMotion(duration: sourceDuration, factor: 1,
                                                         ramp: true, playbackRate: playbackRate)
                        plan.slowStart = middle.slowStart
                        plan.slowEnd = middle.slowEnd
                    }
                } label: {
                    Text(factor == 1 ? String(localized: "Off") : "\(factor)×")
                        .font(.system(size: 13, weight: .bold).monospaced())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Int(plan.factor.rounded()) == factor
                                        ? Color.white : .white.opacity(0.12),
                                    in: Capsule())
                        .foregroundStyle(Int(plan.factor.rounded()) == factor ? .black : .white)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }

    private var summary: String {
        var text = String(localized: "\(PlaybackBar.time(plan.trimEnd - plan.trimStart)) kept")
        if retimable, plan.hasSpeedChange {
            text += " · " + String(localized: "plays \(PlaybackBar.time(plan.resultDuration))")
        }
        return text
    }

    // MARK: Loading and saving

    private func load() async {
        input = await PhotoLibrary.clipEditingInput(for: shot.assetID)
        let asset: AVAsset?
        if retimable, let source = shot.sourceURL {
            asset = AVURLAsset(url: source)
        } else {
            asset = input?.audiovisualAsset
        }
        guard let asset else {
            message = String(localized: "This clip could not be opened.")
            return
        }
        let seconds = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 1
        sourceDuration = max(seconds, 0.1)

        if retimable, let saved = shot.video?.plan {
            plan = saved
        } else if let data = input?.adjustmentData?.data,
                  let saved = try? JSONDecoder().decode(ClipPlan.self, from: data) {
            plan = saved
        } else {
            plan = .whole(sourceDuration)
        }
        base = asset
        thumbnails = await Self.frames(of: asset, count: 10, duration: sourceDuration)
        schedulePreview()
    }

    /// The edited clip, played straight from the composition - no rendering
    /// until Save.
    private func schedulePreview() {
        guard let base else { return }
        previewTask?.cancel()
        let plan = self.plan
        previewTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled,
                  let item = try? await ClipComposer.playerItem(base, plan: plan),
                  !Task.isCancelled
            else { return }
            await MainActor.run { playback.load(item, keepingPosition: true) }
        }
    }

    private func save() {
        guard let base, let input,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [shot.assetID],
                                              options: nil).firstObject
        else {
            message = String(localized: "This clip cannot be edited.")
            return
        }
        saving = true
        playback.pause()
        let plan = self.plan
        Task {
            do {
                let output = PHContentEditingOutput(contentEditingInput: input)
                output.adjustmentData = PHAdjustmentData(
                    formatIdentifier: PhotoLibrary.clipEditFormat, formatVersion: "1",
                    data: try JSONEncoder().encode(plan))
                try await ClipComposer.export(base, plan: plan, to: output.renderedContentURL)
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest(for: asset).contentEditingOutput = output
                }
                var note = shot.video ?? ShotStore.VideoNote(duration: 0, kind: "Video")
                note.duration = plan.resultDuration
                note.plan = plan
                if retimable {
                    note.kind = plan.hasSpeedChange ? "Slow motion \(Int(plan.factor.rounded()))×"
                                                    : "Video"
                }
                Diagnostics.log(String(format: "clip edit: kept %.1f-%.1f s, %@ -> %.1f s",
                                       plan.trimStart, plan.trimEnd,
                                       plan.hasSpeedChange ? "\(Int(plan.factor))x slowed" : "no slowing",
                                       plan.resultDuration))
                await MainActor.run {
                    onSaved(note)
                    dismiss()
                }
            } catch {
                Diagnostics.log("clip edit failed: \(error.localizedDescription)")
                await MainActor.run {
                    saving = false
                    message = String(localized: "Could not save: \(error.localizedDescription)")
                }
            }
        }
    }

    static func frames(of asset: AVAsset, count: Int, duration: Double) async -> [UIImage] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        var images: [UIImage] = []
        for index in 0..<count {
            let time = CMTime(seconds: duration * (Double(index) + 0.5) / Double(count),
                              preferredTimescale: 600)
            if let cg = try? await generator.image(at: time).image {
                images.append(UIImage(cgImage: cg))
            }
        }
        return images
    }
}

// MARK: - Sharing

/// The system share sheet, for a file.
struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// A file URL, so a share sheet can be presented with `.sheet(item:)`.
struct SharedFile: Identifiable {
    let url: URL
    var id: String { url.path }
}
