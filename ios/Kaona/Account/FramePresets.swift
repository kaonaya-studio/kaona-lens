import CoreFoundation
import Foundation

/// The presets made in Kaona Frame, brought to this phone through the same
/// Kaona ID.
///
/// Frame keeps them as recipes - the same look and the same nine settings as
/// this app's `Recipe` - under `GET /v1/me/presets`, or, while the server has
/// no such route, in the shared settings under `kaona:presets` as a map of
/// `{ id, name, recipe, xmpText, updatedAt, deleted }`. Each becomes a recipe
/// here; one that carries a Lightroom preset (`xmpText`) also becomes a look,
/// with Pro, as importing one does.
///
/// One way only. Nothing here ever writes to Frame's presets: they are a value
/// Frame rewrites whole, and a phone that wrote into it could undo what Frame
/// had just saved. Nor is anything deleted here because it was deleted there:
/// what came to this phone is this phone's from then on.
///
/// Everything in them is untrusted - another device wrote it - and checked
/// before use: the identifier against Frame's own rule, the name as a file's
/// name (it may become one), every setting a finite number within Frame's
/// range, the look one this phone has, the preset's size. Whatever fails is
/// left out, the rest goes on.
enum FramePresets {

    /// One of Frame's presets, checked.
    struct Preset: Equatable {
        let id: String
        let name: String
        let updatedAt: Double
        let deleted: Bool
        let recipe: Recipe
        /// The Lightroom preset, when Frame sent one.
        let xmp: String?
    }

    static let maxEntries = 400
    static let maxNameLength = 120
    static let maxXMPBytes = 64 * 1024

    private static let manifestKey = "kaona.sync.frame"

    // MARK: - Reading

    /// Frame's presets on the account: the route when the server has it, the
    /// shared setting otherwise. Never fails the synchronisation: a server that
    /// does not answer is a server with no presets for now.
    static func fetch(token: String, settings: [String: Any]) async -> [Preset] {
        let known = knownLook()
        do {
            let answer = try await KaonaAPI.call("GET", "/v1/me/presets", token: token)
            return parse(answer, knownLook: known)
        } catch let failure as KaonaAPI.Failure where failure.status == 404 {
            // As Frame does: no route yet, the presets are in the settings.
        } catch {
            Diagnostics.log("frame: presets not read - \(error.localizedDescription)")
        }
        let entry = settings["kaona:presets"] as? [String: Any]
        return parse(entry?["v"], knownLook: known)
    }

    /// Every acceptable preset of a list (the route's array) or of a map by
    /// identifier (the setting's), at most `maxEntries` of them.
    static func parse(_ raw: Any?, knownLook: (String) -> Bool) -> [Preset] {
        var entries: [(key: String?, value: Any)] = []
        if let list = raw as? [Any] {
            entries = list.map { (nil, $0) }
        } else if let map = raw as? [String: Any] {
            entries = map.map { ($0.key, $0.value) }
        }
        var out: [String: Preset] = [:]
        for entry in entries.prefix(maxEntries) {
            guard let fields = entry.value as? [String: Any],
                  let preset = preset(fields, knownLook: knownLook) else { continue }
            // Filed under another identifier than its own: not Frame's doing.
            if let key = entry.key, key != preset.id { continue }
            if let other = out[preset.id], other.updatedAt >= preset.updatedAt { continue }
            out[preset.id] = preset
        }
        return out.values.sorted { $0.id < $1.id }
    }

