import Foundation

/// Lens's own favourites: the star in the viewer. A list kept by the app and
/// nowhere else - nothing is written to the photo library and no permission is
/// asked - to find again the photographs (and their looks) one liked, in Lens.
///
/// The heart beside it is the other favourite, the library's own
/// (`PhotoLibrary.isFavorite`), which the phone's Photos shows too.
///
/// Kept under "lens." and not "kaona.": `AccountSync` copies every "kaona."
/// setting to the account, and this list stays on the phone.
enum Starred {
    private static let key = "lens.starred"

    static func contains(_ id: String) -> Bool {
        UserDefaults.standard.stringArray(forKey: key)?.contains(id) ?? false
    }

    static func set(_ id: String, _ on: Bool) {
        var ids = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        if on { ids.insert(id) } else { ids.remove(id) }
        UserDefaults.standard.set(ids.sorted(), forKey: key)
    }
}

/// Whether the heart may write to the photo library: asked once, in a sentence,
/// on the first tap of the heart. Refused, the heart goes and only the star
/// stays. On the phone only, like the star.
enum LibraryHeart {
    enum Consent: String {
        case unasked, allowed, refused
    }

    private static let key = "lens.heartConsent"

    static var consent: Consent {
        get { UserDefaults.standard.string(forKey: key).flatMap(Consent.init) ?? .unasked }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

/// The star's gesture: `check`, the star drawn like the check mark - chosen
/// by Lucas on his iPhone on 30/11 over the kit's `like` without its sound.
/// Debug builds can still switch it from the star's own menu (a long press).
enum StarGesture: String {
    case like, check

    private static let key = "lens.starGesture"

    static var current: StarGesture {
        get { UserDefaults.standard.string(forKey: key).flatMap(StarGesture.init) ?? .check }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}
