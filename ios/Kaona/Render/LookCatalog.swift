import CoreImage
import Foundation

/// One selectable look: a display name plus its LUT, parsed once.
final class Look: Identifiable, ObservableObject {
    let id: String
    let name: String
    /// One of the looks that come with Kaona Pro. Everyone sees it in the picker;
    /// choosing it takes Pro - see `LookCatalog.isLocked`.
    let isPro: Bool
    private let url: URL?
    private let colorSpace: CGColorSpace
    /// The Lightroom preset this look was made from, when it was made from one.
    private let presetURL: URL?
    private var cachedPreset: LightroomPreset?

    private let lock = NSLock()
    private var cachedLUT: CubeLUT?
    private var loadFailed = false

    init(id: String, name: String, url: URL, colorSpace: CGColorSpace,
         presetURL: URL? = nil, isPro: Bool = false) {
        self.id = id
        self.name = name
        self.isPro = isPro
        self.url = url
        self.colorSpace = colorSpace
        self.presetURL = presetURL
    }

    /// A look that exists only in memory: the editor's adjusted preset.
    init(id: String, name: String, lut: CubeLUT, colorSpace: CGColorSpace) {
        self.id = id
        self.name = name
        self.isPro = false
        self.url = nil
        self.colorSpace = colorSpace
        self.presetURL = nil
        self.cachedLUT = lut
    }

    /// The parsed cube, for building edits on top of this look.
    var parsedLUT: CubeLUT? {
        _ = makeFilter()
        lock.lock()
        defer { lock.unlock() }
        return cachedLUT
    }

    /// Whether this look can be opened up and adjusted, setting by setting.
    var isPreset: Bool { presetURL != nil }

    /// The preset behind this look, parsed on first use.
    var preset: LightroomPreset? {
        lock.lock()
        defer { lock.unlock() }
        if let cachedPreset { return cachedPreset }
        guard let presetURL, let text = try? String(contentsOf: presetURL, encoding: .utf8),
              let parsed = try? LightroomPreset(xmp: text, name: name)
        else { return nil }
        cachedPreset = parsed
        return parsed
    }

    /// Returns a **fresh** filter every call, deliberately.
    ///
    /// What is cached is the parsed cube — that is the expensive part: 35 937
    /// entries, ~570 KB, and a file parse. The `CIFilter` never is. `CIFilter` is
    /// not thread-safe and `RenderPipeline.process` mutates it through
    /// `setValue(_:forKey:)`; the preview does that on the video queue at frame
    /// rate while a capture does the same on its own queue. Handing both the same
    /// instance is two threads writing one object, and it crashes. Building a
    /// filter around already-parsed Data costs nothing.
    func makeFilter() -> CIFilter? {
        lock.lock()
        defer { lock.unlock() }

        if let cachedLUT {
            return cachedLUT.makeFilter(colorSpace: colorSpace)
        }
        if loadFailed { return nil }
        guard let url else { return nil }

        do {
            let lut = try CubeLUT(contentsOf: url)
            cachedLUT = lut
            return lut.makeFilter(colorSpace: colorSpace)
        } catch {
            loadFailed = true
            Diagnostics.log("look '\(id)' failed to load: \(error.localizedDescription)")
            return nil
        }
    }
}

/// Discovers every `.cube` shipped in the bundle.
///
/// Drop a new file into `Resources/Looks/` and it shows up in the picker — no
/// code change. Filenames become display names: `warm_film.cube` -> "Warm Film",
/// unless the file declares its own TITLE.
///
/// A look may ship with the Lightroom preset it was made from beside it -
/// `lilas.cube` and `lilas.xmp`. It then behaves as an imported preset does: the
/// editor opens it up setting by setting, and it gets the adaptive base. The
/// preset is the source and the cube is baked from it by `tools/bake_looks.swift`.
enum LookCatalog {

    /// The looks that come with Kaona Pro, by identifier. They ship in the
    /// bundle like the others and everyone sees them in the picker, on the same
    /// sample photograph; choosing one takes Pro.
    static let proIDs: Set<String> = [
        "glycine", "prune", "nocturne", "orage",    // dusk
        "lichen", "safran", "sable",                // scrubland
        "lin", "givre", "poudre",                   // studio and mineral
    ]

