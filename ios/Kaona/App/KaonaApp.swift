import SwiftUI

@main
struct KaonaApp: App {
    /// Attached for one method: SwiftUI has no way to answer the orientation
    /// question, and video mode needs landscape while photo mode must not have it.
    @UIApplicationDelegateAdaptor(KaonaAppDelegate.self) private var delegate

    /// Built once, at launch: the `CIContext` is expensive and must be shared by
    /// the preview and the still path so both go through the same code.
    private let pipeline = RenderPipeline()

    /// English unless French is chosen in Settings; see AppLanguage.
    @AppStorage(AppLanguage.key) private var language = AppLanguage.english.rawValue

    init() {
        // First, while the log and the settings still tell a new install from
        // an update: a session the keychain kept from a deleted install is
        // forgotten.
        let forgotten = KaonaAPI.Session.forgetIfNewInstall()
        SettingsMigration.run()
        AppLanguage.applyAtLaunch()
        Diagnostics.startRun()
        if forgotten { Diagnostics.log("account: a session kept from a previous install was forgotten") }
        if let report = SettingsMigration.report { Diagnostics.log(report) }
        RenderPipeline.preloadKernels()
        // Kaona ID, for those who signed in: without a session this does nothing.
        Task { @MainActor in KaonaAccount.shared.start() }
    }

    var body: some Scene {
        WindowGroup {
            if let pipeline {
                CameraScreen(pipeline: pipeline)
                    .statusBarHidden()
                    // The link of the Kaona ID sign-in mail.
                    .onOpenURL { url in Task { await KaonaAccount.shared.signIn(link: url) } }
                    .environment(\.locale, (AppLanguage(rawValue: language) ?? .english).locale)
                    .environment(\.layoutDirection, (AppLanguage(rawValue: language) ?? .english).layoutDirection)
            } else {
                VStack(spacing: 12) {
                    Text("Metal is unavailable")
                        .font(.headline)
                    Text("Kaona needs a Metal-capable device. The simulator has no camera either — run on hardware.")
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                .padding(32)
            }
        }
    }
}
