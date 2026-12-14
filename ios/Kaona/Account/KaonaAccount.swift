import Foundation
import SwiftUI

/// The Kaona ID this phone is signed in with, if any.
///
/// Signing in is by a six-digit code sent by e-mail, as in the other Kaona
/// apps: there is no password to keep. What is kept is the session, in the
/// keychain, and the address it belongs to, to show it.
@MainActor
final class KaonaAccount: ObservableObject {
    static let shared = KaonaAccount()

    struct User: Equatable {
        let email: String?
        let handle: String
    }

    @Published private(set) var user: User?
    /// What the last synchronisation did, or why it did not happen.
    @Published private(set) var syncNote: String?
    @Published private(set) var lastSync: Date?
    @Published private(set) var isSyncing = false

    private enum Key {
        static let email = "kaona.account.email"
        static let handle = "kaona.account.handle"
        static let lastSync = "kaona.account.lastSync"
    }

    var isSignedIn: Bool { user != nil }

    private init() {
        let defaults = UserDefaults.standard
        // The keychain outlives the app, but a session left by a deleted
        // install is forgotten at launch (KaonaAPI.Session.forgetIfNewInstall).
        // One found here without a name beside it - after "Reset all
        // settings" - is asked for one below.
        if KaonaAPI.Session.token != nil {
            user = User(email: defaults.string(forKey: Key.email),
                        handle: defaults.string(forKey: Key.handle) ?? "")
        }
        if let stamp = defaults.object(forKey: Key.lastSync) as? Double {
            lastSync = Date(timeIntervalSince1970: stamp)
        }
    }

    private var observers: [NSObjectProtocol] = []
    private var lastAutomaticSync = Date.distantPast

