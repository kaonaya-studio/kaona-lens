import AVFoundation
import CoreLocation
import CoreImage
import QuartzCore
import UIKit

// MARK: - Still delegate

/// One instance per shutter press. Develops the DNG on a background queue and
/// hands back the processed `CIImage`.
final class PhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate {

    enum CaptureError: LocalizedError {
        case noData
        case developFailed

        var errorDescription: String? {
            switch self {
            case .noData: return String(localized: "The camera returned no image data.")
            case .developFailed: return String(localized: "Could not develop the RAW file.")
            }
        }
    }

    private let pipeline: RenderPipeline
    private let previewMean: Float
    private let previewSpread: Float
    private let settings: RenderPipeline.Settings
    private let isRawExpected: Bool
    private let completion: (Result<StillResult, Error>) -> Void
    private let location: CLLocation?
    /// Called the moment the sensor's data has arrived, long before development.
    private let onExposed: () -> Void
    /// Shared by every shot rather than one per delegate.
    ///
    /// Now that the shutter is released as soon as the sensor has finished, several
    /// photographs can be developing at once - and a 48-megapixel development holds
    /// hundreds of megabytes while it runs. One queue for all of them means they
    /// finish in order and only one is ever resident, which is the difference
    /// between shooting a burst and being killed for memory halfway through it.
    private let workQueue = PhotoCaptureDelegate.developQueue
    static let developQueue = DispatchQueue(label: "com.lucasmoreau.kaona.develop",
                                            qos: .userInitiated)

    init(pipeline: RenderPipeline,
         location: CLLocation? = nil,
         previewMean: Float,
         previewSpread: Float,
         settings: RenderPipeline.Settings,
         isRawExpected: Bool,
         onExposed: @escaping () -> Void = {},
         completion: @escaping (Result<StillResult, Error>) -> Void) {
        self.onExposed = onExposed
        self.location = location
        self.pipeline = pipeline
        self.previewMean = previewMean
        self.previewSpread = previewSpread
        self.settings = settings
        self.isRawExpected = isRawExpected
        self.completion = completion
    }

