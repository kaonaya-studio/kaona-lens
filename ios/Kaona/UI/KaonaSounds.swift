import AVFoundation
import SwiftUI

/// The interface sounds of the Kaona suite (Kaona Kit 1.3.0, the same WAVs
/// since 1.0.0): drop is a photograph made a favourite; click, notify and open
/// are only heard when their type is switched back on in Settings.
///
/// The WAVs in Resources/Sounds are the kit's own files, byte for byte - the
/// kit is kept, untouched, in vendor/kaona-kit/1.3.0 at the repository's root.
/// They already carry the kit's volume (0.8) and each sound's own level, so
/// they play at 1.
enum KaonaSound: String, CaseIterable {
    case shutter, done, cancel, error, drop, click, notify, open
    case toggleOn = "toggle-on", toggleOff = "toggle-off"

    /// Its type, as `groupe` in the kit's sons.json.
    var group: KaonaSoundGroup {
        switch self {
        case .click: .click
        case .toggleOn, .toggleOff: .toggles
        case .notify: .notify
        case .done, .cancel, .error: .feedback
        case .open, .drop, .shutter: .windows
        }
    }
}

/// The sound types of Kaona Kit 1.3.0 that a phone has - every one but hover,
/// which needs a pointer. The raw values are the kit's ids, stored as they are
/// under `kaona:sons:off`, the key the whole suite shares.
enum KaonaSoundGroup: String, CaseIterable, Identifiable {
    case click, toggles, notify, feedback, windows

    var id: String { rawValue }

    /// The setting's label, the suite's English (fiche 35).
    var label: LocalizedStringKey {
        switch self {
        case .click: "Clicks"
        case .toggles: "Switches on / off"
        case .notify: "Notifications and messages"
        case .feedback: "Done, copy, cancel, error"
        case .windows: "Windows, drops, capture"
        }
    }

    /// Played when the type is switched back on, as the kit's settings block
    /// does: the first sound of the type in sons.json.
    var sample: KaonaSound {
        switch self {
        case .click: .click
        case .toggles: .toggleOn
        case .notify: .notify
        case .feedback: .done
        case .windows: .open
        }
    }
}

/// Main thread only.
enum KaonaSounds {
    /// The suite's key, the same as the web kit's `localStorage['kaona:sons']`:
    /// "off" mutes, anything else - nothing written yet included - plays.
    static let key = "kaona:sons"

    static var isOn: Bool { UserDefaults.standard.string(forKey: key) != "off" }

    static func setOn(_ on: Bool) {
        UserDefaults.standard.set(on ? "on" : "off", forKey: key)
    }

    /// The types switched off, the same key and the same array of strings as
    /// the web kit's `localStorage['kaona:sons:off']`. Kept when every sound is
    /// switched off, so switching them back on finds the types as they were.
    /// Ids this app does not know are kept too. Not a "kaona." key: the account
    /// sync does not carry it.
    static let mutedKey = "kaona:sons:off"

    static var mutedGroups: [String] {
        UserDefaults.standard.stringArray(forKey: mutedKey) ?? []
    }

    static func isMuted(_ group: KaonaSoundGroup) -> Bool {
        mutedGroups.contains(group.rawValue)
    }

    static func setMuted(_ group: KaonaSoundGroup, _ muted: Bool) {
        var list = mutedGroups.filter { $0 != group.rawValue }
        if muted { list.append(group.rawValue) }
        UserDefaults.standard.set(list, forKey: mutedKey)
    }

    /// Whether this sound would be heard: every sound on, and its type too.
    static func plays(_ sound: KaonaSound) -> Bool {
        isOn && !isMuted(sound.group)
    }

    /// False while the camera holds the microphone. In video mode the capture
    /// session owns the audio session - it switched it to recording - and a
    /// sound played then would be heard in the clip, or would take the session
    /// back from it. Set by the camera.
    static var isAllowed: () -> Bool = { true }

    private static var players: [KaonaSound: AVAudioPlayer] = [:]

    /// Loads them all, so the first shutter does not wait for a file to open.
    static func prepare() {
        for sound in KaonaSound.allCases where players[sound] == nil {
            players[sound] = load(sound)
        }
    }

    static func play(_ sound: KaonaSound) {
        guard plays(sound), isAllowed() else { return }
        // Ambient: the ring/silent switch is obeyed, as the system camera does,
        // and the music someone is listening to keeps playing under the sound.
        // Set again each time because video mode's capture session changes it.
        let session = AVAudioSession.sharedInstance()
        if session.category != .ambient {
            try? session.setCategory(.ambient)
        }
        guard let player = players[sound] ?? load(sound) else { return }
        players[sound] = player
        player.currentTime = 0
        player.play()
    }

    private static func load(_ sound: KaonaSound) -> AVAudioPlayer? {
        guard let url = Bundle.main.url(forResource: sound.rawValue, withExtension: "wav"),
              let player = try? AVAudioPlayer(contentsOf: url) else {
            Diagnostics.log("sounds: \(sound.rawValue).wav could not be loaded")
            return nil
        }
        player.prepareToPlay()
        return player
    }
}

extension Binding where Value == Bool {
    /// A switch that answers with toggle-on / toggle-off.
    ///
    /// In the setter, so only the hand on the switch makes a sound: a value that
    /// changes because Kaona ID brought the setting from another phone does not.
    func sounding() -> Binding<Bool> {
        Binding(get: { wrappedValue }, set: { on in
            wrappedValue = on
            KaonaSounds.play(on ? .toggleOn : .toggleOff)
        })
    }
}