    /// Called once at launch. With no session there is nothing to do, and
    /// nothing is asked of the network.
    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        // Coming back to the app: what changed elsewhere, at most every ten minutes.
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                            object: nil, queue: .main) { _ in
            Task { @MainActor in
                let account = KaonaAccount.shared
                guard account.isSignedIn,
                      Date().timeIntervalSince(account.lastAutomaticSync) > 600 else { return }
                account.lastAutomaticSync = Date()
                await account.refresh()
                account.sync()
            }
        })
        // Leaving it: what changed here, while iOS still lets the app finish.
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification,
                                            object: nil, queue: .main) { _ in
            Task { @MainActor in
                let account = KaonaAccount.shared
                guard account.isSignedIn, !account.isSyncing else { return }
                var background = UIBackgroundTaskIdentifier.invalid
                background = UIApplication.shared.beginBackgroundTask {
                    UIApplication.shared.endBackgroundTask(background)
                }
                account.sync()
                Task { @MainActor in
                    while KaonaAccount.shared.isSyncing { try? await Task.sleep(for: .milliseconds(300)) }
                    UIApplication.shared.endBackgroundTask(background)
                }
            }
        })
    }

    // MARK: - Signing in and out

    /// Asks for a code to be sent to this address.
    func requestCode(email: String) async throws {
        // Said to be Kaona Lens, in its language: the mail then carries a link
        // that opens this app, beside the code.
        // A secret only this app knows, sent with the request and needed with
        // the mail's link: an app that catches the link - any app can declare
        // kaonalens:// - cannot sign in with it.
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw KaonaAPI.Failure(status: 0)
        }
        let nonce = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        try await KaonaAPI.call("POST", "/v1/auth/magic-link",
                                body: ["email": email, "app": "lens", "lang": AppLanguage.current.code,
                                       "nonce": nonce])
        // What a sign-in link must match to be taken: this request, from this phone.
        UserDefaults.standard.set(email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                                  forKey: Pending.email)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Pending.at)
        UserDefaults.standard.set(nonce, forKey: Pending.nonce)
    }

    private enum Pending {
        static let email = "kaona.account.pendingEmail"
        static let at = "kaona.account.pendingAt"
        static let nonce = "kaona.account.pendingNonce"
        /// A little more than the code lives on the server, fifteen minutes.
        static let lifetime: TimeInterval = 20 * 60
    }

    /// The address a code was asked for on this phone, if that was recent
    /// enough for its link to still be good.
    private var pendingEmail: String? {
        let defaults = UserDefaults.standard
        guard Date().timeIntervalSince1970 - defaults.double(forKey: Pending.at) <= Pending.lifetime,
              let email = defaults.string(forKey: Pending.email), !email.isEmpty else { return nil }
        return email
    }

    private func clearPending() {
        UserDefaults.standard.removeObject(forKey: Pending.email)
        UserDefaults.standard.removeObject(forKey: Pending.at)
        UserDefaults.standard.removeObject(forKey: Pending.nonce)
    }

    /// The link of the sign-in mail, touched on this phone: the session opens
    /// without the code being typed. Says how it went, wherever the app is.
    func signIn(link: URL) async {
        guard link.scheme?.lowercased() == "kaonalens", link.host?.lowercased() == "login",
              let token = URLComponents(url: link, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "token" })?.value, !token.isEmpty
        else { return }
        // Any web page can hand the phone a link of this kind, with a token for
        // an account of its choosing: one is taken only while this phone is
        // waiting for it, and never over an account already signed in.
        if isSignedIn {
            Diagnostics.log("account: a sign-in link arrived while signed in, ignored")
            notice(String(localized: "Already signed in to Kaona ID. Sign out first to use another account."))
            return
        }
        guard let expected = pendingEmail else {
            Diagnostics.log("account: a sign-in link arrived that was not asked for, ignored")
            notice(String(localized: "This sign-in link was not asked for on this iPhone. Ask for a code in Settings › Kaona ID."))
            return
        }
        let message: String
        do {
            let answer = try await KaonaAPI.call("POST", "/v1/auth/magic-link/verify",
                                                 body: ["token": token,
                                                        "nonce": UserDefaults.standard.string(forKey: Pending.nonce) ?? "",
                                                        "device": "Kaona Lens · \(UIDevice.current.name)"])
            guard let fields = answer as? [String: Any], let session = fields["token"] as? String else {
                throw KaonaAPI.Failure(status: 0)
            }
            let email = ((fields["user"] as? [String: Any])?["email"] as? String)?.lowercased()
            guard email == expected else {
                // A link for another address than the one asked for: the session it opened is closed at once.
                _ = try? await KaonaAPI.call("POST", "/v1/auth/logout", token: session)
                Diagnostics.log("account: a sign-in link for another address, refused")
                notice(String(localized: "This sign-in link is for another address than the one you entered. Nothing was changed."))
                return
            }
            clearPending()
            // A session just opened, perhaps on another account than the last one:
            // what this phone remembered of an account is not carried into it.
            AccountSync.forget()
            KaonaAPI.Session.store(session)
            adopt(fields["user"] as? [String: Any])
            Diagnostics.log("account: signed in by the link")
            sync()
            message = String(localized: "Signed in as \(user?.email ?? user?.handle ?? "Kaona ID")")
        } catch let failure as KaonaAPI.Failure where failure.status == 400 {
            message = String(localized: "This sign-in link has expired or was already used. Ask for a new code.")
        } catch {
            message = error.localizedDescription
        }
        notice(message)
    }

    private func notice(_ message: String) {
        NotificationCenter.default.post(name: .kaonaAccountNotice, object: nil, userInfo: ["message": message])
    }

    /// Opens the session with the code from the e-mail.
    func signIn(email: String, code: String) async throws {
        let device = UIDevice.current.name
        let answer = try await KaonaAPI.call("POST", "/v1/auth/magic-link/verify",
                                             body: ["email": email, "code": code,
                                                    "device": "Kaona Lens · \(device)"])
        guard let fields = answer as? [String: Any], let token = fields["token"] as? String else {
            throw KaonaAPI.Failure(status: 0)
        }
        // A session just opened, perhaps on another account than the last one:
        // what this phone remembered of an account is not carried into it.
        AccountSync.forget()
        KaonaAPI.Session.store(token)
        clearPending()
        adopt(fields["user"] as? [String: Any])
        Diagnostics.log("account: signed in")
        sync()
    }

    /// Checks the session is still good, and learns the address after a reinstall.
    func refresh() async {
        guard let token = KaonaAPI.Session.token else { return }
        do {
            let answer = try await KaonaAPI.call("GET", "/v1/auth/me", token: token)
            adopt((answer as? [String: Any])?["user"] as? [String: Any])
        } catch let failure as KaonaAPI.Failure where failure.status == 401 {
            forget()
            Diagnostics.log("account: the session had ended")
        } catch {
            // Not reached: nothing is concluded from that.
        }
    }

    func signOut() async {
        if let token = KaonaAPI.Session.token {
            _ = try? await KaonaAPI.call("POST", "/v1/auth/logout", token: token)
        }
        forget()
        Diagnostics.log("account: signed out")
    }

    /// Deletes the account and everything kept with it on the server. What is
    /// on this phone - photographs, looks, recipes - stays.
    func deleteAccount() async throws {
        guard let token = KaonaAPI.Session.token else { return }
        try await KaonaAPI.call("DELETE", "/v1/me", token: token)
        forget()
        Diagnostics.log("account: deleted")
    }

    private func adopt(_ fields: [String: Any]?) {
        let email = fields?["email"] as? String
        let handle = fields?["handle"] as? String ?? ""
        let defaults = UserDefaults.standard
        defaults.set(email, forKey: Key.email)
        defaults.set(handle, forKey: Key.handle)
        user = User(email: email, handle: handle)
    }

    private func forget() {
        KaonaAPI.Session.store(nil)
        let defaults = UserDefaults.standard
        for key in [Key.email, Key.handle, Key.lastSync] { defaults.removeObject(forKey: key) }
        AccountSync.forget()
        user = nil
        lastSync = nil
        syncNote = nil
    }

    // MARK: - Another Kaona app, signed in from this one

    /// What a pairing code belongs to, with what the server knows of it.
    func lookUp(pairingCode code: String) async throws -> PairingInfo {
        guard let token = KaonaAPI.Session.token else { throw KaonaAPI.Failure(status: 401) }
        let answer = try await KaonaAPI.call("POST", "/v1/auth/device-code/lookup", token: token,
                                             body: ["code": code])
        return PairingInfo(answer as? [String: Any] ?? [:])
    }

    /// Signs that device in to this account.
    func approve(pairingCode code: String) async throws {
        guard let token = KaonaAPI.Session.token else { throw KaonaAPI.Failure(status: 401) }
        try await KaonaAPI.call("POST", "/v1/auth/device-code/approve", token: token, body: ["code": code])
        Diagnostics.log("account: another device signed in from here")
    }

    // MARK: - The devices this account is open on

    // kaona-api GET/DELETE /v1/me/sessions: to see them, and to sign out one
    // approved by mistake. Never a token, only each session's id, its device's
    // name and its dates.

    func sessions() async throws -> [DeviceSession] {
        try await authorized { token in
            let answer = try await KaonaAPI.call("GET", "/v1/me/sessions", token: token)
            let list = (answer as? [String: Any])?["sessions"] as? [[String: Any]] ?? []
            return list.compactMap { DeviceSession($0) }
        }
    }

    /// Signs out one session of the account, on whatever device it is.
    func signOut(session id: String) async throws {
        guard DeviceSession.isID(id) else { throw KaonaAPI.Failure(status: 400) }
        try await authorized { token in
            _ = try await KaonaAPI.call("DELETE", "/v1/me/sessions/" + id, token: token)
        }
        Diagnostics.log("account: a device was signed out from here")
    }

    /// Signs out every session but this iPhone's. Returns how many were.
    func signOutOtherSessions() async throws -> Int {
        let revoked = try await authorized { token -> Int in
            let answer = try await KaonaAPI.call("DELETE", "/v1/me/sessions", token: token)
            return ((answer as? [String: Any])?["revoked"] as? NSNumber)?.intValue ?? 0
        }
        Diagnostics.log("account: \(revoked) other devices signed out from here")
        return revoked
    }

    /// A call with the session; a 401 means it has ended here too, and the
    /// account is forgotten.
    private func authorized<T>(_ work: (String) async throws -> T) async throws -> T {
        guard let token = KaonaAPI.Session.token else { throw KaonaAPI.Failure(status: 401) }
        do {
            return try await work(token)
        } catch let failure as KaonaAPI.Failure where failure.status == 401 {
            forget()
            throw failure
        }
    }

    /// The code inside a Kaona pairing QR code (`KAONA-PAIR:ABCD-EFGH`), or nil.
    nonisolated static func pairingCode(in text: String) -> String? {
        let prefix = "KAONA-PAIR:"
        guard text.uppercased().hasPrefix(prefix) else { return nil }
        let code = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return code.isEmpty || code.count > 20 ? nil : code
    }

    // MARK: - Synchronising

    /// Brings this phone and the account level, in the background. Asking twice
    /// while one is running does nothing.
    func sync() {
        guard isSignedIn, !isSyncing, let token = KaonaAPI.Session.token else { return }
        isSyncing = true
        Task.detached(priority: .utility) {
            let outcome = await AccountSync.run(token: token)
            await MainActor.run {
                let account = KaonaAccount.shared
                account.isSyncing = false
                switch outcome {
                case let .done(summary):
                    account.lastSync = Date()
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Key.lastSync)
                    account.syncNote = summary
                case .signedOut:
                    account.forget()
                case let .failed(message):
                    account.syncNote = message
                }
            }
        }
    }
}

