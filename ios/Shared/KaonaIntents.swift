import AppIntents

/// Opens the app from a Control Centre button, the Action button, or the Lock
/// Screen.
///
/// This file is compiled into **both** targets, and that is the whole point. An
/// intent that lives only in the extension is one the app has never heard of, so
/// when iOS runs it with `openAppWhenRun` there is nothing on the app side to
/// resolve it against - the button lights up, the intent runs, and nothing opens.
/// Sharing the declaration means both processes agree on what the button means.
struct OpenKaonaIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Kaona"
    static let description = IntentDescription("Opens Kaona on the capture screen.")

    /// The button cannot photograph anything itself: Control Centre runs it in an
    /// extension with no camera and no foreground. Handing over the foreground is
    /// the most it can do, and it is what Leica's button does too.
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        .result()
    }
}

/// The Camera Control's intent, and what makes Lumière selectable for the button.
///
/// A control whose action is a `CameraCaptureIntent` is the second half of the
/// pair iOS asks for, beside the locked capture extension: together they put the
/// app in the Camera Control's list. Unlocked, it opens the app; locked, the
/// extension. Compiled into all three targets for the same reason as the intent
/// above.
struct KaonaCaptureIntent: CameraCaptureIntent {
    /// Nothing is handed from the extension to the app yet.
    struct Context: Codable {}
    typealias AppContext = Context

    static let title: LocalizedStringResource = "Shoot with Kaona"
    static let description = IntentDescription("Opens Kaona ready to shoot.")

    @MainActor
    func perform() async throws -> some IntentResult {
        .result()
    }
}
