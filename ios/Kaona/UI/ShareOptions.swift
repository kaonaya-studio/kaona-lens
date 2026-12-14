import ImageIO
import Photos
import SwiftUI
import UniformTypeIdentifiers

/// How a photograph leaves the app: its size, its format, and what of its
/// metadata goes with it.
struct ShareOptions: Equatable {
    enum Size: Int, CaseIterable, Identifiable {
        case full = 0, large = 4096, medium = 2048, small = 1080
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .full: return "Full"
            case .large: return "4096"
            case .medium: return "2048"
            case .small: return "1080"
            }
        }
    }

    enum Format: String, CaseIterable, Identifiable {
        case jpeg = "JPEG", heif = "HEIF", png = "PNG"
        var id: String { rawValue }
        var type: UTType {
            switch self {
            case .jpeg: return .jpeg
            case .heif: return .heic
            case .png: return .png
            }
        }
        var fileExtension: String {
            switch self {
            case .jpeg: return "jpg"
            case .heif: return "heic"
            case .png: return "png"
            }
        }
    }

    var size = Size.full
    var format = Format.jpeg
    var quality: Double = 0.92
    /// Where it was taken stays home unless asked for: a photograph sent on is
    /// read by people who need not know where you live.
    var removeLocation = true
    /// Camera, lens, settings, date - all of it.
    var removeAllMetadata = false
}

/// Writes a photograph from the library as a file shaped by `ShareOptions`.
enum PhotoExporter {
    /// `progress`, from any thread, says how far along it is - only what is
    /// known: the download from iCloud when there is one (up to 0.7), then the
    /// picture read (0.75), made (0.9) and written (1).
    static func export(assetID: String, options: ShareOptions,
                       progress: (@Sendable (Double) -> Void)? = nil) async -> URL? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject
        else { return nil }
        let data: Data? = await withCheckedContinuation { continuation in
            let request = PHImageRequestOptions()
            request.isNetworkAccessAllowed = true
            request.version = .current
            request.deliveryMode = .highQualityFormat
            request.progressHandler = { fraction, _, _, _ in progress?(0.7 * fraction) }
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: request) {
                data, _, _, _ in continuation.resume(returning: data)
            }
        }
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        progress?(0.75)

        // The picture: whole, or no longer than the chosen side - turned upright
        // either way, since the orientation tag may be one of the things removed.
        var thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        if options.size != .full {
            thumbnailOptions[kCGImageSourceThumbnailMaxPixelSize] = options.size.rawValue
        } else {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
            let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
            thumbnailOptions[kCGImageSourceThumbnailMaxPixelSize] = max(width, height)
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
        else { return nil }
        progress?(0.9)

        // What of the metadata goes along.
        var metadata: [CFString: Any] = [:]
        if !options.removeAllMetadata,
           let original = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary,
                        kCGImagePropertyIPTCDictionary, kCGImagePropertyGPSDictionary] {
                if let value = original[key] { metadata[key] = value }
            }
            if options.removeLocation { metadata[kCGImagePropertyGPSDictionary] = nil }
        }
        // The pixels are upright now, so the orientation is too.
        metadata[kCGImagePropertyOrientation] = 1
        if options.format != .png {
            metadata[kCGImageDestinationLossyCompressionQuality] = options.quality
        }

        let stamp = (asset.creationDate ?? Date()).formatted(.iso8601.year().month().day()
                                                             .time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: ".")
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("Kaona \(stamp)")
            .appendingPathExtension(options.format.fileExtension)
        try? FileManager.default.removeItem(at: target)
        guard let destination = CGImageDestinationCreateWithURL(
            target as CFURL, options.format.type.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        progress?(1)
        let bytes = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?
            .intValue ?? 0
        Diagnostics.log("share: \(image.width)x\(image.height) \(options.format.rawValue), "
                        + "\(bytes / 1000) KB, location \(options.removeLocation ? "removed" : "kept"), "
                        + "metadata \(options.removeAllMetadata ? "removed" : "kept")")
        return target
    }
}

/// Chooses how to share, then shares.
struct ShareOptionsSheet: View {
    let assetID: String
    @Environment(\.dismiss) private var dismiss
    @AppStorage("kaona.share.size") private var sizeRaw = ShareOptions.Size.full.rawValue
    @AppStorage("kaona.share.format") private var formatRaw = ShareOptions.Format.jpeg.rawValue
    @AppStorage("kaona.share.quality") private var quality = 0.92
    @AppStorage("kaona.share.removeLocation") private var removeLocation = true
    @AppStorage("kaona.share.removeMetadata") private var removeMetadata = false
    /// The Share button, as the kit's confirm: at work, done, or shaken.
    @State private var phase = KaonaConfirmPhase.idle
    @State private var failures = 0
    @State private var file: SharedFile?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var options: ShareOptions {
        ShareOptions(size: ShareOptions.Size(rawValue: sizeRaw) ?? .full,
                     format: ShareOptions.Format(rawValue: formatRaw) ?? .jpeg,
                     quality: quality, removeLocation: removeLocation,
                     removeAllMetadata: removeMetadata)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Size") {
                    Picker("Longest side", selection: $sizeRaw) {
                        ForEach(ShareOptions.Size.allCases) { Text(LocalizedStringKey($0.label)).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                }
                Section("Format") {
                    Picker("Format", selection: $formatRaw) {
                        ForEach(ShareOptions.Format.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    if formatRaw != ShareOptions.Format.png.rawValue {
                        HStack {
                            Text("Quality")
                            Slider(value: $quality, in: 0.6...1)
                            Text("\(Int(quality * 100))%").monospacedDigit()
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                }
                Section {
                    Toggle("Remove location", isOn: $removeLocation)
                    Toggle("Remove all metadata", isOn: $removeMetadata)
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("Removing all metadata also removes the camera, lens, exposure and date.")
                }
            }
            .navigationTitle("Share")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: share) {
                        KaonaConfirmLabel(phase: phase, failures: failures) {
                            Text("Share").fontWeight(.semibold)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(phase == .idle ? [] : .updatesFrequently)
                }
            }
            .sheet(item: $file, onDismiss: { dismiss() }) { file in
                ActivitySheet(items: [file.url])
                    .presentationDetents([.medium, .large])
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// Made at the chosen size and format, with what is known of the progress;
    /// then the check, and the system's share sheet once it has been drawn.
    private func share() {
        // Not disabled while it works, which would grey the check out: ignored.
        guard phase == .idle else { return }
        phase = .working(nil)
        let chosen = options
        Task {
            let url = await PhotoExporter.export(assetID: assetID, options: chosen) { fraction in
                Task { @MainActor in
                    if case .working = phase { phase = .working(fraction) }
                }
            }
            await MainActor.run {
                guard let url else {
                    KaonaSounds.play(.error)
                    phase = .idle
                    failures += 1
                    return
                }
                phase = .done
                KaonaSounds.play(.done)
                // The check draws in 320 ms; the sheet comes over it after.
                DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0.25 : 0.45)) {
                    file = SharedFile(url: url)
                    phase = .idle
                }
            }
        }
    }
}