    /// Reads the file back and says whether the position is in it.
    ///
    /// The customizer is documented to rewrite metadata, but whether a ProRAW DNG
    /// honours it is the kind of thing this project has learned to check rather
    /// than trust: the last metadata change was believed to work for a week while
    /// every portrait photograph lay on its side.
    private static func verifyGPS(in data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        else {
            Diagnostics.log("location: could not read the file back")
            return
        }
        let gps = props[kCGImagePropertyGPSDictionary as String] as? [String: Any]
        Diagnostics.log("location: file carries \(gps?.count ?? 0) GPS tags")
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        if let error {
            completion(.failure(error))
            return
        }
        // The photograph has been taken. Everything from here is darkroom work, and
        // the camera should be ready for the next frame while it happens.
        //
        // Called before anything else, including producing the file. Writing the
        // position into a 68 MB DNG rewrites its metadata and takes about three
        // seconds; done first, it pushed the shutter's return from 1.3 s to 4.3 s,
        // which undid most of what releasing it early had bought.
        onExposed()

        // Off AVFoundation's callback queue as well. The next photograph's callbacks
        // arrive on the same queue, so three seconds spent here would have delayed
        // the next frame's delivery even with the button already back.
        workQueue.async { [pipeline, settings, completion, previewMean, previewSpread,
                           location, isRawExpected] in
            // With the position written into the file itself, when there is one.
            let customizer = location.map(LocationCustomizer.init(location:))
            let written = customizer.map { photo.fileDataRepresentation(with: $0) }
                          ?? photo.fileDataRepresentation()
            guard let data = written else {
                completion(.failure(CaptureError.noData))
                return
            }
            if customizer != nil { Self.verifyGPS(in: data) }

            var metadata = photo.metadata
            if let location {
                metadata[kCGImagePropertyGPSDictionary as String] =
                    LocationProvider.gpsDictionary(for: location)
            }

            // Converted to disparity rather than kept as depth: `CIDepthBlurEffect`
            // wants disparity, and disparity is the reciprocal of distance - which
            // is also the quantity a lens actually defocuses by.
            var disparity: CIImage?
            if let depth = photo.depthData {
                let converted = depth.depthDataType == kCVPixelFormatType_DisparityFloat32
                    ? depth
                    : depth.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32)
                disparity = CIImage(cvPixelBuffer: converted.depthDataMap)
            }

            let treatAsRaw = photo.isRawPhoto && isRawExpected
            Diagnostics.log(String(format:
                "still: isRawPhoto=%@ rawExpected=%@ fileBytes=%d | viewfinder carried "
                + "mean %.3f spread %.3f",
                photo.isRawPhoto ? "true" : "false", isRawExpected ? "true" : "false",
                data.count, previewMean, previewSpread))
            if treatAsRaw {
                guard let base = pipeline.developNeutral(rawData: data) else {
                    completion(.failure(CaptureError.developFailed))
                    return
                }
                Diagnostics.log("developed extent=\(base.extent)")
                // Measured on a draft of the raw, decoded straight at a thousand
                // pixels, not on the photograph.
                //
                // Shrinking the developed image was not enough: the shrink is a
                // recipe, and rendering it still demosaics the whole raw first -
                // twice, once per average. A 48 MP frame on a hot phone spent 27 s
                // here, on a diagnostic nobody sees. A mean and a standard
                // deviation do not change when the image is smaller.
                let adaptiveWanted = AdaptiveBase.applies(to: settings.look)
                let measuring = previewSpread > 0.0001 || settings.halation > 0.001 || adaptiveWanted
                let started = CACurrentMediaTime()
                let draft = measuring ? pipeline.developNeutral(rawData: data, longEdge: 1024) : nil
                if previewSpread > 0.0001, let sample = draft,
                   let file = pipeline.tonalSpread(
                        of: pipeline.process(sample, source: .neutralRAW, settings: settings)) {
                    Diagnostics.log(String(
                        format: "file: mean %.3f spread %.3f | viewfinder: mean %.3f spread %.3f",
                        file.mean, file.deviation, previewMean, previewSpread))
                    // Both ratios, because they are the two halves of the
                    // correction and they are not the same number. Level is a gamma
                    // on the preview; shape is the curve around mid-grey.
                    Diagnostics.log(String(
                        format: "match: file/viewfinder level %.2fx contrast %.2fx",
                        previewMean > 0.001 ? file.mean / previewMean : 0,
                        file.deviation / previewSpread))
                }
                if let draft { pipeline.reportHalation(on: draft, amount: settings.halation) }
                if measuring {
                    Diagnostics.log(String(format: "timing: measured on a %.0f px draft in %.2fs",
                                           draft.map { max($0.extent.width, $0.extent.height) } ?? 0,
                                           CACurrentMediaTime() - started))
                }
                // Defocus first, before anything else touches the frame. It
                // happens at the lens, ahead of the sensor - grading a sharp image
                // and blurring it afterwards blurs the grade too.
                let defocused = pipeline.applyBokeh(base,
                                                    disparity: disparity,
                                                    amount: settings.bokeh)
                // The preset's adaptive base, from this photograph - the draft is
                // the whole frame at a thousand pixels, plenty to read its tones.
                var looks = settings
                if adaptiveWanted, let draft {
                    looks.adaptive = pipeline.adaptiveCorrection(for: draft, kind: .neutralRAW)
                    Diagnostics.log("adaptive: \(looks.adaptive?.summary ?? "none") for "
                                    + (settings.look?.name ?? "?"))
                }
                let pair = pipeline.processPair(defocused, source: .neutralRAW,
                                                settings: looks)
                var still = StillResult(rawData: data,
                                        neutral: pair.neutral,
                                        looked: pair.looked,
                                        metadata: metadata,
                                        disparity: disparity,
                                        settings: looks)
                still.location = location
                completion(.success(still))
            } else {
                // Fallback path: the ISP already tone-mapped this, so do not curve it again.
                //
                // Decoded with its orientation applied. Without it the pixels stay
                // the way the sensor read them - sideways - and everything after
                // assumes they are upright: the 3:4 crop cut a tall strip out of a
                // lying-down image, so a selfie came out 2268x3024 instead of
                // 3024x4032, on its side, with 44% of it gone. The raw path never
                // had this, because CIRAWFilter applies orientation itself; this is
                // the path the front camera always takes, since it has no ProRAW.
                guard let base = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
                    completion(.failure(CaptureError.developFailed))
                    return
                }
                let defocused = pipeline.applyBokeh(base,
                                                    disparity: disparity,
                                                    amount: settings.bokeh)
                var looks = settings
                if AdaptiveBase.applies(to: settings.look) {
                    looks.adaptive = pipeline.adaptiveCorrection(for: base, kind: .cameraPreview)
                }
                let pair = pipeline.processPair(defocused, source: .cameraPreview,
                                                settings: looks)
                var still = StillResult(rawData: nil,
                                        neutral: pair.neutral,
                                        looked: pair.looked,
                                        metadata: metadata,
                                        disparity: disparity,
                                        settings: looks)
                still.location = location
                completion(.success(still))
            }
        }
    }
}