    /// One preset, or nil when anything in it is not as Frame writes it.
    static func preset(_ fields: [String: Any], knownLook: (String) -> Bool) -> Preset? {
        guard let id = fields["id"] as? String, isFrameID(id),
              let updatedAt = finite(fields["updatedAt"]), updatedAt > 0 else { return nil }
        let deleted = (fields["deleted"] as? Bool) ?? false
        let source = (fields["recipe"] as? [String: Any]) ?? fields
        // A tombstone carries no name; it is kept so a later version is known to be one.
        guard let name = cleanName(fields["name"] ?? source["name"]) ?? (deleted ? id : nil) else { return nil }

        func value(_ key: String, _ range: ClosedRange<Float>, _ fallback: Float) -> Float {
            guard let number = finite(source[key]) else { return fallback }
            return min(range.upperBound, max(range.lowerBound, Float(number)))
        }
        var look: String?
        if let requested = source["lookID"] as? String, !requested.isEmpty, requested.count <= 64 {
            let current = LookCatalog.currentID(requested) ?? requested
            if knownLook(current) { look = current }
        }
        let recipe = Recipe(name: name,
                            lookID: look,
                            intensity: value("intensity", 0...1, 1),
                            grain: value("grain", 0...1, 0),
                            halation: value("halation", 0...1, 0),
                            blackPoint: value("blackPoint", -0.4...0.4, 0),
                            temperature: value("temperature", -1...1, 0),
                            tint: value("tint", -1...1, 0),
                            vignette: value("vignette", 0...1, 0),
                            bokeh: value("bokeh", 0...1, 0),
                            lensCharacter: value("lensCharacter", 0...1, 0))

        var xmp: String?
        if let text = fields["xmpText"] as? String, !text.isEmpty {
            // Too heavy, or not a Lightroom preset: the recipe alone comes.
            if text.utf8.count <= maxXMPBytes, text.contains("crs:") { xmp = text }
        }
        return Preset(id: id, name: name, updatedAt: updatedAt.rounded(), deleted: deleted,
                      recipe: recipe, xmp: xmp)
    }