    /// Whether a look is one of Pro's, with Pro not unlocked.
    static func isLocked(_ look: Look) -> Bool { look.isPro && !ProAccess.isUnlocked }

    /// The Pro looks' names as the picker shows them, for the Pro screen.
    static var proNames: [String] {
        (Bundle.main.urls(forResourcesWithExtension: "cube", subdirectory: nil) ?? [])
            .filter { proIDs.contains($0.deletingPathExtension().lastPathComponent) }
            .map { displayName(for: $0, id: $0.deletingPathExtension().lastPathComponent) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Where imported cubes live. Inside Documents rather than the bundle, which
    /// is read-only and signed - anything added after install has to go here.
    /// The built-in looks' earlier identifiers, and what they are called now.
    ///
    /// Renamed to names of this app's own, with nothing in them that points to
    /// where they were first modelled from. Settings, recipes and gallery notes
    /// written before keep the old identifiers, so every place that reads one
    /// passes it through `currentID`.
    static let renamed: [String: String] = [
        "blue": "azur",
        "classic": "argentique",
        "contemporary": "clair",
        "eternal": "memoire",
        "house_neutral": "naturel",
        "monochrome": "noir",
        "monochrome_hard": "graphite",
        "sepia": "ambre",
    ]

    /// An identifier as it is now, whichever name it was saved under.
    static func currentID(_ id: String?) -> String? {
        guard let id else { return nil }
        return renamed[id] ?? id
    }

    static var importedDirectory: URL {
        let documents = FileManager.default.urls(for: .documentDirectory,
                                                 in: .userDomainMask)[0]
        return documents.appendingPathComponent("Looks", isDirectory: true)
    }

    /// Whether `name` can name an imported look's files: no path in it (`/`,
    /// `\`), no control character, not `.` or `..` - as kaona-api's checkName.
    /// Names also come from the account's synchronisation and from backup
    /// files, which anyone can write; one like `../../Library/x` must not write
    /// or delete a file outside the looks' folder.
    static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.unicodeScalars.contains {
            $0 == "/" || $0 == "\\" || $0.properties.generalCategory == .control
        }
    }

    /// An imported look's file, once its name is known to keep it inside the
    /// looks' folder: a safe name, and nothing but that name and extension in
    /// the last component (checked on the path's text, whether the file exists
    /// or not).
    static func importedFile(_ name: String, extension ext: String) throws -> URL {
        guard isSafeName(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        let url = importedDirectory.appendingPathComponent(name).appendingPathExtension(ext)
        guard url.lastPathComponent == name + "." + ext else { throw CocoaError(.fileWriteInvalidFileName) }
        return url
    }

    /// Copies a picked `.cube` in, after checking it parses.
    ///
    /// Validated before it is kept, not after: a file that fails to parse would
    /// otherwise sit in the picker as a look that silently does nothing, which is
    /// far more confusing than an import that refuses itself.
    @discardableResult
    static func importCube(from source: URL) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        _ = try CubeLUT(contentsOf: source)

        try FileManager.default.createDirectory(at: importedDirectory,
                                                withIntermediateDirectories: true)
        var destination = importedDirectory
            .appendingPathComponent(source.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("cube")

        var counter = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = importedDirectory
                .appendingPathComponent(
                    source.deletingPathExtension().lastPathComponent + " \(counter)")
                .appendingPathExtension("cube")
            counter += 1
        }

        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    /// Turns a Lightroom preset into a look, and returns it for what does not fit.
    ///
    /// The preset is not kept - only the LUT computed from it - so a look made this
    /// way behaves exactly like any other imported one: it appears in the picker and
    /// in the editor, and it can be removed the same way.
    static func importPreset(from source: URL) throws -> (id: String, preset: LightroomPreset) {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        var text = try String(contentsOf: source, encoding: .utf8)
        let name = source.deletingPathExtension().lastPathComponent
        var preset = try LightroomPreset(xmp: text, name: name)
        // Calibrated on the way in, so a preset is steady from its first use.
        if !preset.isCurrent {
            text = LightroomPreset.uncalibrated(text)
            preset = try LightroomPreset(xmp: text, name: name)
            text = LightroomPreset.calibrated(text, with: preset.calibration())
            preset = try LightroomPreset(xmp: text, name: name)
        }

        try FileManager.default.createDirectory(at: importedDirectory,
                                                withIntermediateDirectories: true)
        // Same name, same look: importing a preset again replaces it rather than
        // adding "Preset 1 2" beside "Preset 1". The XMP is kept next to the cube,
        // because the editor reopens the preset to adjust it, and a LUT alone
        // cannot be taken apart again.
        let destination = importedDirectory.appendingPathComponent(name)
            .appendingPathExtension("cube")
        try preset.cube().write(to: destination, atomically: true, encoding: .utf8)
        try text.write(to: destination.deletingPathExtension().appendingPathExtension("xmp"),
                       atomically: true, encoding: .utf8)

        // Parsed back before it is offered, as a picked cube is: a LUT the pipeline
        // cannot read would otherwise sit in the picker doing nothing.
        _ = try CubeLUT(contentsOf: destination)
        return (destination.deletingPathExtension().lastPathComponent, preset)
    }

    /// Calibrates imported presets that predate calibration, rewriting each one's
    /// XMP and cube. Returns how many were done. Off the main thread.
    static func calibrateImported() -> Int {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: importedDirectory,
                                                           includingPropertiesForKeys: nil)
        else { return 0 }
        var done = 0
        for xmp in files where xmp.pathExtension.lowercased() == "xmp" {
            guard var text = try? String(contentsOf: xmp, encoding: .utf8) else { continue }
            let id = xmp.deletingPathExtension().lastPathComponent
            do {
                // Done again whenever the engine has changed since.
                if let existing = try? LightroomPreset(xmp: text, name: id), existing.isCurrent {
                    continue
                }
                text = LightroomPreset.uncalibrated(text)
                let preset = try LightroomPreset(xmp: text, name: id)
                let calibration = preset.calibration()
                text = LightroomPreset.calibrated(text, with: calibration)
                let calibrated = try LightroomPreset(xmp: text, name: id)
                try text.write(to: xmp, atomically: true, encoding: .utf8)
                try calibrated.cube().write(to: xmp.deletingPathExtension().appendingPathExtension("cube"),
                                            atomically: true, encoding: .utf8)
                done += 1
                Diagnostics.log(String(format: "calibration: %@ balance %.3f/%.3f/%.3f exposure %+.2f",
                                       id, calibration["LumiereCalibR"] ?? 1,
                                       calibration["LumiereCalibG"] ?? 1,
                                       calibration["LumiereCalibB"] ?? 1,
                                       calibration["LumiereCalibExposure"] ?? 0))
            } catch {
                Diagnostics.log("calibration: \(id) failed - \(error.localizedDescription)")
            }
        }
        return done
    }

    /// The file to hand over when a look is exported: the preset's XMP when it
    /// came from one - which Lightroom can read back - and the cube otherwise.
    static func exportURL(for id: String) -> URL {
        let cube = importedDirectory.appendingPathComponent(id).appendingPathExtension("cube")
        let xmp = cube.deletingPathExtension().appendingPathExtension("xmp")
        return FileManager.default.fileExists(atPath: xmp.path) ? xmp : cube
    }

    enum RenameError: LocalizedError {
        case empty, taken(String)
        var errorDescription: String? {
            switch self {
            case .empty: return String(localized: "A name cannot be empty.")
            case let .taken(name): return String(localized: "There is already a look called \"\(name)\".")
            }
        }
    }

    /// Renames an imported look - its files, its title, and the name inside its
    /// preset, so that exporting it to Lightroom shows the new name there too.
    /// Returns the new identifier.
    static func rename(id: String, to requested: String) throws -> String {
        let name = requested.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        guard !name.isEmpty else { throw RenameError.empty }
        guard name != id else { return id }

        let oldCube = importedDirectory.appendingPathComponent(id).appendingPathExtension("cube")
        let newCube = importedDirectory.appendingPathComponent(name).appendingPathExtension("cube")
        guard !FileManager.default.fileExists(atPath: newCube.path) else {
            throw RenameError.taken(name)
        }

        // The title line is what the picker shows, so it is rewritten rather than
        // left naming the old file.
        var text = try String(contentsOf: oldCube, encoding: .utf8)
        var lines = text.components(separatedBy: "\n")
        if let index = lines.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("TITLE")
        }) {
            lines[index] = "TITLE \"\(name)\""
        } else {
            lines.insert("TITLE \"\(name)\"", at: 0)
        }
        text = lines.joined(separator: "\n")
        try text.write(to: newCube, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: oldCube)

