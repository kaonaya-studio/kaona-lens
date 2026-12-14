import CoreLocation
import ImageIO
import MapKit
import Photos
import SwiftUI

/// Everything known about one photograph: when, where, how it was exposed, what
/// it was made with, and what it weighs.
///
/// Gathered from three places, because no one of them has it all. The library
/// knows the date, the place and the files with their sizes; the file's own
/// EXIF knows the lens, the shutter and the ISO; this app's note knows the look
/// and the settings it was made with, which no other app can tell you.
///
/// Shown under the photograph, reached by swiping up, as Photos does - not in a
/// sheet over it, which hid the picture the information is about.
struct PhotoInfoPanel: View {
    let shot: ShotStore.Stored
    let lookName: (String?) -> String?
    /// Touching the map: the map of every photograph, opened on this one's place.
    var onOpenMap: (CLLocation) -> Void = { _ in }

    @State private var info: PhotoInfo?
    @State private var place: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Capsule()
                .fill(.white.opacity(0.25))
                .frame(width: 36, height: 4)
                .frame(maxWidth: .infinity)

            if let info {
                VStack(alignment: .leading, spacing: 3) {
                    if let date = info.date {
                        Text(date.formatted(date: .complete, time: .shortened))
                            .font(.headline)
                    }
                    if let place {
                        Text(place)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                if let location = info.location { mapBlock(location) }
                section(String(localized: "Photo"), photoRows(info))
                if shot.isVideo { section(String(localized: "Video"), videoRows(info)) }
                section(String(localized: "Exposure"), exposureRows(info))
                section(String(localized: "Files"), fileRows(info))
                if let recipe = shot.settings {
                    section(String(localized: "Made with"), [Row(recipe.summary(lookName: lookName(recipe.lookID)), "")])
                }
            } else {
                ProgressView().tint(.white).frame(maxWidth: .infinity)
            }
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 8)
        .task(id: shot.id) { await load() }
    }

    // MARK: - Blocks

