import Foundation

/// Brings this phone and its Kaona ID level: the camera's settings, the
/// recipes, and - with Pro - the looks that were imported or made here.
///
/// Only what is light. Never a photograph, never anything the camera took: the
/// account is for finding one's setup again on a phone reinstalled or on a
/// second one, not for keeping pictures somewhere else.
///
/// The newest change wins, thing by thing. For that each side needs to know
/// when a thing last changed; this phone remembers, for every look, the time
/// the account has for it and what its file looked like then, so a file that
/// has changed since is known to be newer, and one that is gone is known to
/// have been deleted here rather than never received.
enum AccountSync {
    enum Outcome {
        case done(String)
        case signedOut
        case failed(String)
    }

    private enum Key {
        static let camera = "kaona.sync.camera"
        static let cameraAt = "kaona.sync.cameraAt"
        static let recipes = "kaona.sync.recipes"
        static let recipesAt = "kaona.sync.recipesAt"
        static let looks = "kaona.sync.looks"
    }

    /// What this phone remembers of the account, dropped on signing out: the
    /// next account starts from nothing rather than from the last one's times.
    static func forget() {
        let defaults = UserDefaults.standard
        for key in [Key.camera, Key.cameraAt, Key.recipes, Key.recipesAt, Key.looks] {
            defaults.removeObject(forKey: key)
        }
        FramePresets.forget()
    }

    static func run(token: String) async -> Outcome {
        do {
            var changed: [String: Bool] = [:]
            let settings = try await syncSettings(token: token)
            changed["camera"] = settings.cameraPulled
            changed["recipes"] = settings.recipesPulled
            var sent = settings.sent, received = settings.received
            // The looks are Pro's, as importing them is.
            if ProAccess.isUnlocked {
                // Kaona Frame's Lightroom presets first, so they go to the account with the others.
                let fromFrame = FramePresets.importLooks(settings.frame)
                let looks = try await syncLooks(token: token)
                sent += looks.sent
                received += looks.received + looks.removed + fromFrame
                changed["looks"] = looks.received + looks.removed + fromFrame > 0
            }
            Diagnostics.log("sync: sent \(sent), received \(received)")
            if changed.values.contains(true) {
                await MainActor.run {
                    NotificationCenter.default.post(name: .kaonaAccountSynced, object: nil, userInfo: changed)
                }
            }
            return .done(sent + received == 0 ? String(localized: "Everything is up to date.")
                                             : String(localized: "Sent \(sent), received \(received)."))
        } catch let failure as KaonaAPI.Failure where failure.status == 401 {
            return .signedOut
        } catch {
            Diagnostics.log("sync: failed - \(error.localizedDescription)")
            return .failed(error.localizedDescription)
        }
    }

    private static var nowMs: Double { (Date().timeIntervalSince1970 * 1000).rounded() }

    // MARK: - Settings and recipes

    /// The settings that describe a photographer's setup. Not the ones of the
    /// moment (exposure compensation, timer, night, long exposure), and
    /// nothing of the store, the account or this very bookkeeping.
    private static func cameraSnapshot() -> [String: Any] {
        let excludedPrefixes = ["kaona.store.", "kaona.sync.", "kaona.account.", "kaona.packs."]  // kaona.account.* holds the pending secret
        let excluded: Set<String> = ["kaona.exposureBias", "kaona.timer", "kaona.night", "kaona.longExposure"]
        var out: [String: Any] = [:]
        for (key, value) in UserDefaults.standard.dictionaryRepresentation() where key.hasPrefix("kaona.") {
            if excluded.contains(key) || excludedPrefixes.contains(where: { key.hasPrefix($0) }) { continue }
            if value is String || value is NSNumber { out[key] = value }
        }
        return out
    }

    private static func isCameraKey(_ key: String) -> Bool {
        guard key.hasPrefix("kaona."), key.count <= 80 else { return false }
        return !["kaona.store.", "kaona.sync.", "kaona.account.", "kaona.packs."].contains(where: { key.hasPrefix($0) })
    }

