import CoreImage
import ImageIO
import CoreLocation
import Photos
import UniformTypeIdentifiers

/// Writes finished images into the user's photo library.
///
/// Uses add-only authorisation (`NSPhotoLibraryAddUsageDescription`): the app can
/// deposit what it makes and never gains read access to the library.
enum PhotoSaver {

    /// What a single shutter press should leave behind.
    ///
    /// Three outputs, and the first thing to state is what the format will not do:
    /// **a DNG cannot carry a look.** Raw is sensor data, not a rendered picture,
    /// and there is nowhere in the container to put a LUT. "ProRAW with the look"
    /// therefore cannot exist as a raw file. What it can be - and is here - is a
    /// full-resolution render encoded at maximum quality.
    struct Options {
        /// Untouched. The DNG when the camera produced one, and a neutral render at
        /// full quality when it did not: what defines this mode is the absence of a
        /// look, not the container it arrives in.
        ///
        var neutral = false

        /// The photograph as you made it, at the app's ordinary quality. This is
        /// the everyday output - what you would send, print or keep.
        var looked = false

        /// The same frame, encoded as well as the format allows. Heavy on purpose:
        /// the archival copy of the photograph you made, as against Neutral, which
        /// is the archival copy of what the sensor saw. Both are worth having and
        /// they are not the same thing.
        ///
        /// On by default: quality is the reason this app exists, and someone who
        /// wants smaller files can say so, whereas someone who did not know they
        /// were getting the lesser one cannot un-take the photograph.
        var lookedFull = true

        /// Small, for sending. Everything the other two are not.
        var compressed = false

        /// Near lossless. Past this the file grows for differences no eye finds.
        let fullQuality: CGFloat = 1.0

        /// Deliberately lossy, and capped below the global setting - this output
        /// exists to be light, so letting it inherit a quality of 0.95 would defeat
        /// the only reason it is here.
        var compressedQuality: CGFloat { min(SettingsStore.jpegQuality, 0.82) }

        /// The everyday tier, following whatever the settings screen says.
        var lookedQuality: CGFloat { SettingsStore.jpegQuality }

        var isEmpty: Bool { !neutral && !looked && !lookedFull && !compressed }
    }

    /// `UTType.dng` is iOS 18+, and the deployment target was 17 when this was
    /// written. The identifier itself is stable and long-standing, so name it
    /// directly rather than raise the floor of the whole app for one constant.
    private static let dngIdentifier = "com.adobe.raw-image"

    enum SaveError: LocalizedError {
        case notAuthorized
        case encodingFailed
        case nothingSelected

        var errorDescription: String? {
            switch self {
            case .notAuthorized: return String(localized: "Permission to add to the photo library was refused.")
            case .encodingFailed: return String(localized: "Could not encode the image.")
            case .nothingSelected: return String(localized: "No output is enabled.")
            }
        }
    }

    // MARK: - Metadata diagnostics

