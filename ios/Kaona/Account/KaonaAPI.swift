import Foundation
import Security
import zlib

/// The Kaona ID server: the account shared by the Kaona apps.
///
/// Nothing here is called unless a person has chosen to sign in. The camera,
/// the editor and the looks never need it; an account only brings what was
/// imported or set on one phone to another, or back after a reinstall.
enum KaonaAPI {
    static let base = "https://kaona-api.lucasmoreau.fr"

    struct Failure: LocalizedError {
        /// 0 when the server was not reached at all.
        let status: Int
        var errorDescription: String? {
            switch status {
            case 0: return String(localized: "Kaona ID cannot be reached. Check the connection and try again.")
            case 401: return String(localized: "This session has ended. Sign in again.")
            case 429: return String(localized: "Too many attempts. Try again in a few minutes.")
            default: return String(localized: "Kaona ID answered with an error (\(status)). Try again later.")
            }
        }
    }

    /// One call, answered in JSON. `path` is already percent-encoded.
    @discardableResult
    static func call(_ method: String, _ path: String, token: String? = nil,
                     body: [String: Any]? = nil) async throws -> Any {
        guard let url = URL(string: base + path) else { throw Failure(status: 0) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw Failure(status: 0)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failure(status: status) }
        return (try? JSONSerialization.jsonObject(with: data)) ?? [String: Any]()
    }

    /// A name as one segment of a path: everything but letters and digits escaped.
    static func segment(_ name: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        return name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
    }

    // MARK: - The session, in the keychain

    /// The session token is the one secret of the account on this phone. In the
    /// keychain rather than in the preferences: it is not in a backup anyone can
    /// read, and it stays on this device.
    enum Session {
        private static let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.lucasmoreau.kaona.account",
            kSecAttrAccount as String: "session",
        ]

        static var token: String? {
            var read = query
            read[kSecReturnData as String] = true
            read[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            guard SecItemCopyMatching(read as CFDictionary, &item) == errSecSuccess,
                  let data = item as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }

        /// The keychain outlives the app: without this, a session left there by
        /// an install that was deleted would sign the next install in without a
        /// word, and deleting the app would not sign it out (audit of 2 December
        /// 2026, P2-4). So the first launch of an install forgets it.
        ///
        /// Must run before anything reads `token`, and before the log is opened.
        /// The mark is outside the "kaona." keys on purpose: "Reset all settings"
        /// clears those, and the account's sync carries them to other phones -
        /// either would make a later launch look like a new install. An update
        /// from a build without the mark is not one either: it has already
        /// written its log in Documents, and run the settings migration.
        /// Returns whether a session was forgotten, for the log.
        @discardableResult
        static func forgetIfNewInstall() -> Bool {
            let defaults = UserDefaults.standard
            let mark = "com.lucasmoreau.kaona.installed"
            guard !defaults.bool(forKey: mark) else { return false }
            defaults.set(true, forKey: mark)
            let ranBefore = FileManager.default.fileExists(atPath: Diagnostics.url.path)
                || defaults.object(forKey: "kaona.settingsMigrated") != nil
            guard !ranBefore, token != nil else { return false }
            store(nil)
            return true
        }

        static func store(_ token: String?) {
            SecItemDelete(query as CFDictionary)
            guard let token, let data = token.data(using: .utf8) else { return }
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = SecItemAdd(add as CFDictionary, nil)
            if status != errSecSuccess { Diagnostics.log("account: the session could not be kept (\(status))") }
        }
    }

    // MARK: - gzip, for LUTs

    /// A LUT is a megabyte of text and packs to a third of it. Foundation
    /// deflates but does not write the gzip wrapper, so it is written here:
    /// ten bytes before, the checksum and the length after.
    static func gzip(_ data: Data) -> Data? {
        guard let deflated = try? (data as NSData).compressed(using: .zlib) as Data else { return nil }
        var out = Data([0x1f, 0x8b, 0x08, 0, 0, 0, 0, 0, 0, 0x03])
        out.append(deflated)
        let checksum = data.withUnsafeBytes { raw -> UInt32 in
            UInt32(crc32(0, raw.bindMemory(to: Bytef.self).baseAddress, uInt(raw.count)))
        }
        var tail = [UInt32(checksum).littleEndian, UInt32(truncatingIfNeeded: data.count).littleEndian]
        out.append(Data(bytes: &tail, count: 8))
        return out
    }

    /// The other way, for a file packed by this app or by the Android one.
    static func gunzip(_ data: Data) -> Data? {
        guard data.count > 18, data[data.startIndex] == 0x1f, data[data.startIndex + 1] == 0x8b else { return nil }
        let bytes = [UInt8](data)
        let flags = bytes[3]
        var start = 10
        if flags & 0x04 != 0 {              // extra field
            guard bytes.count > start + 2 else { return nil }
            start += 2 + Int(bytes[start]) + Int(bytes[start + 1]) << 8
        }
        for flag in [UInt8(0x08), 0x10] where flags & flag != 0 {   // name, comment
            while start < bytes.count, bytes[start] != 0 { start += 1 }
            start += 1
        }
        if flags & 0x02 != 0 { start += 2 }  // header checksum
        guard start < bytes.count - 8 else { return nil }
        let deflated = Data(bytes[start..<(bytes.count - 8)])
        return try? (deflated as NSData).decompressed(using: .zlib) as Data
    }
}
