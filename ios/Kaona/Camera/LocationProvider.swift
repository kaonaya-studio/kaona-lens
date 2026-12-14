import AVFoundation
import CoreLocation
import ImageIO

/// Where the photographer is, for the photographs' metadata.
///
/// Only while the camera is open, and only at the accuracy a photograph needs.
/// Ten metres is the precision GPS actually delivers in a street, and asking for
/// more keeps the radio working harder for digits nobody can use; the distance
/// filter stops it reporting every step of someone standing still to frame a shot.
///
/// The switch lives in Settings and is checked at the moment of reading, not only
/// when updates start - so turning it off takes effect on the very next frame
/// rather than on the next launch. A location is personal data written into files
/// that get shared, and the control over it should not lag.
final class LocationProvider: NSObject, CLLocationManagerDelegate {

    private let manager = CLLocationManager()
    private let lock = NSLock()
    private var latest: CLLocation?

    /// Five minutes. Older than that and the photographer may well be somewhere
    /// else, and a confidently wrong position is worse in a file than none at all.
    private let freshness: TimeInterval = 300

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 10
    }

    /// The position to write into a photograph, or nil - when switched off, when
    /// permission was refused, or when the last fix is too old to trust.
    /// Safe to call from any queue.
    var current: CLLocation? {
        guard SettingsStore.locationEnabled else { return nil }
        return lock.withLock {
            guard let latest, -latest.timestamp.timeIntervalSinceNow < freshness else {
                return nil
            }
            return latest
        }
    }

    func start() {
        guard SettingsStore.locationEnabled else {
            stop()
            return
        }
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            manager.startUpdatingLocation()
        default:
            break
        }
    }

    func stop() {
        manager.stopUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Diagnostics.log("location: authorisation \(status.rawValue)")
        if (status == .authorizedWhenInUse || status == .authorizedAlways),
           SettingsStore.locationEnabled {
            manager.startUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // A negative accuracy is Core Location saying the fix is invalid.
        guard let location = locations.last, location.horizontalAccuracy >= 0 else { return }
        lock.withLock { latest = location }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Diagnostics.log("location: \(error.localizedDescription)")
    }

    /// The EXIF GPS block for a position.
    ///
    /// Latitude and longitude are written unsigned with a hemisphere letter, and
    /// the time in UTC with a separate date - that is how the EXIF standard spells
    /// them, and readers that follow it strictly misplace a photograph by the width
    /// of the planet when given a signed number instead.
    static func gpsDictionary(for location: CLLocation) -> [String: Any] {
        let latitude = location.coordinate.latitude
        let longitude = location.coordinate.longitude

        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.timeZone = TimeZone(identifier: "UTC")
        time.dateFormat = "HH:mm:ss.SS"
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = TimeZone(identifier: "UTC")
        date.dateFormat = "yyyy:MM:dd"

        var gps: [String: Any] = [
            kCGImagePropertyGPSLatitude as String: abs(latitude),
            kCGImagePropertyGPSLatitudeRef as String: latitude >= 0 ? "N" : "S",
            kCGImagePropertyGPSLongitude as String: abs(longitude),
            kCGImagePropertyGPSLongitudeRef as String: longitude >= 0 ? "E" : "W",
            kCGImagePropertyGPSTimeStamp as String: time.string(from: location.timestamp),
            kCGImagePropertyGPSDateStamp as String: date.string(from: location.timestamp),
            kCGImagePropertyGPSHPositioningError as String: location.horizontalAccuracy,
        ]
        // Altitude only when the fix actually has one.
        if location.verticalAccuracy > 0 {
            gps[kCGImagePropertyGPSAltitude as String] = abs(location.altitude)
            gps[kCGImagePropertyGPSAltitudeRef as String] = location.altitude < 0 ? 1 : 0
        }
        return gps
    }
}

/// Writes the GPS block into the file AVFoundation produces - including the DNG.
///
/// Setting a location on the library asset puts the photograph on the map in
/// Photos, but it is a fact about the *library entry*, not the file. Export the
/// DNG to Lightroom and the location stays behind. The customizer puts it inside
/// the file itself, where every other application will find it.
final class LocationCustomizer: NSObject, AVCapturePhotoFileDataRepresentationCustomizer {
    private let gps: [String: Any]

    init(location: CLLocation) {
        self.gps = LocationProvider.gpsDictionary(for: location)
    }

    func replacementMetadata(for photo: AVCapturePhoto) -> [String: Any]? {
        var metadata = photo.metadata
        metadata[kCGImagePropertyGPSDictionary as String] = gps
        return metadata
    }
}
