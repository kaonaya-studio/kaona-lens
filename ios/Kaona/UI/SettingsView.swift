import SwiftUI

/// App-wide preferences: the things that are true of every photograph rather than
/// of the one being taken.
///
/// Look, grain and framing deliberately stay on the capture screen. What lives
/// here is the shape of the output and the cost of keeping it - decisions made
/// once and then forgotten.
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @AppStorage(SettingsStore.jpegQualityKey) private var jpegQuality: Double = 0.95
    @AppStorage(SettingsStore.sessionLimitKey) private var sessionLimit: Int = 20
    @AppStorage(SettingsStore.previewEdgeKey) private var previewEdge: Double = 1600
    @AppStorage(SettingsStore.nightTargetKey) private var nightTarget: Double = 0.38
    @AppStorage(SettingsStore.locationKey) private var savesLocation: Bool = true
    @AppStorage(SettingsStore.mirrorKey) private var mirrorsSelfies: Bool = true
    @AppStorage(SettingsStore.qrKey) private var scansQRCodes: Bool = true
    @AppStorage("kaona.settings.adaptivePresets") private var adaptivePresets: Bool = true
    @AppStorage(SettingsStore.flickerKey) private var antiFlickerHz: Int = SettingsStore.defaultFlickerHz
    /// The suite's Sounds switch (Kaona Kit): "off" mutes, on by default.
    @AppStorage(KaonaSounds.key) private var sounds = "on"
    /// The sound types switched off (`kaona:sons:off`), read again after each change.
    @State private var mutedGroups = KaonaSounds.mutedGroups

    @ObservedObject private var store = Store.shared
    @State private var showsPro = false
    /// Read so that this screen redraws in the new language as soon as it is
    /// chosen, texts made in code included.
    @Environment(\.locale) private var locale
    @AppStorage(AppLanguage.key) private var language = AppLanguage.english.rawValue

    let diagnostics: [(String, String)]
    /// For the presets list, which acts on the camera's looks and recipes.
    let model: CameraViewModel

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { showsPro = true } label: {
                        HStack {
                            Label("Kaona Pro", systemImage: "sparkles")
                            Spacer()
                            Text(store.isPro ? String(localized: "Unlocked") : String(localized: "Unlock"))
                                .foregroundStyle(store.isPro ? .green : .yellow)
                        }
                    }
                    .sheet(isPresented: $showsPro) { ProView() }
                }

                // Optional: the camera never asks for it.
                Section {
                    AccountRow()
                }

                Section {
                    Picker(selection: Binding(get: { AppLanguage(rawValue: language) ?? .english },
                                              set: { AppLanguage.apply($0) })) {
                        ForEach(AppLanguage.allCases) { Text(verbatim: $0.name).tag($0) }
                    } label: {
                        Label("Language", systemImage: "globe")
                    }
                } footer: {
                    Text("Permission requests and other screens drawn by iOS change language the next time Kaona opens.")
                }

                // The suite's sounds (Kaona Kit 1.3.0): all of them, then one
                // switch per type. No hover row: a phone has no pointer.
                Section {
                    Toggle(isOn: Binding(get: { sounds != "off" }, set: { on in
                        // Heard either way: the switch turned on answers once on,
                        // and turned off says so before it falls silent.
                        if on { sounds = "on"; KaonaSounds.play(.toggleOn) }
                        else { KaonaSounds.play(.toggleOff); sounds = "off" }
                    })) {
                        Label("Interface sounds", systemImage: "speaker.wave.2")
                    }
                } footer: {
                    Text("Short sounds for clicks, switches, notifications and windows.")
                }

                if sounds != "off" {
                    Section {
                        ForEach(KaonaSoundGroup.allCases) { group in
                            Toggle(group.label, isOn: Binding(get: { !mutedGroups.contains(group.rawValue) }, set: { on in
                                KaonaSounds.setMuted(group, !on)
                                mutedGroups = KaonaSounds.mutedGroups
                                // Switched back on, the type is heard once.
                                if on { KaonaSounds.play(group.sample) }
                            }))
                        }
                    } header: {
                        Text("Sound types")
                    }
                }

                Section {
                    NavigationLink {
                        PresetManager(model: model)
                    } label: {
                        Label("Presets & LUTs", systemImage: "camera.filters")
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("JPEG quality")
                            Spacer()
                            Text(String(format: "%.2f", jpegQuality))
                                .foregroundStyle(.secondary)
                                .monospaced()
                        }
                        Slider(value: $jpegQuality, in: 0.6...1.0, step: 0.01)
                    }
                } header: {
                    Text("Output")
                } footer: {
                    Text("Past 0.95 the file grows quickly for differences no eye will find. The lossless copy is the ProRAW DNG.")
                }

                Section {
                    Stepper("Keep \(sessionLimit) shots", value: $sessionLimit, in: 5...60, step: 5)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Editable size")
                            Spacer()
                            Text("\(Int(previewEdge)) px")
                                .foregroundStyle(.secondary)
                                .monospaced()
                        }
                        Slider(value: $previewEdge, in: 800...3000, step: 200)
                    }
                } header: {
                    Text("Session gallery")
                } footer: {
                    Text("Each shot is held twice, with and without its look, so it can be compared and re-graded. Bigger and more of them means better edits and more memory; this is the trade-off that used to crash the app when it was keeping whole 48 MP frames.")
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Night brightness")
                            Spacer()
                            Text(String(format: "%.2f", nightTarget))
                                .foregroundStyle(.secondary)
                                .monospaced()
                        }
                        Slider(value: $nightTarget, in: 0.15...0.55, step: 0.01)
                    }
                } header: {
                    Text("Night mode")
                } footer: {
                    Text("How bright a stacked night frame is lifted to. The sensor's own limits are spent long before this point; what makes the lift survivable is that averaging a dozen frames removed most of the noise. Raise it and the picture brightens, until the lift starts finding grain instead of detail - which is the honest end of the range.")
                }

                Section {
                    Picker("Anti-flicker", selection: $antiFlickerHz) {
                        Text("50 Hz").tag(50)
                        Text("60 Hz").tag(60)
                        Text("Off").tag(0)
                    }
                } header: {
                    Text("Slow motion")
                } footer: {
                    Text("Mains lighting flickers at twice its frequency - 100 or 120 times a second - and slow motion's short exposures catch it as a pulsing picture. With this on, slow motion films at rates whose exposure spans whole flicker cycles (100 fps for 50 Hz, 120 fps for 60 Hz) when the light is artificial. 50 Hz is Europe, Africa, most of Asia; 60 Hz the Americas, Korea, Taiwan. 8x cannot be made flicker-free.")
                }

                Section {
                    Toggle("Adaptive presets", isOn: $adaptivePresets.sounding())
                } footer: {
                    Text("Before a Lightroom preset is applied, each photograph - and the viewfinder, live - is brought to a common base: exposure, white balance, black and white points. A preset made on someone else's photograph then looks as intended on yours, in any light.")
                }

                Section {
                    Toggle("Scan QR codes", isOn: $scansQRCodes.sounding())
                } footer: {
                    Text("Shows a button when a QR code is in view. Nothing opens until you tap it; links open in your default browser, other text is copied.")
                }

                Section {
                    Toggle("Mirror selfies", isOn: $mirrorsSelfies.sounding())
                } footer: {
                    Text("Saves front-camera photographs the way the viewfinder shows them, as in a mirror. Off keeps them the right way round, as other people see you - text in the picture reads correctly.")
                }

                Section {
                    Toggle("Save location", isOn: $savesLocation.sounding())
                } footer: {
                    Text("Writes where each photograph was taken into the file - the DNG as well as the JPEG and HEIF - and into the library, so it appears on the map in Photos. Off means nothing is recorded from the next shot on; photographs already taken keep what they have.")
                }

                Section("Diagnostics") {
                    ForEach(diagnostics, id: \.0) { name, value in
                        HStack {
                            Text(name)
                            Spacer()
                            Text(value)
                                .foregroundStyle(.secondary)
                                .monospaced()
                                .font(.caption)
                        }
                    }
                }

                Section {
                    NavigationLink("Privacy policy") { PrivacyPolicyView() }
                }

                Section {
                    Button("Reset all settings", role: .destructive) {
                        SettingsStore.resetAll()
                        dismiss()
                    }
                }
            }
            .environment(\.locale, locale)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// One place that knows the defaults keys, so a reset cannot miss one.
