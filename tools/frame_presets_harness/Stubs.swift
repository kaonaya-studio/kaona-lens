import Foundation

struct AdaptiveCorrection: Codable, Equatable {}

struct Recipe: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var lookID: String?
    var intensity: Float
    var grain: Float
    var halation: Float
    var blackPoint: Float
    var temperature: Float
    var tint: Float
    var vignette: Float = 0
    var bokeh: Float = 0
    var lensCharacter: Float = 0
    var adaptive: AdaptiveCorrection? = nil
}

enum Diagnostics { static func log(_ s: String) { print("  log:", s) } }

enum KaonaAPI {
    struct Failure: Error { let status: Int }
    static func call(_ m: String, _ p: String, token: String? = nil, body: [String: Any]? = nil) async throws -> Any {
        throw Failure(status: 404)
    }
}

enum LookCatalog {
    static let renamed = ["eternal": "memoire"]
    static func currentID(_ id: String?) -> String? { id.map { renamed[$0] ?? $0 } }
    static var importedDirectory: URL { URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("LooksTest") }
    static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.unicodeScalars.contains {
            $0 == "/" || $0 == "\\" || $0.properties.generalCategory == .control
        }
    }
    static func importedFile(_ name: String, extension ext: String) throws -> URL {
        guard isSafeName(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        let url = importedDirectory.appendingPathComponent(name).appendingPathExtension(ext)
        guard url.lastPathComponent == name + "." + ext else { throw CocoaError(.fileWriteInvalidFileName) }
        return url
    }
    static var imported: Set<String> = []
    static func isImported(id: String) -> Bool { imported.contains(id) }
    static var importedFrom: [URL] = []
    static func importPreset(from source: URL) throws -> (id: String, preset: Int) {
        importedFrom.append(source)
        let id = source.deletingPathExtension().lastPathComponent
        imported.insert(id)
        return (id, 0)
    }
    static func removeImported(id: String) { imported.remove(id) }
}
