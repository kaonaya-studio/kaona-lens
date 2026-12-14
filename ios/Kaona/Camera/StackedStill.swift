import AVFoundation
import CoreImage
import Vision

/// Collects the frames of one bracket.
///
/// The order of these three sources matters and getting it wrong cost a whole
/// test. A **processed** capture - HEVC, which is what a bracket asks for here -
/// leaves `pixelBuffer` nil, because the result is compressed. `previewPixelBuffer`
/// is not nil, so a `??` chain reaching for it lands on the *viewfinder-sized*
/// image and stacks that. The log said `merged 80 frames at 3024x4032`, which is
/// exactly the preview dimensions, and the whole point of this path is that it is
/// not the preview.
///
/// The photograph is in `fileDataRepresentation`. It is asked for first.
final class StackedStillCollector: NSObject, AVCapturePhotoCaptureDelegate {

    private let onFinished: ([CIImage], [String: Any], Error?) -> Void
    private var frames: [CIImage] = []
    private var metadata: [String: Any] = [:]
    private var failure: Error?

    init(onFinished: @escaping ([CIImage], [String: Any], Error?) -> Void) {
        self.onFinished = onFinished
        super.init()
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        if let error {
            failure = error
            return
        }

        // The first frame's metadata stands for the stack.
        //
        // Stacked photographs were reaching the library with two EXIF tags where an
        // ordinary one carries twenty-seven: no date, no lens, no exposure, no
        // orientation. They are real photographs in a real library and they were
        // arriving anonymous, because the stacked path passed an empty dictionary
        // and nothing said so. The frames are all one exposure at one setting, so
        // the first frame describes the result honestly.
        if metadata.isEmpty { metadata = photo.metadata }

        // Lazy: the data is decoded when the accumulator renders it, one frame at a
        // time, rather than eight full-resolution images being resident at once.
        if let data = photo.fileDataRepresentation(),
           let image = CIImage(data: data, options: [.applyOrientationProperty: true]) {
            frames.append(image)
        } else if let pixels = photo.pixelBuffer {
            frames.append(CIImage(cvPixelBuffer: pixels))
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        onFinished(frames, metadata, error ?? failure)
    }
}

/// Averages full-resolution frames as they arrive, aligning each onto the first.
///
/// Incremental rather than a single Core Image graph, and that is forced by the
/// numbers rather than chosen for tidiness. A bracket delivers eight frames, but a
/// long exposure chains brackets: eight seconds of tenth-second frames is eighty of
/// them. Eighty twenty-four-megapixel images in one graph are eighty images decoded
/// at render time, which no phone will hold. Two buffers and a render per frame
/// bounds the memory whatever the count.
final class StackedStillAccumulator {

    /// Above this the frames are reduced before accumulating.
    ///
    /// Twenty-four megapixels is twelve times the pixels the viewfinder stack
    /// managed, and two buffers of it cost about 390 MB in half-float. Forty-eight
    /// would cost 780 MB for a difference no one can see in a stacked night shot,
    /// and would be the kind of allocation iOS refuses at the worst moment.
    private let pixelLimit = 25_000_000

    private let context: CIContext
    private let colorSpace: CGColorSpace

    private var front: CVPixelBuffer?
    private var back: CVPixelBuffer?
    private var extent: CGRect = .zero

    /// Registration happens at 800 px, as everywhere else here: translation resolves
    /// to well under a pixel once scaled back, and running Vision over twenty-four
    /// megapixels eighty times would cost more than the exposure.
    private let registrationWidth: CGFloat = 800
    private var registrationScale: CGFloat = 1
    private var registrationExtent: CGRect = .zero
    private var reference: CVPixelBuffer?
    private var floating: CVPixelBuffer?

    private(set) var count = 0
    private(set) var aligned = 0
    private(set) var rejected = 0
    private(set) var shiftTotal: CGFloat = 0

    var meanShift: CGFloat { aligned > 0 ? shiftTotal / CGFloat(aligned) : 0 }
    var image: CIImage? { front.map { CIImage(cvPixelBuffer: $0).cropped(to: extent) } }

    init(context: CIContext, colorSpace: CGColorSpace) {
        self.context = context
        self.colorSpace = colorSpace
    }

    func add(_ frame: CIImage) {
        let sized = reduced(frame)

        if front == nil {
            guard allocate(for: sized.extent) else { return }
            context.render(sized, to: front!, bounds: extent, colorSpace: colorSpace)
            count = 1
            if let reference { render(sized, into: reference) }
            return
        }
        guard let front, let back else { return }

        var incoming = sized
        if let reference, let floating {
            render(sized, into: floating)
            if let shift = translation(of: floating, matching: reference) {
                let dx = shift.tx * registrationScale
                let dy = shift.ty * registrationScale
                let distance = (dx * dx + dy * dy).squareRoot()

                // Near black there is little for Vision to lock onto and it locks
                // onto noise, confidently. An unshifted frame is the unaligned case,
                // which is no worse than not stacking.
                if distance > extent.width * 0.05 {
                    rejected += 1
                } else {
                    incoming = sized.transformed(
                        by: CGAffineTransform(translationX: dx, y: dy))
                    aligned += 1
                    shiftTotal += distance
                }
            }
        }

        count += 1
        let weight = 1.0 / Double(count)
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

    private func reduced(_ frame: CIImage) -> CIImage {
        let pixels = Int(frame.extent.width * frame.extent.height)
        guard pixels > pixelLimit else { return frame.transformed(by: CGAffineTransform(
            translationX: -frame.extent.origin.x, y: -frame.extent.origin.y)) }
        let scale = (Double(pixelLimit) / Double(pixels)).squareRoot()
        return frame
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: -frame.extent.origin.x * scale,
                                               y: -frame.extent.origin.y * scale))
    }

    private func render(_ frame: CIImage, into buffer: CVPixelBuffer) {
        let scale = registrationWidth / max(frame.extent.width, 1)
        let small = frame.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        context.render(small, to: buffer, bounds: registrationExtent, colorSpace: colorSpace)
    }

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

    /// Half-float, not full. The viewfinder stack needs thirty-two bits because it
    /// blends nine hundred frames and the increments fall below half-float
    /// resolution; a bracket is tens of frames, where they do not.
    private func allocate(for rect: CGRect) -> Bool {
        extent = CGRect(x: 0, y: 0, width: rect.width.rounded(), height: rect.height.rounded())
        guard extent.width >= 1, extent.height >= 1 else { return false }

        let attributes: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]

        func make(_ width: Int, _ height: Int, _ format: OSType) -> CVPixelBuffer? {
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                             format, attributes as CFDictionary, &buffer)
            return status == kCVReturnSuccess ? buffer : nil
        }

        front = make(Int(extent.width), Int(extent.height), kCVPixelFormatType_64RGBAHalf)
        back = make(Int(extent.width), Int(extent.height), kCVPixelFormatType_64RGBAHalf)
        guard front != nil, back != nil else {
            Diagnostics.log("stack: could not allocate \(Int(extent.width))x\(Int(extent.height)) buffers")
            front = nil
            back = nil
            return false
        }

        let width = min(registrationWidth, extent.width).rounded()
        let height = (extent.height * width / extent.width).rounded()
        registrationExtent = CGRect(x: 0, y: 0, width: width, height: height)
        registrationScale = extent.width / width
        reference = make(Int(width), Int(height), kCVPixelFormatType_32BGRA)
        floating = make(Int(width), Int(height), kCVPixelFormatType_32BGRA)
        return true
    }
}