enum SettingsStore {
    static let jpegQualityKey = "kaona.settings.jpegQuality"
    static let sessionLimitKey = "kaona.settings.sessionLimit"
    static let previewEdgeKey = "kaona.settings.previewEdge"
    static let nightTargetKey = "kaona.settings.nightTarget"
    static let diagnosticsKey = "kaona.settings.diagnostics"
    static let locationKey = "kaona.settings.location"
    static let mirrorKey = "kaona.settings.mirrorSelfies"
    static let qrKey = "kaona.settings.scanQR"
    static let flickerKey = "kaona.settings.antiFlickerHz"
    static let slowFactorKey = "kaona.settings.slowFactor"
    static let slowRampKey = "kaona.settings.slowRamp"
    static let timeLapseKey = "kaona.settings.timeLapseInterval"

    static var jpegQuality: CGFloat {
        let stored = UserDefaults.standard.double(forKey: jpegQualityKey)
        return stored > 0 ? CGFloat(stored) : 0.95
    }

    static var sessionLimit: Int {
        let stored = UserDefaults.standard.integer(forKey: sessionLimitKey)
        return stored > 0 ? stored : 20
    }

    static var previewEdge: CGFloat {
        let stored = UserDefaults.standard.double(forKey: previewEdgeKey)
        return stored > 0 ? CGFloat(stored) : 1600
    }

