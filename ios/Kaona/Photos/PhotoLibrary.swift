import AVFoundation
import Photos
import UIKit

/// Reads back the photographs this app put in the library.
///
/// The app used to keep its own copies and show those. That made its gallery a
/// second, private library which drifted from the real one the moment anything was
/// deleted in Photos - the app had no way to know, because add-only permission is
/// precisely the right not to look.
///
/// Showing the camera roll instead means the grid can never disagree with it: a
/// frame deleted in Photos is simply not returned. The cost is real and worth
/// stating - the app now asks for read access, and holds a right it did not need
/// before.
enum PhotoLibrary {

    /// Read *and* add. Add-only cannot fetch, and fetching is the whole point.
    static func requestAccess(_ completion: @escaping (Bool) -> Void) {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch status {
        case .authorized, .limited:
            completion(true)
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { new in
                completion(new == .authorized || new == .limited)
            }
        default:
            completion(false)
        }
    }

    static var isReadable: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    /// Which of these identifiers still exist.
    ///
    /// Order is not preserved by the fetch, so the caller keeps its own; this only
    /// answers the question of survival.
    static func surviving(_ identifiers: [String]) -> Set<String> {
        guard isReadable, !identifiers.isEmpty else { return [] }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        var found: Set<String> = []
        assets.enumerateObjects { asset, _, _ in found.insert(asset.localIdentifier) }
        return found
    }

    /// The file itself, as it was written - a DNG stays a DNG.
    ///
    /// Asked through the asset's resource rather than as an image, because an
    /// image request hands back a rendering, and a rendering of a raw file is
    /// exactly the thing the editor needs to avoid: it wants the negative.
    static func originalData(for identifier: String,
                             completion: @escaping (Data?, String?) -> Void) {
        guard isReadable,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier],
                                              options: nil).firstObject
        else {
            completion(nil, nil)
            return
        }
        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = resources.first(where: { $0.type == .photo }) ?? resources.first
        else {
            completion(nil, nil)
            return
        }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        var data = Data()
        PHAssetResourceManager.default().requestData(for: resource, options: options,
                                                     dataReceivedHandler: { data.append($0) }) { error in
            if let error {
                Diagnostics.log("library: could not read the original - \(error.localizedDescription)")
                completion(nil, nil)
            } else {
                completion(data, resource.uniformTypeIdentifier)
            }
        }
    }

    /// A clip from the library, ready to play.
    static func playerItem(for identifier: String,
                           completion: @escaping (AVPlayerItem?) -> Void) {
        guard isReadable,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier],
                                              options: nil).firstObject
        else {
            completion(nil)
            return
        }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
            DispatchQueue.main.async { completion(item) }
        }
    }

    /// Marks this app's own clip edits, so Photos hands back the original and the
    /// cut that was made, and editing again starts from the whole clip.
    static let clipEditFormat = "com.lucasmoreau.kaona.clip"

    /// What editing a clip starts from: its original, and any cut this app made.
    static func clipEditingInput(for identifier: String) async -> PHContentEditingInput? {
        guard isReadable,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier],
                                              options: nil).firstObject
        else { return nil }
        return await withCheckedContinuation { continuation in
            let options = PHContentEditingInputRequestOptions()
            options.isNetworkAccessAllowed = true
            options.canHandleAdjustmentData = { $0.formatIdentifier == clipEditFormat }
            asset.requestContentEditingInput(with: options) { input, _ in
                continuation.resume(returning: input)
            }
        }
    }

    /// Marks this app's photo edits in Photos.
    static let photoEditFormat = "com.lucasmoreau.kaona.photo"

    /// Writes a new render over a photograph in the library, as an edit Photos
    /// can still revert. Photos asks the person to allow it.
    static func replacePhoto(_ identifier: String, with jpeg: Data, adjustment: Data) async throws {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier],
                                              options: nil).firstObject
        else { throw CocoaError(.fileNoSuchFile) }
        let input: PHContentEditingInput? = await withCheckedContinuation { continuation in
            let options = PHContentEditingInputRequestOptions()
            options.isNetworkAccessAllowed = true
            asset.requestContentEditingInput(with: options) { input, _ in
                continuation.resume(returning: input)
            }
        }
        guard let input else { throw CocoaError(.fileReadUnknown) }
        let output = PHContentEditingOutput(contentEditingInput: input)
        output.adjustmentData = PHAdjustmentData(formatIdentifier: photoEditFormat,
                                                 formatVersion: "1", data: adjustment)
        try jpeg.write(to: output.renderedContentURL, options: .atomic)
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: asset).contentEditingOutput = output
        }
    }

    /// Whether the photograph is one of the library's favourites; nil when it
    /// cannot be read (no access, or no longer there), and then no heart is shown.
    static func isFavorite(_ identifier: String) -> Bool? {
        guard isReadable,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject
        else { return nil }
        return asset.isFavorite
    }

    /// Makes the photograph a favourite, or no longer one, in the library
    /// itself: the heart Photos shows too, so there is one list of favourites,
    /// not a second one kept by this app. False when the library refused.
    static func setFavorite(_ identifier: String, _ on: Bool) async -> Bool {
        guard isReadable,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject
        else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest(for: asset).isFavorite = on
            }
            return true
        } catch {
            Diagnostics.log("favorite: \(error.localizedDescription)")
            return false
        }
    }

    /// A copy of the clip as it stands in the library, for sharing.
    static func shareableClip(for identifier: String) async -> URL? {
        guard isReadable,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier],
                                              options: nil).firstObject
        else { return nil }
        let avAsset: AVAsset? = await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.version = .current
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                continuation.resume(returning: avAsset)
            }
        }
        guard let url = (avAsset as? AVURLAsset)?.url else { return nil }
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("Kaona " + (asset.creationDate.map {
                $0.formatted(.dateTime.year().month().day().hour().minute())
                    .replacingOccurrences(of: "/", with: "-")
                    .replacingOccurrences(of: ":", with: ".")
            } ?? "clip"))
            .appendingPathExtension(url.pathExtension.isEmpty ? "mov" : url.pathExtension)
        try? FileManager.default.removeItem(at: target)
        do {
            try FileManager.default.copyItem(at: url, to: target)
            return target
        } catch {
            Diagnostics.log("share: could not copy the clip - \(error.localizedDescription)")
            return nil
        }
    }

    /// The clip itself, for reading its properties.
    static func videoAsset(for identifier: String) async -> AVAsset? {
        guard isReadable,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier],
                                              options: nil).firstObject
        else { return nil }
        return await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                continuation.resume(returning: avAsset)
            }
        }
    }

    /// A thumbnail straight from the library, so what the grid shows is the file
    /// that actually exists rather than a copy of what was once written.
    static func thumbnail(for identifier: String,
                          size: CGFloat = 260,
                          completion: @escaping (UIImage?) -> Void) {
        guard isReadable,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier],
                                              options: nil).firstObject
        else {
            completion(nil)
            return
        }

        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true

        PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: size, height: size),
            contentMode: .aspectFill,
            options: options
        ) { image, _ in
            completion(image)
        }
    }
}
