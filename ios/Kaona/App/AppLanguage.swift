import Foundation
import SwiftUI
import ObjectiveC

/// The language the app speaks: English unless French is chosen in its
/// Settings, whatever the iPhone's own language.
///
/// Three things have to agree for that. SwiftUI's own texts follow the locale in
/// the environment, set at the root. Texts made in code with `String(localized:)`
/// come from `Bundle.main`, which is pointed at the chosen language's table - so a
/// change shows at once, without a restart. And the pieces iOS draws itself -
/// permission prompts, the photo picker - follow the app's preferred language,
/// which is written for the next launch; it is also what the iPhone's Settings
/// change when a language is chosen for Lumière there, and that choice is
/// adopted here.
enum AppLanguage: String, CaseIterable, Identifiable {
    // The suite's fifteen (kaona-os SUITE.md), each named in its own language.
    // The raw value is the .lproj folder: Simplified Chinese is zh-Hans, and
    // plain "pt" is the Portuguese iOS uses for Brazil.
    case english = "en", french = "fr", spanish = "es", german = "de", italian = "it",
         portuguese = "pt", dutch = "nl", polish = "pl", turkish = "tr", russian = "ru",
         arabic = "ar", swedish = "sv", japanese = "ja", korean = "ko", chinese = "zh-Hans"

    var id: String { rawValue }

    /// Each language in itself, as language lists show them.
    var name: String {
        switch self {
        case .english: return "English"
        case .french: return "Français"
        case .spanish: return "Español"
        case .german: return "Deutsch"
        case .italian: return "Italiano"
        case .portuguese: return "Português"
        case .dutch: return "Nederlands"
        case .polish: return "Polski"
        case .turkish: return "Türkçe"
        case .russian: return "Русский"
        case .arabic: return "العربية"
        case .swedish: return "Svenska"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        case .chinese: return "简体中文"
        }
    }

    var locale: Locale { Locale(identifier: rawValue) }

    /// Arabic reads from right to left; the rest of the fifteen from left to right.
    var layoutDirection: LayoutDirection { self == .arabic ? .rightToLeft : .leftToRight }

    /// The two-letter code, for what only wants that (the sign-in mail's language).
    var code: String { String(rawValue.prefix(2)) }

    static let key = "kaona.language"
    /// What this app last wrote as its preferred language, to tell a change made
    /// in the iPhone's Settings from its own.
    private static let writtenKey = "kaona.language.written"

    static var current: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .english
    }

    static func applyAtLaunch() {
        let defaults = UserDefaults.standard
        if let written = defaults.string(forKey: writtenKey),
           let preferred = (defaults.array(forKey: "AppleLanguages") as? [String])?.first,
           !preferred.hasPrefix(written),
           let chosen = allCases.first(where: { preferred.hasPrefix($0.rawValue) }) {
            defaults.set(chosen.rawValue, forKey: key)
        }
        apply(current)
    }

    /// The table first, then the setting: writing the setting is what makes
    /// SwiftUI redraw, and by then every lookup must already answer in the new
    /// language.
    static func apply(_ language: AppLanguage) {
        Bundle.useLanguage(language.rawValue)
        let defaults = UserDefaults.standard
        defaults.set([language.rawValue], forKey: "AppleLanguages")
        defaults.set(language.rawValue, forKey: writtenKey)
        defaults.set(language.rawValue, forKey: key)
    }
}

private var languageBundleKey: UInt8 = 0

/// `Bundle.main`, answering from one language's table.
private final class LanguageBundle: Bundle {
    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        guard let bundle = objc_getAssociatedObject(self, &languageBundleKey) as? Bundle else {
            return super.localizedString(forKey: key, value: value, table: tableName)
        }
        return bundle.localizedString(forKey: key, value: value, table: tableName)
    }
}

extension Bundle {
    /// Points `Bundle.main`'s translations at `code`'s `.lproj`.
    static func useLanguage(_ code: String) {
        if !(Bundle.main is LanguageBundle) { object_setClass(Bundle.main, LanguageBundle.self) }
        let table = Bundle.main.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:))
        objc_setAssociatedObject(Bundle.main, &languageBundleKey, table, .OBJC_ASSOCIATION_RETAIN)
    }
}