    private struct Row {
        let label: String
        let value: String
        var detail: String? = nil
        init(_ label: String, _ value: String, detail: String? = nil) {
            self.label = label
            self.value = value
            self.detail = detail
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ rows: [Row]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title.uppercased())
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.45))
                ForEach(rows.indices, id: \.self) { index in
                    let row = rows[index]
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.label).font(.subheadline)
                            if let detail = row.detail {
                                Text(detail).font(.caption).foregroundStyle(.white.opacity(0.45))
                            }
                        }
                        Spacer()
                        Text(row.value)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.65))
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                    }
                    if index < rows.count - 1 {
                        Divider().overlay(Color.white.opacity(0.08))
                    }
                }
            }
        }
    }

    private func mapBlock(_ location: CLLocation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Map(initialPosition: .region(MKCoordinateRegion(
                center: location.coordinate,
                latitudinalMeters: 600, longitudinalMeters: 600))) {
                Marker("", coordinate: location.coordinate)
            }
            .frame(height: 170)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .allowsHitTesting(false)
            // Too small to explore in place: a touch opens the map of every
            // photograph, on this one.
            .overlay(alignment: .topTrailing) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(7)
                    .background(.black.opacity(0.55), in: Circle())
                    .padding(8)
            }
            .contentShape(RoundedRectangle(cornerRadius: 14))
            .onTapGesture { onOpenMap(location) }
            .accessibilityAddTraits(.isButton)
            HStack {
                Text(String(format: "%.5f, %.5f", location.coordinate.latitude,
                            location.coordinate.longitude)
                     + (location.verticalAccuracy >= 0
                        ? String(format: " · %.0f m", location.altitude) : ""))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
                    .textSelection(.enabled)
                Spacer()
                Button {
                    // A maps link rather than MKMapItem, whose location initialiser
                    // needs iOS 26 while the app still installs on 18.
                    let c = location.coordinate
                    if let url = URL(string: "maps://?ll=\(c.latitude),\(c.longitude)&q=Photo") {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label("Maps", systemImage: "map").font(.caption.weight(.semibold))
                }
                .tint(.yellow)
            }
        }
    }

    private func photoRows(_ info: PhotoInfo) -> [Row] {
        var rows: [Row] = []
        if let camera = info.camera { rows.append(Row(String(localized: "Camera"), camera)) }
        if let lens = info.lens { rows.append(Row(String(localized: "Lens"), lens)) }
        if info.width > 0 {
            let megapixels = Double(info.width * info.height) / 1_000_000
            rows.append(Row(String(localized: "Size"), "\(info.width) × \(info.height) · "
                            + String(format: "%.1f MP", megapixels)))
        }
        return rows
    }

    private func videoRows(_ info: PhotoInfo) -> [Row] {
        var rows: [Row] = []
        if let kind = shot.video?.kind { rows.append(Row(String(localized: "Kind"), ClipKind.display(kind))) }
        if let duration = info.duration { rows.append(Row(String(localized: "Duration"), CameraScreen.clipLength(duration))) }
        if let rate = info.frameRate { rows.append(Row(String(localized: "Frame rate"), String(format: "%.0f fps", rate))) }
        if let codec = info.codec { rows.append(Row(String(localized: "Codec"), codec)) }
        if let bitrate = info.bitrate {
            rows.append(Row(String(localized: "Bit rate"), String(format: "%.1f Mb/s", bitrate / 1_000_000)))
        }
        return rows
    }

    private func exposureRows(_ info: PhotoInfo) -> [Row] {
        var rows: [Row] = []
        if let shutter = info.shutter { rows.append(Row(String(localized: "Shutter"), shutter)) }
        if let aperture = info.aperture { rows.append(Row(String(localized: "Aperture"), aperture)) }
        if let iso = info.iso { rows.append(Row("ISO", iso)) }
        if let focal = info.focal { rows.append(Row(String(localized: "Focal length"), focal)) }
        if let bias = info.bias { rows.append(Row(String(localized: "Compensation"), bias)) }
        return rows
    }

    private func fileRows(_ info: PhotoInfo) -> [Row] {
        var rows = info.files.map { Row($0.name, $0.size.map(Self.bytes) ?? "—", detail: $0.kind) }
        if let raw = info.keptRawBytes {
            rows.append(Row(String(localized: "Negative kept in Kaona"), Self.bytes(raw),
                            detail: String(localized: "DNG, for editing")))
        }
        if rows.count > 1 {
            rows.append(Row(String(localized: "Total"), Self.bytes(info.files.compactMap(\.size).reduce(0, +)
                                                                   + (info.keptRawBytes ?? 0))))
        }
        return rows
    }

    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    // MARK: - Loading

    private func load() async {
        let loaded = await PhotoInfo.load(for: shot)
        info = loaded
        if let location = loaded.location,
           let placemark = try? await CLGeocoder().reverseGeocodeLocation(location).first {
            place = [placemark.name, placemark.locality, placemark.country]
                .compactMap { $0 }
                .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                .joined(separator: ", ")
        }
    }
}

/// A gallery page: the photograph or clip filling the screen, and its
/// information below it. Swipe up to read it; pull down from the top to close
/// the gallery's photo view, as Photos does.
struct PageWithInfo<Media: View>: View {
    let shot: ShotStore.Stored
    let lookName: (String?) -> String?
    /// The information button's request, for this page only.
    let infoRequest: InfoRequest?
    let onDismiss: () -> Void
    var onOpenMap: (CLLocation) -> Void = { _ in }
    @ViewBuilder let media: () -> Media

    struct InfoRequest: Equatable {
        let shotID: String
        let count: Int
    }

    @State private var closing = false

    var body: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        media()
                            .frame(width: geo.size.width, height: geo.size.height)
                        PhotoInfoPanel(shot: shot, lookName: lookName, onOpenMap: onOpenMap)
                            .id("info")
                            .padding(.bottom, 30)
                    }
                }
                // Pulled down past the top: close, like Done.
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top
                } action: { _, offset in
                    if offset < -90, !closing {
                        closing = true
                        onDismiss()
                    }
                }
                .onChange(of: infoRequest) { _, request in
                    guard request?.shotID == shot.id else { return }
                    withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("info", anchor: .top) }
                }
            }
        }
    }
}

/// What the library, the file and the app know about a photograph.
struct PhotoInfo {
    struct File {
        let name: String
        let kind: String
        let size: Int64?
    }

    var date: Date?
    var location: CLLocation?
    var width = 0
    var height = 0
    var camera: String?
    var lens: String?
    var shutter: String?
    var aperture: String?
    var iso: String?
    var focal: String?
    var bias: String?
    var files: [File] = []
    var keptRawBytes: Int64?
    var duration: Double?
    var frameRate: Float?
    var codec: String?
    var bitrate: Float?

