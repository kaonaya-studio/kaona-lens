import Foundation

/// The settings of the app's first builds, kept under its working name -
/// "lumiere.look", "lumiere.grain" and the rest - carried over to Kaona's own,
/// once.
///
/// The data in Documents needs no such step: its files never carried the name.
enum SettingsMigration {
    private static let oldPrefix = "lumiere."
    private static let doneKey = "kaona.settingsMigrated"

    /// What was carried over, to be logged once the log is open.
    static private(set) var report: String?

    static func run() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }
        var moved = 0
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(oldPrefix) {
            let renamed = "kaona." + key.dropFirst(oldPrefix.count)
            if defaults.object(forKey: renamed) == nil { defaults.set(value, forKey: renamed) }
            defaults.removeObject(forKey: key)
            moved += 1
        }
        defaults.set(true, forKey: doneKey)
        if moved > 0 { report = "settings: \(moved) carried over from the working name" }
    }
}
