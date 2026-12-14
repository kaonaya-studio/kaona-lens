import SwiftUI
import UIKit

/// A bug report, sent by the person from the button beside Settings: the kind
/// of problem, what they wrote, a way to answer them if they give one, the
/// iPhone and the versions, and - if they leave it in - the last lines of the
/// technical log. Nothing is sent any other way, and nothing without them
/// tapping Send.
///
/// It goes to the Kaona suite's relay (kaona-os, `/api/kaona-os/bug-report`),
/// which passes it on to the developer, exactly as Android's `BugReport.kt`
/// does. No Discord webhook address is ever in the app: anyone who unpacked it
/// could read one and post to the channel. The relay holds its own, and limits
/// how often it can be called.
enum BugReport {
    private static let relay = URL(string: "https://os.lucasmoreau.fr/api/kaona-os/bug-report")!

    /// What the relay accepts: a message of 8 to 2000 characters, a contact of
    /// 120 at most, diagnostics of 650 at most.
    static let minLength = 8
    static let maxLength = 2000
    static let maxContact = 120
    private static let logTail = 600

    /// One report a minute at most: a stuck button must not flood the channel.
    private static let pause: TimeInterval = 60
    /// Outside the "kaona." keys: the account's sync carries those to the
    /// server and other phones, and this pause belongs to this phone alone.
    private static let lastKey = "com.lucasmoreau.kaona.bugReport.last"

    /// The relay's categories (`bug`, `crash`, `ui`, `performance`, `other`).
    enum Kind: String, CaseIterable, Identifiable {
        case bug, crash, ui, performance, other
        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .bug: return "Bug"
            case .crash: return "Crash or freeze"
            case .ui: return "Display or layout"
            case .performance: return "Performance"
            case .other: return "Other or suggestion"
            }
        }
    }

    enum Outcome {
        case sent, tooSoon, tooShort, failed
    }

    /// On the main actor, where `UIDevice` and the app's language are read;
    /// the request itself is awaited, so the screen is never held up.
    @MainActor
    static func send(kind: Kind, message: String, contact: String, includeLog: Bool) async -> Outcome {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= minLength else { return .tooShort }
        let defaults = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        if now - defaults.double(forKey: lastKey) < pause { return .tooSoon }

        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
        var payload: [String: String] = [
            "app": "Kaona Lens iOS",
            "version": version,
            "platform": "iOS \(UIDevice.current.systemVersion) · \(machine)",
            "locale": AppLanguage.current.code,
            "category": kind.rawValue,
            "message": clipped(text, to: maxLength),
        ]
        // Given by the person, sent as they wrote it and never written to the log.
        let reachable = contact.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reachable.isEmpty { payload["contact"] = String(reachable.prefix(maxContact)) }
        // The end of the log, which is where a fault that just happened is - as
        // much of it as the relay keeps.
        if includeLog {
            let tail = Diagnostics.tail(logTail)
            payload["diagnostics"] = tail.isEmpty ? "(empty)" : tail
        }

        var request = URLRequest(url: relay, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("Kaona/\(info["CFBundleShortVersionString"] as? String ?? "?") (iOS)", forHTTPHeaderField: "User-Agent")
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (_, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch code {
            case 200..<300:
                defaults.set(now, forKey: lastKey)
                Diagnostics.log("bug report: sent (\(text.count) characters\(includeLog ? ", with the log" : ""))")
                return .sent
            case 429:
                Diagnostics.log("bug report: the relay asks to wait")
                return .tooSoon
            default:
                Diagnostics.log("bug report: refused, HTTP \(code)")
                return .failed
            }
        } catch {
            Diagnostics.log("bug report: not sent - \((error as NSError).domain) \((error as NSError).code)")
            return .failed
        }
    }

    /// At most `limit` UTF-16 units, as the relay counts them (JavaScript's
    /// `length`): an emoji is one character here but two there. Cut on a
    /// character, never inside one, and marked with an ellipsis.
    private static func clipped(_ text: String, to limit: Int) -> String {
        guard text.utf16.count > limit else { return text }
        var out = ""
        var units = 0
        for character in text {
            let size = String(character).utf16.count
            if units + size > limit - 1 { break }
            out.append(character)
            units += size
        }
        return out + "…"
    }

    /// The model's identifier ("iPhone16,1"): what tells two iPhones apart,
    /// where `UIDevice.model` only says "iPhone".
    private static var machine: String {
        var system = utsname()
        uname(&system)
        let name = withUnsafeBytes(of: &system.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return name.isEmpty ? UIDevice.current.model : name
    }
}

/// Report a bug: the kind of problem, what went wrong in the person's words and,
/// if they want an answer, how to reach them. Sent only when they tap Send.
struct BugReportView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    @State private var kind: BugReport.Kind = .bug
    @State private var message = ""
    @State private var contact = ""
    @State private var includeLog = true
    @State private var sending = false
    @State private var notice: String?
    @State private var sent = false

    private var canSend: Bool {
        !sending && message.trimmingCharacters(in: .whitespacesAndNewlines).count >= BugReport.minLength
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Type", selection: $kind) {
                        ForEach(BugReport.Kind.allCases) { Text($0.title).tag($0) }
                    }
                }

                Section {
                    ZStack(alignment: .topLeading) {
                        if message.isEmpty {
                            Text("What happened?")
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $message)
                            .frame(minHeight: 160)
                            .scrollContentBackground(.hidden)
                            .onChange(of: message) { _, value in
                                if value.count > 8000 { message = String(value.prefix(8000)) }
                            }
                    }
                } footer: {
                    Text("Tell me what went wrong: what you did, what you expected, and what happened instead.")
                }

                Section {
                    TextField("E-mail or Discord, if you want an answer", text: $contact)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: contact) { _, value in
                            if value.count > BugReport.maxContact { contact = String(value.prefix(BugReport.maxContact)) }
                        }
                } header: {
                    Text("Contact (optional)")
                }

                Section {
                    Toggle("Include the technical log", isOn: $includeLog)
                } footer: {
                    Text("Your message, the type you chose, the contact you give if any, your iPhone's model, its iOS version and Kaona's version are sent to the developer, with the last lines of the technical log if you leave it on. Nothing is sent until you tap Send.")
                }
            }
            .disabled(sending)
            .environment(\.locale, locale)
            .navigationTitle("Report a bug")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                        .disabled(sending)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { send() } label: {
                        if sending { Text("Sending…") } else { Text("Send").bold() }
                    }
                    .disabled(!canSend)
                }
            }
            .alert(notice ?? "", isPresented: Binding(get: { notice != nil },
                                                      set: { if !$0 { notice = nil } })) {
                Button("OK") {
                    notice = nil
                    if sent { dismiss() }
                }
            }
        }
        // A report on its way finishes before the sheet can be swiped away.
        .interactiveDismissDisabled(sending)
    }

    private func send() {
        sending = true
        Task { @MainActor in
            let outcome = await BugReport.send(kind: kind, message: message, contact: contact,
                                               includeLog: includeLog)
            sending = false
            switch outcome {
            case .sent:
                sent = true
                notice = String(localized: "Thank you - your report was sent.")
            case .tooSoon:
                notice = String(localized: "Please wait a minute before sending another report.")
            case .tooShort:
                notice = String(localized: "Say a little more about what went wrong.")
            case .failed:
                notice = String(localized: "The report could not be sent. Check the connection and try again.")
            }
        }
    }
}