    static func load(for shot: ShotStore.Stored) async -> PhotoInfo {
        var info = PhotoInfo()
        let ids = [shot.assetID] + (shot.neutralAssetID.map { [$0] } ?? [])
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var main: PHAsset?
        assets.enumerateObjects { asset, _, _ in
            if asset.localIdentifier == shot.assetID { main = asset }
            // The photograph first, then its negative, as they were written.
            for resource in PHAssetResource.assetResources(for: asset) {
                // The file size is not public API, but it is the only way to learn
                // a resource's size without reading the whole file - 80 MB for a
                // 48 MP negative.
                let size = (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value
                info.files.append(File(name: resource.originalFilename,
                                       kind: Self.kind(of: resource.uniformTypeIdentifier),
                                       size: size))
            }
        }
        if let raw = shot.rawURL,
           let size = try? FileManager.default.attributesOfItem(atPath: raw.path)[.size] as? NSNumber {
            info.keptRawBytes = size.int64Value
        }

        guard let asset = main else { return info }
        info.date = asset.creationDate
        info.location = asset.location
        info.width = asset.pixelWidth
        info.height = asset.pixelHeight

        if asset.mediaType == .video {
            info.duration = asset.duration
            if let clip = await PhotoLibrary.videoAsset(for: shot.assetID),
               let track = try? await clip.loadTracks(withMediaType: .video).first {
                info.frameRate = try? await track.load(.nominalFrameRate)
                info.bitrate = try? await track.load(.estimatedDataRate)
                if let format = try? await track.load(.formatDescriptions).first {
                    switch CMFormatDescriptionGetMediaSubType(format) {
                    case kCMVideoCodecType_HEVC: info.codec = "HEVC"
                    case kCMVideoCodecType_H264: info.codec = "H.264"
                    case kCMVideoCodecType_AppleProRes422: info.codec = "ProRes 422"
                    default: info.codec = nil
                    }
                }
            }
            return info
        }
        if let properties = await properties(of: asset) { info.read(properties) }
        return info
    }

    /// The file's own metadata, read from the image the library hands back.
    private static func properties(of asset: PHAsset) async -> [String: Any]? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.version = .current
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) {
                data, _, _, _ in
                guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                        as? [String: Any]
                else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: properties)
            }
        }
    }

    private mutating func read(_ properties: [String: Any]) {
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]

        if let model = tiff[kCGImagePropertyTIFFModel as String] as? String {
            camera = model
        }
        if let model = exif[kCGImagePropertyExifLensModel as String] as? String {
            lens = model
        }
        if let time = exif[kCGImagePropertyExifExposureTime as String] as? Double, time > 0 {
            shutter = time >= 1 ? String(format: "%.1f s", time)
                                : "1/\(Int((1 / time).rounded())) s"
        }
        if let f = exif[kCGImagePropertyExifFNumber as String] as? Double {
            aperture = String(format: "ƒ/%.1f", f)
        }
        if let isos = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int],
           let value = isos.first {
            iso = "\(value)"
        }
        let mm = exif[kCGImagePropertyExifFocalLength as String] as? Double
        let equivalent = exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? Int
        if let mm {
            focal = String(format: "%.1f mm", mm)
                + (equivalent.map { " (" + String(localized: "\($0) mm equivalent") + ")" } ?? "")
        } else if let equivalent {
            focal = String(localized: "\(equivalent) mm equivalent")
        }
        if let value = exif[kCGImagePropertyExifExposureBiasValue as String] as? Double,
           abs(value) > 0.01 {
            bias = String(format: "%+.1f EV", value)
        }
    }

    private static func kind(of type: String) -> String {
        let lower = type.lowercased()
        if lower.contains("dng") || lower.contains("raw") { return String(localized: "DNG negative") }
        if lower.contains("heic") || lower.contains("heif") { return "HEIF" }
        if lower.contains("jpeg") { return "JPEG" }
        if lower.contains("tiff") { return "TIFF" }
        if lower.contains("png") { return "PNG" }
        if lower.contains("quicktime") || lower.contains("mpeg-4") { return String(localized: "Video") }
        return type
    }
}
