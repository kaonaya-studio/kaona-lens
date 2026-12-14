import MapKit
import Photos
import SwiftUI

/// Every photograph that knows where it was taken, on one map.
///
/// Thumbnails rather than pins, as Photos does, and gathered into one with a
/// count wherever they would overlap: a year of walks round the same streets
/// would otherwise be a heap of squares. Touching a photograph opens it;
/// touching a group zooms in on it, or lays its photographs out when they were
/// all taken on the same spot and no amount of zooming would separate them.
struct PhotoMapView: View {
    let shots: [CameraViewModel.Shot]
    /// Where to open: a photograph's place, when the map is reached from its
    /// information. Nil shows every photograph.
    var focus: CLLocationCoordinate2D? = nil
    let onSelect: (CameraViewModel.Shot) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var places: [PhotoPlace]?
    @State private var group: PhotoGroup?

    private struct PhotoGroup: Identifiable {
        let id = UUID()
        let shots: [CameraViewModel.Shot]
    }

    var body: some View {
        NavigationStack {
            ZStack {
                if let places {
                    PhotoMapRepresentable(places: places, focus: focus,
                                          onOpen: { open($0) },
                                          onGroup: { ids in
                                              group = PhotoGroup(shots: ids.compactMap { id in
                                                  shots.first { $0.id == id }
                                              })
                                          })
                        .ignoresSafeArea(edges: .bottom)
                    if places.isEmpty { emptyNotice }
                } else {
                    ProgressView()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text("Map").font(.headline)
                        if let count = places?.count, count > 0 {
                            Text(count == 1 ? String(localized: "\(count) photo")
                                            : String(localized: "\(count) photos"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $group) { group in
                PhotoGroupSheet(shots: group.shots) { open($0.id) }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            let found = await PhotoPlace.load(for: shots)
            places = found
            Diagnostics.log("map: \(found.count) of \(shots.count) photographs have a place")
        }
    }

    private var emptyNotice: some View {
        VStack(spacing: 8) {
            Image(systemName: "map")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("No photo here knows where it was taken.")
                .font(.headline)
            Text("Photos taken with Save location on, in Settings, appear here.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .padding(32)
    }

    private func open(_ id: String) {
        guard let shot = shots.first(where: { $0.id == id }) else { return }
        group = nil
        onSelect(shot)
    }
}

/// One photograph's place on the map.
struct PhotoPlace {
    let shotID: String
    let assetID: String
    let coordinate: CLLocationCoordinate2D
    let date: Date
    let isVideo: Bool

    /// The places of those shots that have one, read from the library in one
    /// fetch. An edit saved without a place takes its original's.
    static func load(for shots: [CameraViewModel.Shot]) async -> [PhotoPlace] {
        await Task.detached(priority: .userInitiated) {
            var ids = Set<String>()
            for shot in shots {
                ids.insert(shot.assetID)
                if let neutral = shot.neutralAssetID { ids.insert(neutral) }
                if let original = shot.edit?.source.assetID { ids.insert(original) }
            }
            var located: [String: CLLocationCoordinate2D] = [:]
            var assets: [String: PHAsset] = [:]
            PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: nil)
                .enumerateObjects { asset, _, _ in
                    assets[asset.localIdentifier] = asset
                    if let location = asset.location { located[asset.localIdentifier] = location.coordinate }
                }
            PhotoThumbnails.shared.remember(assets)
            return shots.compactMap { shot -> PhotoPlace? in
                // Only photographs still in the library, as the gallery shows them.
                guard assets[shot.assetID] != nil else { return nil }
                let candidates = [shot.assetID, shot.neutralAssetID, shot.edit?.source.assetID]
                guard let coordinate = candidates.compactMap({ $0 }).lazy
                    .compactMap({ located[$0] }).first else { return nil }
                return PhotoPlace(shotID: shot.id, assetID: shot.assetID, coordinate: coordinate,
                                  date: shot.date, isVideo: shot.isVideo)
            }
        }.value
    }
}

// MARK: - The map

private struct PhotoMapRepresentable: UIViewRepresentable {
    let places: [PhotoPlace]
    let focus: CLLocationCoordinate2D?
    let onOpen: (String) -> Void
    let onGroup: ([String]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.register(PhotoAnnotationView.self,
                     forAnnotationViewWithReuseIdentifier: MKMapViewDefaultAnnotationViewReuseIdentifier)
        map.register(PhotoClusterView.self,
                     forAnnotationViewWithReuseIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier)
        // The photographs are the points of interest here.
        map.pointOfInterestFilter = .excludingAll
        map.overrideUserInterfaceStyle = .dark
        let annotations = places.map(PhotoAnnotation.init)
        map.addAnnotations(annotations)
        if let focus {
            map.setRegion(MKCoordinateRegion(center: focus, latitudinalMeters: 1200,
                                             longitudinalMeters: 1200), animated: false)
        } else if let region = Self.region(fitting: places.map(\.coordinate)) {
            map.setRegion(region, animated: false)
        }
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.parent = self
    }

    /// The smallest region showing all of them, with a margin, and never so
    /// close that a single photograph fills the screen with streets.
    static func region(fitting points: [CLLocationCoordinate2D]) -> MKCoordinateRegion? {
        guard let first = points.first else { return nil }
        var minLat = first.latitude, maxLat = first.latitude
        var minLon = first.longitude, maxLon = first.longitude
        for p in points {
            minLat = min(minLat, p.latitude); maxLat = max(maxLat, p.latitude)
            minLon = min(minLon, p.longitude); maxLon = max(maxLon, p.longitude)
        }
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
        let span = MKCoordinateSpan(latitudeDelta: min(170, max(0.01, (maxLat - minLat) * 1.4)),
                                    longitudeDelta: min(350, max(0.01, (maxLon - minLon) * 1.4)))
        return MKCoordinateRegion(center: center, span: span)
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: PhotoMapRepresentable

        init(_ parent: PhotoMapRepresentable) { self.parent = parent }

        func mapView(_ map: MKMapView, didSelect view: MKAnnotationView) {
            let annotation = view.annotation
            // Deselected at once, so the same one can be touched again.
            DispatchQueue.main.async { map.deselectAnnotation(annotation, animated: false) }
            if let photo = annotation as? PhotoAnnotation {
                parent.onOpen(photo.place.shotID)
            } else if let cluster = annotation as? MKClusterAnnotation {
                let members = cluster.memberAnnotations.compactMap { $0 as? PhotoAnnotation }
                guard !members.isEmpty else { return }
                // Taken on the same spot: zooming would never part them.
                let points = members.map { MKMapPoint($0.coordinate) }
                let spread = points.map { $0.distance(to: points[0]) }.max() ?? 0
                if spread < 40 || map.region.span.latitudeDelta < 0.002 {
                    parent.onGroup(members.sorted { $0.place.date > $1.place.date }.map(\.place.shotID))
                } else {
                    map.showAnnotations(members, animated: true)
                }
            }
        }
    }
}

private final class PhotoAnnotation: NSObject, MKAnnotation {
    let place: PhotoPlace
    var coordinate: CLLocationCoordinate2D { place.coordinate }

    init(_ place: PhotoPlace) { self.place = place }
}

/// A photograph on the map: its thumbnail, framed in white.
private class PhotoTileView: MKAnnotationView {
    static let side: CGFloat = 50
    let imageView = UIImageView()
    let videoMark = UIImageView(image: UIImage(systemName: "play.fill"))
    private var request: PHImageRequestID?
    private var shownAssetID: String?

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        backgroundColor = .white
        layer.cornerRadius = 9
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.45
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 2)
        imageView.frame = bounds.insetBy(dx: 2.5, dy: 2.5)
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 7
        imageView.backgroundColor = UIColor(white: 0.2, alpha: 1)
        addSubview(imageView)
        videoMark.tintColor = .white
        videoMark.frame = CGRect(x: 6, y: Self.side - 18, width: 12, height: 12)
        videoMark.layer.shadowColor = UIColor.black.cgColor
        videoMark.layer.shadowOpacity = 0.6
        videoMark.layer.shadowRadius = 2
        videoMark.isHidden = true
        addSubview(videoMark)
        collisionMode = .rectangle
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func prepareForReuse() {
        super.prepareForReuse()
        if let request { PhotoThumbnails.shared.cancel(request) }
        request = nil
        shownAssetID = nil
        imageView.image = nil
    }

    func show(_ place: PhotoPlace?) {
        videoMark.isHidden = !(place?.isVideo ?? false)
        guard let place, place.assetID != shownAssetID else { return }
        if let request { PhotoThumbnails.shared.cancel(request) }
        shownAssetID = place.assetID
        imageView.image = nil
        let wanted = place.assetID
        request = PhotoThumbnails.shared.image(for: wanted, side: Self.side) { [weak self] image in
            guard let self, self.shownAssetID == wanted else { return }
            self.imageView.image = image
        }
    }
}

private final class PhotoAnnotationView: PhotoTileView {
    override var annotation: MKAnnotation? {
        didSet {
            clusteringIdentifier = "photo"
            displayPriority = .defaultHigh
            show((annotation as? PhotoAnnotation)?.place)
        }
    }
}

/// Several photographs too close to show apart: the newest one, and how many.
private final class PhotoClusterView: PhotoTileView {
    private let count = UILabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        count.font = .systemFont(ofSize: 12, weight: .bold)
        count.textColor = .black
        count.backgroundColor = .white
        count.textAlignment = .center
        count.layer.cornerRadius = 10
        count.clipsToBounds = true
        addSubview(count)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var annotation: MKAnnotation? {
        didSet {
            displayPriority = .required
            guard let cluster = annotation as? MKClusterAnnotation else { return }
            let members = cluster.memberAnnotations.compactMap { $0 as? PhotoAnnotation }
            show(members.max { $0.place.date < $1.place.date }?.place)
            count.text = "\(cluster.memberAnnotations.count)"
            let width = max(20, count.intrinsicContentSize.width + 10)
            count.frame = CGRect(x: Self.side - width + 6, y: -8, width: width, height: 20)
        }
    }
}

// MARK: - Thumbnails

/// Small pictures of library photographs, for the map and its groups.
final class PhotoThumbnails {
    static let shared = PhotoThumbnails()
    private let manager = PHCachingImageManager()
    private let cache = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var assets: [String: PHAsset] = [:]

    /// Assets already fetched, kept so each thumbnail does not fetch its own.
    func remember(_ found: [String: PHAsset]) {
        lock.lock()
        assets.merge(found) { $1 }
        lock.unlock()
    }

    private func asset(_ id: String) -> PHAsset? {
        lock.lock()
        let known = assets[id]
        lock.unlock()
        if let known { return known }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
        if let fetched { remember([id: fetched]) }
        return fetched
    }

    /// The thumbnail, on the main queue: a rough one first if the good one takes
    /// time, then the good one.
    @discardableResult
    func image(for id: String, side: CGFloat, completion: @escaping (UIImage?) -> Void) -> PHImageRequestID? {
        let key = "\(id)|\(Int(side))" as NSString
        if let hit = cache.object(forKey: key) {
            completion(hit)
            return nil
        }
        guard let asset = asset(id) else {
            completion(nil)
            return nil
        }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let pixels = side * 3
        return manager.requestImage(for: asset, targetSize: CGSize(width: pixels, height: pixels),
                                    contentMode: .aspectFill, options: options) { [weak self] image, info in
            if let image, (info?[PHImageResultIsDegradedKey] as? Bool) != true {
                self?.cache.setObject(image, forKey: key)
            }
            DispatchQueue.main.async { completion(image) }
        }
    }

    func cancel(_ request: PHImageRequestID) { manager.cancelImageRequest(request) }
}

// MARK: - A group taken on one spot

private struct PhotoGroupSheet: View {
    let shots: [CameraViewModel.Shot]
    let onSelect: (CameraViewModel.Shot) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 3)], spacing: 3) {
                    ForEach(shots) { shot in
                        Button { onSelect(shot) } label: { PhotoCell(shot: shot) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(3)
            }
            .navigationTitle(shots.count == 1 ? String(localized: "\(shots.count) photo")
                                              : String(localized: "\(shots.count) photos"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }

    private struct PhotoCell: View {
        let shot: CameraViewModel.Shot
        @State private var image: UIImage?

        var body: some View {
            Color(white: 0.15)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if shot.isVideo {
                        Image(systemName: "play.fill")
                            .font(.caption)
                            .foregroundStyle(.white)
                            .shadow(radius: 2)
                            .padding(6)
                    }
                }
                .clipped()
                .onAppear {
                    PhotoThumbnails.shared.image(for: shot.assetID, side: 110) { image = $0 }
                }
        }
    }
}
