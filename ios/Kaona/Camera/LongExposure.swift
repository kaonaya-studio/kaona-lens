import AVFoundation
import CoreImage
import CoreVideo
import Vision

/// Accumulates a running average of frames, which is what a long exposure is.
///
/// The sensor cannot be held open past roughly a second, so anything longer has
/// to be built rather than taken: N frames averaged together give the same light
/// trails and smoothed water a single long exposure would, because averaging is
/// exactly what a longer shutter does to a moving subject.
///
/// Two things make this non-trivial. The accumulator must be **rendered every
/// frame** rather than chained lazily - a `CIImage` graph N hundred filters deep
/// would exhaust memory long before the exposure ended. And it must ping-pong
/// between two buffers, since reading and writing the same one while the GPU is
/// mid-render corrupts it.
///
/// The averaged result is built from **preview frames**, which the ISP has already
/// tone-mapped and which are smaller than a still. A stacked exposure is therefore
/// lower resolution and less malleable than a ProRAW capture. That is a real cost,
/// not an oversight: no amount of software makes the shutter stay open longer.
final class LongExposureAccumulator {

    private let context: CIContext
    private let colorSpace: CGColorSpace

    /// Whether incoming frames are registered against the first one.
    ///
    /// This is the whole difference between a long exposure and a night shot, and
    /// it is a difference of intent rather than of degree. On a tripod the drift
    /// between frames *is* the photograph - light trails, smoothed water - and
    /// aligning them would erase the subject. Handheld, the same drift is nothing
    /// but hand tremor, and averaging without correcting it gives a blur that no
    /// amount of stacking improves.
    private let alignsFrames: Bool

    /// Frames are registered at this width, in a copy we own.
    ///
    /// Registration used to run on the camera's own twelve-megapixel buffers while
    /// the shift it returned was applied to the sixteen-hundred-pixel working image
    /// - a distance measured in one coordinate system and applied in another,
    /// over-correcting every frame by the ratio between the two. That is worse than
    /// not aligning at all: an unaligned stack blurs by the hand's drift, while a
    /// stack corrected by two and a half times that drift blurs by the excess. It
    /// was also the most expensive thing in the loop, which is why night mode could
    /// only afford five frames a second.
    ///
    /// Eight hundred pixels is a quarter of the work of the working size and still
    /// resolves the shift to well under a pixel once scaled back up.
    private let registrationWidth: CGFloat = 800

    /// Working pixels per registration pixel: the factor that was missing.
    private var registrationScale: CGFloat = 1
    private var reference: CVPixelBuffer?
    private var floating: CVPixelBuffer?
    private var registrationExtent: CGRect = .zero

    private(set) var alignedCount = 0
    /// Registrations thrown out as implausible.
    private(set) var rejectedCount = 0
    /// Total distance corrected, in working pixels, for the diagnostic.
    private(set) var shiftTotal: CGFloat = 0

    private var front: CVPixelBuffer?
    private var back: CVPixelBuffer?
    private var extent: CGRect = .zero

    private(set) var frameCount = 0

    init(context: CIContext, colorSpace: CGColorSpace, alignsFrames: Bool = false) {
        self.context = context
        self.colorSpace = colorSpace
        self.alignsFrames = alignsFrames
    }

    /// Adds one frame to the average. Called on the video queue.
    ///
    /// The frame given here is the downscaled working image, and registration now
    /// happens in that same coordinate system rather than in the sensor's.
    func add(_ frame: CIImage) {
        if front == nil {
            guard allocate(for: frame.extent) else { return }
            context.render(frame, to: front!, bounds: extent, colorSpace: colorSpace)
            frameCount = 1
            if alignsFrames, let reference { render(frame, into: reference) }
            return
        }
        guard let front, let back else { return }

        var incoming = frame
        if alignsFrames, let reference, let floating {
            render(frame, into: floating)
            if let shift = translation(of: floating, matching: reference) {
                // The scaling that was missing. `alignmentTransform` is in pixels of
                // the images Vision was handed, and those are not these.
                let dx = shift.tx * registrationScale
                let dy = shift.ty * registrationScale
                let distance = (dx * dx + dy * dy).squareRoot()

                // Registration is not always finding the scene. On a very dark
                // night stack it reported 226 px per second of drift - two thirds
                // of the frame over three seconds, which no handheld shot does -
                // while a shot moments earlier in the same hand measured 4.3. Near
                // black, an 800-pixel copy carries little for Vision to lock onto,
                // and it locks onto noise instead, confidently.
                //
                // Five percent of the width per frame is far beyond real hand
                // drift and far below that nonsense. A rejected frame is averaged
                // in unshifted, which is exactly the unaligned case and no worse.
                if distance > extent.width * 0.05 {
                    rejectedCount += 1
                } else {
                    incoming = frame.transformed(by: CGAffineTransform(translationX: dx, y: dy))
                    alignedCount += 1
                    shiftTotal += distance
                }
            }
        }

        frameCount += 1

        // Running mean: blending the new frame in at 1/n keeps every frame equally
        // weighted without holding any of them.
        let weight = 1.0 / Double(frameCount)
        let accumulated = CIImage(cvPixelBuffer: front)
        let mixed = CIFilter(name: "CIDissolveTransition", parameters: [
            kCIInputImageKey: accumulated,
            kCIInputTargetImageKey: incoming.cropped(to: extent),
            kCIInputTimeKey: weight,
        ])?.outputImage ?? accumulated

        context.render(mixed, to: back, bounds: extent, colorSpace: colorSpace)
        self.front = back
        self.back = front
    }