    private static func text(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func recipesObject(_ recipes: [Recipe]) -> [Any] {
        // Without the adaptive base: that belongs to one photograph.
        let plain = recipes.map { recipe -> Recipe in var copy = recipe; copy.adaptive = nil; return copy }
        guard let data = try? JSONEncoder().encode(plain),
              let object = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        return object
    }

    private static func recipes(from object: Any?) -> [Recipe]? {
        guard let object, JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode([Recipe].self, from: data)
    }

    private struct SettingsResult {
        var sent = 0, received = 0
        var cameraPulled = false, recipesPulled = false
        /// Kaona Frame's presets, as the account has them.
        var frame: [FramePresets.Preset] = []
    }

    private static func syncSettings(token: String) async throws -> SettingsResult {
        let defaults = UserDefaults.standard
        var result = SettingsResult()
        let answer = try await KaonaAPI.call("GET", "/v1/me/settings", token: token)
        let values = (answer as? [String: Any])?["values"] as? [String: Any] ?? [:]
        func remote(_ key: String) -> (value: Any, at: Double)? {
            guard let entry = values[key] as? [String: Any], let value = entry["v"],
                  let at = (entry["at"] as? NSNumber)?.doubleValue else { return nil }
            return (value, at)
        }
        var push: [String: Any] = [:]

        // The camera's settings.
        let camera = cameraSnapshot()
        let cameraText = text(camera)
        let cameraSeen = defaults.string(forKey: Key.camera)
        let cameraAt = defaults.double(forKey: Key.cameraAt)
        let cameraRemote = remote("lens:camera")
        func adoptCamera(_ incoming: (value: Any, at: Double)) {
            guard let fields = incoming.value as? [String: Any] else { return }
            for (key, value) in fields where isCameraKey(key) && (value is String || value is NSNumber) {
                defaults.set(value, forKey: key)
            }
            defaults.set(text(cameraSnapshot()), forKey: Key.camera)
            defaults.set(incoming.at, forKey: Key.cameraAt)
            result.cameraPulled = true
            result.received += 1
        }
        if cameraSeen == nil, let cameraRemote {
            // The first time on this phone: what the account has is the setup to find again.
            adoptCamera(cameraRemote)
        } else if cameraSeen == nil || cameraText != cameraSeen {
            let at = nowMs
            push["lens:camera"] = ["v": camera, "at": at]
            defaults.set(cameraText, forKey: Key.camera)
            defaults.set(at, forKey: Key.cameraAt)
        } else if let cameraRemote, cameraRemote.at > cameraAt {
            adoptCamera(cameraRemote)
        }

        // The recipes, as one list.
        let local = RecipeStore.load()
        let localObject = recipesObject(local)
        let recipesText = text(localObject)
        let recipesSeen = defaults.string(forKey: Key.recipes)
        let recipesAt = defaults.double(forKey: Key.recipesAt)
        let recipesRemote = remote("lens:recipes")
        func keep(_ list: [Recipe], at: Double) {
            RecipeStore.save(list)
            defaults.set(text(recipesObject(list)), forKey: Key.recipes)
            defaults.set(at, forKey: Key.recipesAt)
            result.recipesPulled = true
            result.received += 1
        }
        func send(_ object: [Any], _ asText: String) {
            // The account takes sixteen kilobytes a setting: a list longer than
            // that stays on the phone rather than being cut.
            guard asText.utf8.count < 15000 else {
                Diagnostics.log("sync: too many recipes for the account (\(asText.utf8.count) bytes), kept here only")
                return
            }
            let at = nowMs
            push["lens:recipes"] = ["v": object, "at": at]
            defaults.set(asText, forKey: Key.recipes)
            defaults.set(at, forKey: Key.recipesAt)
        }
        if recipesSeen == nil, let recipesRemote, let theirs = recipes(from: recipesRemote.value) {
            // The first time on this phone: both lists, the account's version of a name winning.
            let names = Set(theirs.map(\.name))
            let extra = local.filter { !names.contains($0.name) }
            keep(theirs + extra, at: recipesRemote.at)
            if !extra.isEmpty {
                let merged = recipesObject(theirs + extra)
                send(merged, text(merged))
            }
        } else if recipesSeen == nil || recipesText != recipesSeen {
            if !(recipesSeen == nil && local.isEmpty) { send(localObject, recipesText) }
        } else if let recipesRemote, recipesRemote.at > recipesAt, let theirs = recipes(from: recipesRemote.value) {
            keep(theirs, at: recipesRemote.at)
        }

        // Kaona Frame's presets, as recipes: added to the list as it now is,
        // which then goes to the account as any change to it does.
        result.frame = await FramePresets.fetch(token: token, settings: values)
        var withFrame = RecipeStore.load()
        let fromFrame = FramePresets.mergeRecipes(result.frame, into: &withFrame) {
            text(recipesObject($0)).utf8.count < 15000
        }
        if fromFrame > 0 {
            RecipeStore.save(withFrame)
            let merged = recipesObject(withFrame)
            send(merged, text(merged))
            result.recipesPulled = true
            result.received += fromFrame
        }

        if !push.isEmpty {
            try await KaonaAPI.call("PUT", "/v1/me/settings", token: token, body: ["values": push])
            result.sent += push.count
        }
        return result
    }

    // MARK: - Looks

    private struct LooksResult {
        var sent = 0, received = 0, removed = 0
    }

    private struct LocalLook {
        let cube: URL
        let xmp: URL?
        /// When the file that defines the look last changed, in milliseconds.
        let modified: Double
    }

    private static func localLooks() -> [String: LocalLook] {
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(at: LookCatalog.importedDirectory,
                                                      includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var out: [String: LocalLook] = [:]
        for cube in files where cube.pathExtension.lowercased() == "cube" {
            let name = cube.deletingPathExtension().lastPathComponent
            let xmp = cube.deletingPathExtension().appendingPathExtension("xmp")
            let preset = manager.fileExists(atPath: xmp.path) ? xmp : nil
            let date = (try? (preset ?? cube).resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? Date()
            out[name] = LocalLook(cube: cube, xmp: preset, modified: (date.timeIntervalSince1970 * 1000).rounded())
        }
        return out
    }

    private static func syncLooks(token: String) async throws -> LooksResult {
        let defaults = UserDefaults.standard
        var result = LooksResult()
        var manifest = defaults.dictionary(forKey: Key.looks) as? [String: [String: Double]] ?? [:]
        defer { defaults.set(manifest, forKey: Key.looks) }

        let answer: Any
        do {
            answer = try await KaonaAPI.call("GET", "/v1/me/lens/looks", token: token)
        } catch let failure as KaonaAPI.Failure where failure.status == 404 {
            // A server that does not keep looks yet: nothing is sent, nothing is lost.
            Diagnostics.log("sync: this server does not keep looks yet")
            return result
        }
        var remote: [String: (at: Double, deleted: Bool)] = [:]
        for entry in answer as? [[String: Any]] ?? [] {
            guard let name = entry["name"] as? String,
                  let at = (entry["updatedAt"] as? NSNumber)?.doubleValue else { continue }
            // A name that would lead out of the looks' folder: never written, deleted or sent back.
            guard LookCatalog.isSafeName(name) else {
                Diagnostics.log("sync: a look whose name is not a file's, ignored")
                continue
            }
            remote[name] = (at, entry["deleted"] as? Bool ?? false)
        }
        var local = localLooks()

        func upload(_ name: String, _ look: LocalLook, at: Double) async throws {
            var body: [String: Any] = ["updatedAt": at]
            if let xmp = look.xmp, let preset = try? String(contentsOf: xmp, encoding: .utf8) {
                body["kind"] = "xmp"
                body["body"] = preset
            } else if let data = try? Data(contentsOf: look.cube), let packed = KaonaAPI.gzip(data) {
                body["kind"] = "cube"
                body["encoding"] = "gzip-base64"
                body["body"] = packed.base64EncodedString()
            } else {
                return
            }
            do {
                try await KaonaAPI.call("PUT", "/v1/me/lens/looks/" + KaonaAPI.segment(name), token: token, body: body)
                manifest[name] = ["at": at, "mtime": look.modified]
                result.sent += 1
            } catch let failure as KaonaAPI.Failure where [400, 409, 413].contains(failure.status) {
                // Refused - newer elsewhere, or too heavy for the account: this
                // one look is left as it is, and the others go on.
                Diagnostics.log("sync: \(name) not sent (\(failure.status))")
            }
        }

        func download(_ name: String, at: Double) async throws {
            // Checked before anything is written, the temporary file included.
            guard LookCatalog.isSafeName(name) else { return }
            let answer = try await KaonaAPI.call("GET", "/v1/me/lens/looks/" + KaonaAPI.segment(name), token: token)
            guard let fields = answer as? [String: Any], let kind = fields["kind"] as? String,
                  let body = fields["body"] as? String else { return }
            let manager = FileManager.default
            do {
                if kind == "xmp" {
                    // Through the same door as a preset picked in Files: calibrated,
                    // and its cube baked here by this phone's converter.
                    let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
                    defer { try? manager.removeItem(at: folder) }
                    let file = folder.appendingPathComponent(name).appendingPathExtension("xmp")
                    try body.write(to: file, atomically: true, encoding: .utf8)
                    _ = try LookCatalog.importPreset(from: file)
                } else {
                    var text = body
                    if fields["encoding"] as? String == "gzip-base64" {
                        guard let packed = Data(base64Encoded: body), let plain = KaonaAPI.gunzip(packed),
                              let unpacked = String(data: plain, encoding: .utf8) else {
                            Diagnostics.log("sync: \(name) could not be unpacked")
                            return
                        }
                        text = unpacked
                    }
                    _ = try CubeLUT(text: text, fallbackTitle: name)
                    try manager.createDirectory(at: LookCatalog.importedDirectory, withIntermediateDirectories: true)
                    let cube = try LookCatalog.importedFile(name, extension: "cube")
                    try text.write(to: cube, atomically: true, encoding: .utf8)
                    try? manager.removeItem(at: cube.deletingPathExtension().appendingPathExtension("xmp"))
                }
            } catch {
                Diagnostics.log("sync: \(name) not kept - \(error.localizedDescription)")
                return
            }
            if let fresh = localLooks()[name] {
                manifest[name] = ["at": at, "mtime": fresh.modified]
                local[name] = fresh
                result.received += 1
            }
        }

        for name in Set(local.keys).union(remote.keys).union(manifest.keys).filter(LookCatalog.isSafeName).sorted() {
            let here = local[name]
            let known = manifest[name]
            let there = remote[name]
            if let here {
                // Unchanged since the account last had it: the account's time for it. Otherwise its own.
                let unchanged = known.map { abs(($0["mtime"] ?? 0) - here.modified) < 1000 } ?? false
                let at = unchanged ? (known?["at"] ?? here.modified) : max(here.modified, (known?["at"] ?? 0) + 1)
                guard let there else { try await upload(name, here, at: at); continue }
                if there.deleted {
                    if there.at >= at {
                        LookCatalog.removeImported(id: name)
                        manifest[name] = nil
                        local[name] = nil
                        result.removed += 1
                    } else {
                        try await upload(name, here, at: at)
                    }
                } else if there.at > at {
                    try await download(name, at: there.at)
                } else if there.at < at {
                    try await upload(name, here, at: at)
                } else if known == nil {
                    manifest[name] = ["at": at, "mtime": here.modified]
                }
            } else if let known {
                // Was here, is not any more: deleted on this phone since.
                if let there, !there.deleted {
                    if there.at > (known["at"] ?? 0) {
                        try await download(name, at: there.at)   // changed elsewhere after our copy
                        continue
                    }
                    do {
                        try await KaonaAPI.call("DELETE", "/v1/me/lens/looks/" + KaonaAPI.segment(name)
                                                + "?at=\(Int(nowMs))", token: token)
                        result.sent += 1
                    } catch let failure as KaonaAPI.Failure where failure.status == 409 {
                        Diagnostics.log("sync: \(name) changed elsewhere, not deleted")
                    }
                }
                manifest[name] = nil
            } else if let there, !there.deleted {
                try await download(name, at: there.at)
            }
        }
        return result
    }
}

extension Notification.Name {
    /// Posted, on the main thread, when a synchronisation brought something to
    /// this phone. `userInfo` says what: "looks", "recipes", "camera".
    static let kaonaAccountSynced = Notification.Name("kaona.accountSynced")
    /// Posted with a `message` to show, when the account has something to say
    /// while its own screen is not open - a sign-in by the mail's link.
    static let kaonaAccountNotice = Notification.Name("kaona.accountNotice")
}