/// What a pairing code belongs to, as kaona-api tells it
/// (POST /v1/auth/device-code/lookup). `device` is the name the other device
/// gave itself - its own words, never proof. What the server adds of its own:
/// when the code was asked for, and whether it was asked from another network
/// than this iPhone's.
struct PairingInfo: Equatable {
    let device: String
    /// When the code was asked for, by the server's clock; nil when it does not say.
    let requestedAt: Date?
    /// When the code expires, likewise.
    let expiresAt: Date?
    /// True only when the server answered `sameNetwork: false`. It never
    /// answers true (two people behind one relay share an address), so
    /// anything else - null, missing - says nothing, and is never shown as
    /// reassuring.
    let otherNetwork: Bool

    init(device: String, requestedAt: Date?, expiresAt: Date?, otherNetwork: Bool) {
        self.device = device
        self.requestedAt = requestedAt
        self.expiresAt = expiresAt
        self.otherNetwork = otherNetwork
    }

    init(_ fields: [String: Any]) {
        func date(_ key: String) -> Date? {
            guard let number = fields[key] as? NSNumber, !PairingInfo.isBoolean(number),
                  number.doubleValue > 0 else { return nil }
            return Date(timeIntervalSince1970: number.doubleValue / 1000)
        }
        device = fields["device"] as? String ?? ""
        requestedAt = date("requestedAt")
        expiresAt = date("expiresAt")
        // Only a JSON false counts - not a 0, not a null, not a missing field.
        if let number = fields["sameNetwork"] as? NSNumber, PairingInfo.isBoolean(number) {
            otherNetwork = !number.boolValue
        } else {
            otherNetwork = false
        }
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    /// How long a pairing code lives on the server, when it does not say.
    private static let lifetime: TimeInterval = 5 * 60

    /// Whole minutes since the code was asked for; nil when the server did not
    /// say, or when this iPhone's clock is too far from the server's for the
    /// figure to mean anything (older than the code can live).
    func ageMinutes(now: Date = Date()) -> Int? {
        guard let requestedAt else { return nil }
        let age = max(0, now.timeIntervalSince(requestedAt))
        let lifetime = expiresAt.map { $0.timeIntervalSince(requestedAt) }.flatMap { $0 > 0 ? $0 : nil }
            ?? Self.lifetime
        guard age <= lifetime + 60 else { return nil }
        return Int(age / 60)
    }
}

/// One open session of the account, as GET /v1/me/sessions lists it.
struct DeviceSession: Identifiable, Equatable {
    let id: String
    /// The device's name, already cleaned for display (`deviceLabel`).
    let device: String
    let lastSeen: Date?
    let current: Bool

    init(id: String, device: String, lastSeen: Date?, current: Bool) {
        self.id = id
        self.device = device
        self.lastSeen = lastSeen
        self.current = current
    }

    init?(_ fields: [String: Any]) {
        guard let id = fields["id"] as? String, DeviceSession.isID(id) else { return nil }
        self.id = id
        device = DeviceSession.deviceLabel(fields["device"] as? String ?? "")
        lastSeen = ((fields["lastSeenAt"] as? NSNumber)?.doubleValue).flatMap {
            $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil
        }
        current = fields["current"] as? Bool ?? false
    }

    /// The server's session ids; anything else is never put in a path.
    static func isID(_ id: String) -> Bool {
        id.range(of: "^s_[A-Za-z0-9_-]{1,40}$", options: .regularExpression) != nil
    }

    /// A device's name as another device chose it: control, invisible and
    /// direction characters out - a name must not pass for another - and 60
    /// characters at most.
    static func deviceLabel(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator:
                scalars.append(" ")
            default:
                scalars.append(scalar)
            }
        }
        let clean = String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return clean.count > 60 ? String(clean.prefix(59)) + "…" : clean
    }
}