    /// The average so far, or nil if nothing has been gathered.
    var image: CIImage? {
        front.map { CIImage(cvPixelBuffer: $0) }
    }

    /// Mean distance each frame was moved to line it up, in working pixels.
    ///
    /// Worth reporting rather than assuming: a handful of pixels over a few seconds
    /// is a hand at rest, and hundreds means the registration is finding something
    /// other than the scene.
    var meanShift: CGFloat { alignedCount > 0 ? shiftTotal / CGFloat(alignedCount) : 0 }

    func reset() {
        front = nil
        back = nil
        reference = nil
        floating = nil
        frameCount = 0
        alignedCount = 0
        rejectedCount = 0
        shiftTotal = 0
        extent = .zero
        registrationExtent = .zero
        registrationScale = 1
    }

    /// A small 8-bit copy for Vision to work on.
    private func render(_ frame: CIImage, into buffer: CVPixelBuffer) {
        let scale = registrationWidth / max(frame.extent.width, 1)
        let small = frame
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: -frame.extent.origin.x * scale,
                                               y: -frame.extent.origin.y * scale))
        context.render(small, to: buffer, bounds: registrationExtent, colorSpace: colorSpace)
    }

    /// How far this frame has drifted from the reference.
    ///
    /// Translation only, not a full homography. Hand tremor over a second or two
    /// is overwhelmingly a shift; solving for rotation and perspective as well
    /// costs far more and, on the evidence of what phones actually do, buys very
    /// little. A failed registration returns nil and the frame is averaged in
    /// unshifted, which is no worse than not stacking at all.
    private func translation(of buffer: CVPixelBuffer,
                             matching reference: CVPixelBuffer) -> CGAffineTransform? {
        let request = VNTranslationalImageRegistrationRequest(targetedCVPixelBuffer: buffer)
        let handler = VNImageRequestHandler(cvPixelBuffer: reference, options: [:])
        do {
            try handler.perform([request])
            guard let observation =
                    request.results?.first as? VNImageTranslationAlignmentObservation
            else { return nil }
            return observation.alignmentTransform
        } catch {
            return nil
        }
    }

    /// Full float, not half, and the reason is the thirty-second exposure.
    ///
    /// The running mean blends each new frame in at 1/n, so by the nine-hundredth
    /// frame the increment is a nine-hundredth of the difference between the frame
    /// and the average - around 1e-4 for ordinary content. Half-float resolution
    /// near mid-grey is about 2.4e-4. The increments would fall below the smallest
    /// representable step and the average would simply stop moving, silently,
    /// somewhere past the four-hundredth frame: a thirty-second stack that quietly
    /// behaved like a twelve-second one.
    ///
    /// Thirty megabytes a buffer and two buffers is a real cost, paid only while a
    /// stack runs. Eight bits was never in question - averaging hundreds of frames
    /// in eight bits quantises the shadows into visible steps.
    private func allocate(for rect: CGRect) -> Bool {
        extent = CGRect(x: 0, y: 0, width: rect.width.rounded(), height: rect.height.rounded())
        guard extent.width >= 1, extent.height >= 1 else { return false }

        let attributes: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]

        func make() -> CVPixelBuffer? {
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(kCFAllocatorDefault,
                                             Int(extent.width),
                                             Int(extent.height),
                                             kCVPixelFormatType_128RGBAFloat,
                                             attributes as CFDictionary,
                                             &buffer)
            return status == kCVReturnSuccess ? buffer : nil
        }

        front = make()
        back = make()
        if front == nil || back == nil {
            Diagnostics.log("could not allocate long-exposure buffers")
            reset()
            return false
        }

        if alignsFrames {
            let width = min(registrationWidth, extent.width).rounded()
            let height = (extent.height * width / extent.width).rounded()
            registrationExtent = CGRect(x: 0, y: 0, width: width, height: height)
            registrationScale = extent.width / width

            func small() -> CVPixelBuffer? {
                var buffer: CVPixelBuffer?
                let status = CVPixelBufferCreate(kCFAllocatorDefault,
                                                 Int(width), Int(height),
                                                 kCVPixelFormatType_32BGRA,
                                                 attributes as CFDictionary,
                                                 &buffer)
                return status == kCVReturnSuccess ? buffer : nil
            }
            reference = small()
            floating = small()
            if reference == nil || floating == nil {
                Diagnostics.log("night: could not allocate registration buffers, "
                                + "stacking without alignment")
            }
        }
        return true
    }
}

/// How long the shutter should stay open, real or simulated.
enum LongExposure: Double, CaseIterable, Identifiable {
    case off = 0
    case oneSecond = 1
    case twoSeconds = 2
    case fourSeconds = 4
    case eightSeconds = 8
    case fifteenSeconds = 15
    case thirtySeconds = 30

    var id: Double { rawValue }

    var label: String {
        self == .off ? String(localized: "Off") : "\(Int(rawValue))s"
    }

    var seconds: Double { rawValue }
}