        let oldXMP = oldCube.deletingPathExtension().appendingPathExtension("xmp")
        if FileManager.default.fileExists(atPath: oldXMP.path) {
            var xmp = try String(contentsOf: oldXMP, encoding: .utf8)
            // Lightroom lists a preset by the name stored inside it, not by the
            // file's name.
            if let expression = try? NSRegularExpression(
                pattern: #"(<crs:Name>\s*<rdf:Alt>\s*<rdf:li[^>]*>)([^<]*)"#) {
                let range = NSRange(xmp.startIndex..., in: xmp)
                xmp = expression.stringByReplacingMatches(
                    in: xmp, range: range,
                    withTemplate: "$1" + NSRegularExpression.escapedTemplate(for: name))
            }
            try xmp.write(to: newCube.deletingPathExtension().appendingPathExtension("xmp"),
                          atomically: true, encoding: .utf8)
            try FileManager.default.removeItem(at: oldXMP)
        }
        return name
    }

    static func removeImported(id: String) {
        guard let url = try? importedFile(id, extension: "cube") else { return }
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("xmp"))
    }

    static func isImported(id: String) -> Bool {
        FileManager.default.fileExists(
            atPath: importedDirectory.appendingPathComponent(id)
                .appendingPathExtension("cube").path)
    }

    static func load(colorSpace: CGColorSpace) -> [Look] {
        let bundled = Bundle.main.urls(forResourcesWithExtension: "cube", subdirectory: nil) ?? []
        let imported = (try? FileManager.default.contentsOfDirectory(
            at: importedDirectory,
            includingPropertiesForKeys: nil))?.filter { $0.pathExtension.lowercased() == "cube" } ?? []
        func look(_ url: URL, shipped: Bool) -> Look {
            let id = url.deletingPathExtension().lastPathComponent
            let xmp = url.deletingPathExtension().appendingPathExtension("xmp")
            return Look(id: id, name: displayName(for: url, id: id), url: url, colorSpace: colorSpace,
                        presetURL: FileManager.default.fileExists(atPath: xmp.path) ? xmp : nil,
                        // Only a look that ships can be Pro's: an imported file that
                        // happens to share a name is the person's own.
                        isPro: shipped && proIDs.contains(id))
        }
        let looks = bundled.map { look($0, shipped: true) } + imported.map { look($0, shipped: false) }

        if looks.isEmpty {
            Diagnostics.log("""
            No .cube files found in the bundle. Run:
                python tools/make_placeholder_lut.py
            and confirm Resources/Looks is in the target's Copy Bundle Resources phase.
            """)
        }

        // Keep a stable, sensible order rather than the filesystem's.
        // Numbers in order, as a person reads them: Preset 2 before Preset 10.
        // The looks still locked come after the ones that can be used, so nobody
        // has to scroll past padlocks to reach a look that is theirs; with Pro
        // there is nothing locked and the order is the plain one.
        let unlocked = ProAccess.isUnlocked
        return looks.sorted { first, second in
            let firstLocked = first.isPro && !unlocked
            let secondLocked = second.isPro && !unlocked
            if firstLocked != secondLocked { return secondLocked }
            return first.name.localizedStandardCompare(second.name) == .orderedAscending
        }
    }

    /// Reads only the TITLE line; avoids parsing 35 937 entries just to build a label.
    private static func displayName(for url: URL, id: String) -> String {
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            if let head = try? handle.read(upToCount: 512),
               let text = String(data: head, encoding: .utf8) {
                for line in text.split(whereSeparator: \.isNewline) {
                    guard line.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("TITLE")
                    else { continue }
                    if let quoted = line.range(of: "\"([^\"]*)\"", options: .regularExpression) {
                        let title = String(line[quoted]).replacingOccurrences(of: "\"", with: "")
                        if !title.isEmpty { return title }
                    }
                }
            }
        }
        return id.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

extension Notification.Name {
    /// Posted when a look is added from somewhere other than the camera's own
    /// import - the editor's "Save as preset" - so the camera reloads its list.
    static let kaonaLooksChanged = Notification.Name("kaona.looksChanged")
    /// Posted when Pro is unlocked or no longer is, so the camera sorts its looks
    /// again and lets go of one it may no longer use.
    static let kaonaProChanged = Notification.Name("kaona.proChanged")
}
