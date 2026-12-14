import AVFoundation
import CoreImage
import CoreVideo

/// Writes processed frames to a movie file.
///
/// The look is baked in, which is a decision rather than a shortcut. Blackmagic's
/// app offers both - a display LUT over untouched Log, or the LUT burned into the
/// clip - and that choice is right for a tool whose users grade afterwards. Lumière
/// has spent its whole existence on the opposite promise: what the viewfinder shows
/// is what the file contains. A video mode that recorded something greyer than the
/// preview would be the one place in the app where that stopped being true.
///
/// Recording the neutral frame alongside would double the encoding work for a
/// second file nobody asked for; if grading later turns out to matter, that is the
/// shape it should take, and it can be added without disturbing this.
///
/// The frames are the *same* ones the preview draws. The pipeline already runs over
/// every frame at roughly 1600 pixels across - which is 1080p in all but name - so
/// recording costs one render and one encode per frame rather than a second colour
/// pass. That is the whole reason this is affordable at all.
final class VideoRecorder {

    enum State { case idle, recording, finishing }

    private(set) var state: State = .idle
    private(set) var startedAt: CMTime = .zero

    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var size: CGSize = .zero
    private var sessionStarted = false
    /// Frames written, and frames the encoder was not ready for.
    private var written = 0
    private var refused = 0

    private let context: CIContext
    private let colorSpace: CGColorSpace

    /// Where the clip is being written. Handed over when it finishes.
    private(set) var url: URL?

    init(context: CIContext, colorSpace: CGColorSpace) {
        self.context = context
        self.colorSpace = colorSpace
    }

    /// Fixed at the first frame and held for the clip.
    ///
    /// A movie file has one set of dimensions. The aspect-ratio control can be moved
    /// while recording, and if the writer followed it the file would be malformed
    /// from that frame on - so the shape is settled here and later frames are fitted
    /// into it.
    func start(width: CGFloat, height: CGFloat, frameRate: Int, hasAudio: Bool) -> Bool {
        guard state == .idle else { return false }

        // Even dimensions: H.264 and HEVC encode in macroblocks and an odd edge is
        // rejected outright by the encoder rather than rounded for you.
        let w = Int(width.rounded(.down)) & ~1
        let h = Int(height.rounded(.down)) & ~1
        guard w >= 16, h >= 16 else { return false }
        size = CGSize(width: w, height: h)

        let directory = FileManager.default.urls(for: .documentDirectory,
                                                 in: .userDomainMask)[0]
        let target = directory.appendingPathComponent("clip-\(Int(Date().timeIntervalSince1970)).mov")
        try? FileManager.default.removeItem(at: target)

        guard let writer = try? AVAssetWriter(outputURL: target, fileType: .mov) else {
            Diagnostics.log("video: could not open a writer at \(target.lastPathComponent)")
            return false
        }

        // A bitrate scaled to the frame, not a constant. Ten megabits at 1080p is
        // about what a phone shoots; grain in particular is expensive to encode
        // because it is noise by construction, and starving it turns it to mush.
        let bitrate = Int(Double(w * h) * Double(frameRate) * 0.16)

        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: frameRate,
            ],
        ]
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else {
            Diagnostics.log("video: writer refused the video input")
            return false
        }
        writer.add(video)

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: video,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ])

        if hasAudio {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 1,
                AVSampleRateKey: 44_100,
                AVEncoderBitRateKey: 128_000,
            ])
            audio.expectsMediaDataInRealTime = true
            if writer.canAdd(audio) {
                writer.add(audio)
                audioInput = audio
            }
        }

        guard writer.startWriting() else {
            Diagnostics.log("video: startWriting failed - \(writer.error?.localizedDescription ?? "?")")
            return false
        }

        self.writer = writer
        self.videoInput = video
        self.adaptor = adaptor
        self.url = target
        sessionStarted = false
        state = .recording
        Diagnostics.log("video: recording \(w)x\(h) at \(bitrate / 1_000_000) Mb/s, audio=\(hasAudio)")
        return true
    }

    /// One processed frame. Called on the video queue.
    ///
    /// Returns what it rendered, and that return value is the difference between a
    /// video mode that runs and one that stutters. A `CIImage` is a recipe, not a
    /// picture: handing the same one to the recorder and then to the preview
    /// evaluates the entire colour pipeline **twice per frame**. At 4K that is a
    /// second pass over 8.3 megapixels thirty times a second, for a picture that had
    /// already been computed and thrown away.
    ///
    /// The caller shows this buffer instead.
    @discardableResult
    func append(_ image: CIImage, at time: CMTime) -> CVPixelBuffer? {
        guard state == .recording,
              let writer, let videoInput, let adaptor,
              writer.status == .writing
        else { return nil }

        if !sessionStarted {
            writer.startSession(atSourceTime: time)
            startedAt = time
            sessionStarted = true
        }

        // Dropped rather than queued when the encoder is behind. A recorder that
        // buffers frames it cannot encode grows without bound and is killed for it;
        // a dropped frame is a fractional stutter nobody sees.
        guard videoInput.isReadyForMoreMediaData,
              let pool = adaptor.pixelBufferPool
        else {
            refused += 1
            return nil
        }

        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
                == kCVReturnSuccess,
              let buffer
        else { return nil }

        // Aspect-fill into the fixed frame, matching what the viewfinder draws.
        let dest = CGRect(origin: .zero, size: size)
        let scale = max(dest.width / image.extent.width, dest.height / image.extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let centred = scaled.transformed(by: CGAffineTransform(
            translationX: (dest.width - scaled.extent.width) / 2 - scaled.extent.origin.x,
            y: (dest.height - scaled.extent.height) / 2 - scaled.extent.origin.y))

        context.render(centred, to: buffer, bounds: dest, colorSpace: colorSpace)
        adaptor.append(buffer, withPresentationTime: time)
        written += 1
        return buffer
    }

    /// Audio arrives already encoded to the session's format; it is passed straight
    /// through, since nothing here has any business altering the sound.
    func append(audio sample: CMSampleBuffer) {
        guard state == .recording, sessionStarted,
              let audioInput, audioInput.isReadyForMoreMediaData,
              writer?.status == .writing
        else { return }
        audioInput.append(sample)
    }

    func finish(_ completion: @escaping (URL?) -> Void) {
        guard state == .recording, let writer else {
            completion(nil)
            return
        }
        state = .finishing
        Diagnostics.log("video: \(written) frames encoded, \(refused) refused by a busy encoder")
        videoInput?.markAsFinished()
        audioInput?.markAsFinished()

        let target = url
        writer.finishWriting { [weak self] in
            let failed = writer.status != .completed
            if failed {
                Diagnostics.log("video: finish failed - \(writer.error?.localizedDescription ?? "?")")
            }
            self?.reset()
            completion(failed ? nil : target)
        }
    }

    private func reset() {
        writer = nil
        videoInput = nil
        audioInput = nil
        adaptor = nil
        url = nil
        sessionStarted = false
        written = 0
        refused = 0
        state = .idle
    }
}
