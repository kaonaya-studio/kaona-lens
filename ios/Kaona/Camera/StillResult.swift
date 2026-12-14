import CoreImage
import CoreLocation
import Foundation

/// Everything one shutter press produced, before anything is thrown away.
///
/// The DNG used to be decoded and then dropped on the floor; keeping it here is
/// what lets the archival ProRAW actually reach the photo library.
struct StillResult {
    /// The untouched capture file - a ProRAW/Bayer DNG when the camera gave one.
    let rawData: Data?
    /// House-curved base: no look, no grain.
    let neutral: CIImage
    /// The full pipeline: base, look, intensity, grain.
    let looked: CIImage
    /// Everything the camera recorded about the exposure: EXIF, TIFF, maker note.
    let metadata: [String: Any]
    /// Disparity map, when the hardware produced one. Nil on a single-lens device,
    /// and nil at 48 MP, since that mode opens the bare wide angle - depth needs
    /// two viewpoints, and one lens has one.
    let disparity: CIImage?
    /// The settings this frame was actually rendered with, sampled at the shutter.
    /// Developing a ProRAW takes long enough for a slider to move in the meantime,
    /// and a photograph filed under a recipe it was not made with is worse than one
    /// filed under none.
    let settings: RenderPipeline.Settings
    /// Where it was taken, read at the press. Nil when location is off, refused,
    /// or stale. Carried separately from `metadata` because the library wants it as
    /// a `CLLocation`, not as an EXIF dictionary.
    var location: CLLocation? = nil
}