    /// On unless turned off - but nothing is recorded until iOS has asked, and the
    /// photographer has said yes.
    static var locationEnabled: Bool {
        UserDefaults.standard.object(forKey: locationKey) as? Bool ?? true
    }

    /// On unless turned off: a selfie saved as the preview showed it, the way the
    /// photographer saw themselves, which is what Apple's camera does by default.
    /// The mains frequency whose flicker slow motion avoids: 50, 60, or 0 for off.
    static var antiFlickerHz: Int {
        UserDefaults.standard.object(forKey: flickerKey) as? Int ?? defaultFlickerHz
    }

    /// From the phone's region, since that is where the lamps are.
    static var defaultFlickerHz: Int {
        let sixty: Set<String> = ["US", "CA", "MX", "BR", "CO", "VE", "EC", "PE", "CR",
                                  "PA", "GT", "HN", "SV", "NI", "DO", "PR", "CU", "BS",
                                  "BZ", "JM", "TT", "GU", "KR", "TW", "PH", "SA", "LR"]
        let region = Locale.current.region?.identifier ?? ""
        return sixty.contains(region) ? 60 : 50
    }

    /// How many times slower slow motion plays: 2, 4 or 8. Four by default -
    /// eight, the 240 fps Apple plays at, was found too slow for most things.
    static var slowFactor: Int {
        let stored = UserDefaults.standard.integer(forKey: slowFactorKey)
        return [2, 4, 8].contains(stored) ? stored : 4
    }

    /// Normal speed at both ends of a slow-motion clip, as Apple's camera does.
    static var slowRamp: Bool {
        UserDefaults.standard.object(forKey: slowRampKey) as? Bool ?? true
    }

    /// Seconds between time-lapse frames; 0 is Auto, the default.
    static var timeLapseInterval: Double {
        UserDefaults.standard.object(forKey: timeLapseKey) as? Double ?? 0
    }

    /// On unless turned off.
    static var scanQRCodes: Bool {
        UserDefaults.standard.object(forKey: qrKey) as? Bool ?? true
    }

    static var mirrorSelfies: Bool {
        UserDefaults.standard.object(forKey: mirrorKey) as? Bool ?? true
    }

    static var nightTarget: Float {
        let stored = UserDefaults.standard.double(forKey: nightTargetKey)
        return stored > 0 ? Float(stored) : 0.38
    }

    /// Clears the capture settings too, not only the ones on this screen: a reset
    /// that leaves half the state behind is worse than none.
    static func resetAll() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("kaona.") {
            defaults.removeObject(forKey: key)
        }
    }
}