    /// What the camera handed us.
    /// The capture's metadata, with its orientation made true of *our* pixels.
    ///
    /// The orientation tag AVFoundation records describes the sensor's raw
    /// read-out: landscape pixels, and an instruction to viewers to turn them 90
    /// degrees for a portrait shot. But every image this app encodes has already
    /// been turned - `CIRAWFilter` applies the orientation when it develops, and
    /// the stacked path decodes with `applyOrientationProperty` - so by the time it
    /// reaches here the pixels are upright.
    ///
    /// Attaching the untouched metadata therefore wrote "rotate 90 degrees" onto a
    /// picture that was already vertical, and every viewer obeyed: portrait
    /// photographs arrived in the library lying on their side. That came in with
    /// the change that attached the metadata at all, which was fixing a different
    /// bug - stacked frames arriving with no EXIF - and nothing checked what the
    /// dictionary said about which way was up.
    ///
    /// Both places the tag lives are rewritten, top level and TIFF, because readers
    /// disagree about which one wins.
    private static func uprightMetadata(_ metadata: [String: Any]) -> [String: Any] {
        guard !metadata.isEmpty else { return metadata }
        var upright = metadata
        let was = metadata[kCGImagePropertyOrientation as String]
        upright[kCGImagePropertyOrientation as String] = 1
        if var tiff = upright[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            upright[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        Diagnostics.log("orientation: capture said \(was ?? "nothing"), written as 1 "
                        + "because the pixels are already upright")
        return upright
    }

    private static func describeSource(_ metadata: [String: Any]) {
        let exif = metadata[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let tiff = metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        Diagnostics.log("source metadata: top=\(metadata.keys.count) "
              + "exif=\(exif?.count ?? 0) tiff=\(tiff?.count ?? 0)")
    }

    /// What actually survived into the encoded file.
    /// Files a finished clip in the library and removes the working copy.
    ///
    /// Moved rather than copied: the clip was written to the app's own Documents
    /// directory because an asset writer needs somewhere to write, and leaving it
    /// there would quietly keep a second copy of every video ever recorded on a
    /// phone whose owner has no way to see it.
    /// Files a clip and hands back its library identifier, so the gallery can
    /// list it beside the photographs.
    static func saveClip(at url: URL, location: CLLocation? = nil,
                         completion: @escaping (String?) -> Void) {
        var identifier: String?
        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetCreationRequest.forAsset()
            request.location = location
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = true
            request.addResource(with: .video, fileURL: url, options: options)
            identifier = request.placeholderForCreatedAsset?.localIdentifier
        }, completionHandler: { success, error in
            if let error {
                Diagnostics.log("video: could not file the clip - \(error.localizedDescription)")
            }
            try? FileManager.default.removeItem(at: url)
            DispatchQueue.main.async { completion(success ? identifier : nil) }
        })
    }

    private static func describeEncoded(_ data: Data, label: String) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        else {
            Diagnostics.log("\(label): unreadable")
            return
        }
        let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]

