import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Everything a person has added to the app, in one file they keep themselves:
/// their presets, their LUTs and their recipes.
///
/// One JSON file rather than a folder, because a single file is what the Files
/// app moves, shares and keeps in iCloud Drive without fuss. Presets travel as
/// their XMP, from which the LUT is rebuilt on restore; a LUT imported as a
/// cube travels as its text. Restoring adds to what is there, replacing only
/// what has the same name.
struct KaonaBackup: Codable {
    struct Item: Codable {
        var id: String
        var name: String
        /// The preset's settings, for a Lightroom preset.
        var xmp: String?
        /// The table itself, for a LUT imported as a cube.
        var cube: String?
    }

    var version = 1
    var created = Date()
    var looks: [Item]
    var recipes: [Recipe]

    /// What is in the app now.
    static func current(looks: [Look], recipes: [Recipe]) -> KaonaBackup {
        let items: [Item] = looks.filter { LookCatalog.isImported(id: $0.id) }.compactMap { look in
            let cube = LookCatalog.importedDirectory.appendingPathComponent(look.id)
                .appendingPathExtension("cube")
            let xmp = cube.deletingPathExtension().appendingPathExtension("xmp")
            if let text = try? String(contentsOf: xmp, encoding: .utf8) {
                return Item(id: look.id, name: look.name, xmp: text)
            }
            if let text = try? String(contentsOf: cube, encoding: .utf8) {
                return Item(id: look.id, name: look.name, cube: text)
            }
            return nil
        }
        return KaonaBackup(looks: items, recipes: recipes)
    }

    /// Writes the looks back into the catalogue. Returns how many were restored.
    func restoreLooks() -> Int {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var restored = 0
        for item in looks {
            // A backup file can come from anyone: a look's name that would lead
            // out of the looks' folder is not restored - checked before the
            // temporary file is written.
            guard LookCatalog.isSafeName(item.id) else {
                Diagnostics.log("backup: a look whose name is not a file's, skipped")
                continue
            }
            do {
                if let xmp = item.xmp {
                    let url = folder.appendingPathComponent(item.id).appendingPathExtension("xmp")
                    try xmp.write(to: url, atomically: true, encoding: .utf8)
                    _ = try LookCatalog.importPreset(from: url)
                    restored += 1
                } else if let cube = item.cube {
                    // Over a look of the same name, as presets are.
                    let target = try LookCatalog.importedFile(item.id, extension: "cube")
                    try FileManager.default.createDirectory(at: LookCatalog.importedDirectory,
                                                            withIntermediateDirectories: true)
                    try cube.write(to: target, atomically: true, encoding: .utf8)
                    _ = try CubeLUT(contentsOf: target)
                    restored += 1
                }
            } catch {
                Diagnostics.log("backup: could not restore \(item.name) - \(error.localizedDescription)")
            }
        }
        return restored
    }
}

/// The backup as a document, for the system's file exporter.
struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