    /// Frame's rule for an identifier: `^[A-Za-z0-9_-]{1,64}$`.
    static func isFrameID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 64 && id.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-")
        }
    }

    /// A name usable as a recipe's and as a look file's: trimmed, at most 120
    /// characters, no invisible character, nothing a path is made of, not
    /// hidden. Refused rather than mended: a name changed here would no longer
    /// be the one the other devices know.
    static func cleanName(_ raw: Any?) -> String? {
        guard let text = raw as? String else { return nil }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Counted as Frame and the server count it, in UTF-16 units.
        guard !name.isEmpty, name.utf16.count <= maxNameLength, !name.hasPrefix("."),
              LookCatalog.isSafeName(name) else { return nil }
        let hidden = name.unicodeScalars.contains {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return true
            default: return false
            }
        }
        return hidden ? nil : name
    }

    /// A JSON number that is a number - not a boolean, not infinite.
    private static func finite(_ raw: Any?) -> Double? {
        guard let number = raw as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let value = number.doubleValue
        return value.isFinite ? value : nil
    }

    /// Whether a look of this identifier is on this phone: one of the app's,
    /// or one imported here.
    private static func knownLook() -> (String) -> Bool {
        let bundled = bundledIDs()
        return { id in
            LookCatalog.isSafeName(id) && (bundled.contains(id) || LookCatalog.isImported(id: id))
        }
    }

    private static func bundledIDs() -> Set<String> {
        Set((Bundle.main.urls(forResourcesWithExtension: "cube", subdirectory: nil) ?? [])
            .map { $0.deletingPathExtension().lastPathComponent })
    }

    // MARK: - What this phone already took

    /// For each of Frame's identifiers, the version taken as a recipe and as a
    /// look, and under which name: a preset is taken again only when Frame has
    /// a newer one, so one deleted here stays deleted until Frame changes it.
    private static var manifest: [String: [String: Any]] {
        get { UserDefaults.standard.dictionary(forKey: manifestKey) as? [String: [String: Any]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: manifestKey) }
    }

    static func forget() {
        UserDefaults.standard.removeObject(forKey: manifestKey)
    }

    // MARK: - Recipes

    /// Adds Frame's new or changed presets to `recipes`. Returns how many.
    ///
    /// A changed one replaces the recipe its earlier version became - only
    /// that one, which this phone added or recognised as Frame's. A name this
    /// list already has is not added twice: with the same look and settings it
    /// is the same preset, brought by another phone through the account, and
    /// is taken as Frame's; otherwise it is a recipe of this phone's own,
    /// which is never overwritten, nor removed later. `fits` says whether a
    /// list still goes to the account: past that, a preset waits for room
    /// rather than pushing the person's own recipes off the account.
    static func mergeRecipes(_ presets: [Preset], into recipes: inout [Recipe],
                             fits: ([Recipe]) -> Bool) -> Int {
        var seen = manifest
        defer { manifest = seen }
        var added = 0
        for preset in presets where !preset.deleted {
            var entry = seen[preset.id] ?? [:]
            if let at = entry["recipeAt"] as? Double, at >= preset.updatedAt { continue }
            var candidate = recipes
            if let earlier = entry["recipeName"] as? String {
                candidate.removeAll { $0.name == earlier }
            }
            if let existing = candidate.first(where: { $0.name == preset.name }) {
                if sameSettings(existing, preset.recipe) {
                    entry["recipeName"] = preset.name
                } else {
                    Diagnostics.log("frame: a recipe called so is already here, kept as it is")
                    entry["recipeName"] = nil
                }
                recipes = candidate
            } else {
                candidate.append(preset.recipe)
                guard fits(candidate) else {
                    Diagnostics.log("frame: no room left on the account for more recipes, later")
                    continue
                }
                recipes = candidate
                entry["recipeName"] = preset.name
                added += 1
            }
            entry["recipeAt"] = preset.updatedAt
            seen[preset.id] = entry
        }
        return added
    }

    /// The same look and the same settings, as far as a trip through JSON keeps them.
    private static func sameSettings(_ a: Recipe, _ b: Recipe) -> Bool {
        let pairs: [(Float, Float)] = [(a.intensity, b.intensity), (a.grain, b.grain), (a.halation, b.halation),
                                       (a.blackPoint, b.blackPoint), (a.temperature, b.temperature), (a.tint, b.tint),
                                       (a.vignette, b.vignette), (a.lensCharacter, b.lensCharacter)]
        return LookCatalog.currentID(a.lookID) == LookCatalog.currentID(b.lookID)
            && pairs.allSatisfy { abs($0.0 - $0.1) < 0.0005 }
    }

    // MARK: - Looks

    /// Makes a look of each new or changed preset that carries a Lightroom
    /// preset, through the same door as one picked in Files. Pro's, as
    /// importing is: the caller checks. Returns how many.
    static func importLooks(_ presets: [Preset]) -> Int {
        var seen = manifest
        defer { manifest = seen }
        let bundled = bundledIDs()
        let manager = FileManager.default
        var made = 0
        for preset in presets where !preset.deleted {
            guard let xmp = preset.xmp else { continue }
            var entry = seen[preset.id] ?? [:]
            if let at = entry["lookAt"] as? Double, at >= preset.updatedAt { continue }
            let earlier = entry["lookName"] as? String
            entry["lookAt"] = preset.updatedAt
            seen[preset.id] = entry
            let name = preset.name
            // Never over one of the app's looks, nor over one that did not come from this preset.
            guard !bundled.contains(name), earlier == name || !LookCatalog.isImported(id: name) else {
                Diagnostics.log("frame: a look called so is already here, kept as it is")
                continue
            }
            do {
                // The name is checked to stay inside the looks' folder before anything is written.
                _ = try LookCatalog.importedFile(name, extension: "cube")
                let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try manager.createDirectory(at: folder, withIntermediateDirectories: true)
                defer { try? manager.removeItem(at: folder) }
                let file = folder.appendingPathComponent(name).appendingPathExtension("xmp")
                guard file.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL,
                      file.lastPathComponent == name + ".xmp" else { throw CocoaError(.fileWriteInvalidFileName) }
                try xmp.write(to: file, atomically: true, encoding: .utf8)
                // A look its earlier version made under another name stays: it is this phone's now.
                let imported = try LookCatalog.importPreset(from: file)
                entry["lookName"] = imported.id
                seen[preset.id] = entry
                made += 1
            } catch {
                Diagnostics.log("frame: a preset could not become a look - \(error.localizedDescription)")
            }
        }
        return made
    }
}