        // Dimensions, because the question of how many pixels this app actually
        // delivers has come up repeatedly and been answered by inference each time.
        // The sensor offers 24 MP as a processed still and the format says so, but
        // ProRAW develops at 12 - and which of those reaches the library was never
        // written down anywhere.
        let width = props[kCGImagePropertyPixelWidth as String] as? Int ?? 0
        let height = props[kCGImagePropertyPixelHeight as String] as? Int ?? 0
        let megapixels = Double(width * height) / 1_000_000
        let written = props[kCGImagePropertyOrientation as String] as? Int ?? 1
        Diagnostics.log(String(format: "%@: %dx%d (%.1f MP) orientation=%d bytes=%d exif=%d",
                               label, width, height, megapixels, written, data.count,
                               exif?.count ?? 0))
    }

    // MARK: - Saving

    /// One rendered image, for the editor and for imported photos.
    static func saveSingle(_ image: CIImage,
                           using pipeline: RenderPipeline,
                           quality: CGFloat = 0.95,
                           completion: @escaping (Result<[String], Error>) -> Void) {
        guard let data = pipeline.jpegData(from: image, quality: quality) else {
            Diagnostics.log("saveSingle: JPEG encoding returned nil for \(image.extent)")
            completion(.failure(SaveError.encodingFailed))
            return
        }
        Diagnostics.log("saveSingle: \(data.count) bytes")
        write([(data, UTType.jpeg.identifier)], location: nil, completion: completion)
    }

    /// Saves every artefact the options ask for, each as its own asset.
    ///
    /// Separate assets rather than one asset carrying alternate resources: these are
    /// meant to be exported independently, and Photos gives no hand-hold for pulling
    /// a specific alternate resource back out.
    static func save(_ still: StillResult,
                     options: Options,
                     using pipeline: RenderPipeline,
                     completion: @escaping (Result<[String], Error>) -> Void) {

        guard !options.isEmpty else {
            completion(.failure(SaveError.nothingSelected))
            return
        }

        describeSource(still.metadata)

        // Attached to the images, not merely carried alongside them.
        //
        // The HEIF and JPEG writers take their metadata from `CIImage.properties`,
        // and nothing else. A photograph developed from a DNG inherits the raw
        // file's properties and comes out with twenty-seven EXIF tags without anyone
        // arranging it - which is exactly why the gap went unnoticed. A stacked
        // frame comes off an accumulation buffer and has none, so it reached the
        // library with two: no date, no lens, no exposure.
        //
        // The metadata was already being passed through the capture. It was simply
        // never put anywhere the encoder looks.
        let upright = uprightMetadata(still.metadata)
        let neutral = upright.isEmpty ? still.neutral : still.neutral.settingProperties(upright)
        let looked = upright.isEmpty ? still.looked : still.looked.settingProperties(upright)

        var payloads: [(data: Data, uti: String)] = []

        if options.neutral {
            if let raw = still.rawData {
                describeEncoded(raw, label: "neutral DNG")
                payloads.append((raw, dngIdentifier))
            } else if let data = pipeline.heifData(from: neutral,
                                                   quality: options.fullQuality)
                        ?? pipeline.jpegData(from: neutral,
                                             quality: options.fullQuality) {
                // This capture produced no raw, so the mode keeps its promise the
                // only other way it can: the neutral render, at full quality. The
                // promise is "no look", not "DNG".
                Diagnostics.log("neutral: no DNG from this capture, wrote a neutral render")
                payloads.append((data, UTType.heic.identifier))
            } else {
                completion(.failure(SaveError.encodingFailed))
                return
            }
        }

        if options.looked {
            guard let data = pipeline.jpegData(from: looked,
                                               quality: options.lookedQuality) else {
                completion(.failure(SaveError.encodingFailed))
                return
            }
            describeEncoded(data, label: "look")
            payloads.append((data, UTType.jpeg.identifier))
        }

        if options.lookedFull {
            guard let data = pipeline.heifData(from: looked,
                                               quality: options.fullQuality)
                    ?? pipeline.jpegData(from: looked,
                                         quality: options.fullQuality) else {
                completion(.failure(SaveError.encodingFailed))
                return
            }
            describeEncoded(data, label: "looked full")
            payloads.append((data, UTType.heic.identifier))
        }

        if options.compressed {
            guard let data = pipeline.jpegData(from: looked,
                                               quality: options.compressedQuality) else {
                completion(.failure(SaveError.encodingFailed))
                return
            }
            describeEncoded(data, label: "compressed")
            payloads.append((data, UTType.jpeg.identifier))
        }

        guard !payloads.isEmpty else {
            completion(.failure(SaveError.encodingFailed))
            return
        }
        write(payloads, location: still.location, completion: completion)
    }

    /// The one place that touches the library, so authorisation and asset creation
    /// are written once rather than once per output.
    /// The identifiers of what was just written, so the app can find its own
    /// photographs in the library afterwards rather than keeping duplicates of
    /// them. `placeholderForCreatedAsset` is the only moment this is available -
    /// after the change block commits, there is no way back to what it made.
    private static func write(_ payloads: [(data: Data, uti: String)],
                              location: CLLocation?,
                              completion: @escaping (Result<[String], Error>) -> Void) {
        PhotoLibrary.requestAccess { granted in
            guard granted else {
                completion(.failure(SaveError.notAuthorized))
                return
            }

            var identifiers: [String] = []
            PHPhotoLibrary.shared().performChanges {
                for payload in payloads {
                    let request = PHAssetCreationRequest.forAsset()
                    let resourceOptions = PHAssetResourceCreationOptions()
                    resourceOptions.uniformTypeIdentifier = payload.uti
                    request.addResource(with: .photo,
                                        data: payload.data,
                                        options: resourceOptions)
                    // The library's own record, which is what puts the photograph
                    // on the map in Photos. The EXIF inside the file is for every
                    // other application; both are written.
                    request.location = location
                    if let id = request.placeholderForCreatedAsset?.localIdentifier {
                        identifiers.append(id)
                    }
                }
            } completionHandler: { success, error in
                if success {
                    completion(.success(identifiers))
                } else {
                    completion(.failure(error ?? SaveError.encodingFailed))
                }
            }
        }
    }
}
