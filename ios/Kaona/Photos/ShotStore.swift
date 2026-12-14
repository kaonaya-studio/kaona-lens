import CoreImage
import Foundation
import Photos
import UIKit

/// What the app remembers about a photograph, which is deliberately *not* the
/// photograph.
///
/// This used to keep its own copy of every frame and show those in the grid. That
/// made a second, private library which drifted from the real one the instant
/// anything was deleted in Photos - the app could not know, because add-only
/// permission is exactly the right not to look.
///
/// So the picture now lives in one place only, the camera roll, and what stays
/// here is what the library cannot hold: the neutral render, which no file in the
/// roll contains, and the recipe the frame was made with. Both are small, and both
/// would be lost forever otherwise.
///
/// Each entry is discarded as soon as its asset stops existing, so the sidecars
/// cannot outlive the pictures they describe.
enum ShotStore {

    static var directory: URL {
        let documents = FileManager.default.urls(for: .documentDirectory,
                                                 in: .userDomainMask)[0]
        return documents.appendingPathComponent("Shots", isDirectory: true)
    }

    struct Stored: Identifiable {
        let id: String
        let date: Date
        /// The photograph itself, in the library. Everything else here is a note
        /// about it.
        let assetID: String
        /// The full-size neutral in the library - the DNG, usually - when the
        /// Neutral output was kept. What the editor opens, so a later edit is made
        /// from the negative rather than from the grid's 1600-pixel copy.
        var neutralAssetID: String? = nil
        let neutralURL: URL
        var settings: Recipe?
        /// The finished picture, for an edit.
        ///
        /// A camera frame is shown by re-grading its neutral with its recipe. An
        /// edit cannot be: curves, colour bands and preset sliders are baked into
        /// a cube that no recipe names. Re-grading it with a recipe showed the
        /// wrong picture - the camera's look of the moment, not the edit - so the
        /// edit's own render is kept and shown instead.
        var gradedURL: URL? = nil
        /// The capture's DNG, kept inside the app for the latest frames when the
        /// Neutral output did not put one in the library. What the editor opens
        /// instead of the grid's small copy.
        var rawURL: URL? = nil
        /// Set for a clip: how long it runs and what kind it is.
        var video: VideoNote? = nil
        var isVideo: Bool { video != nil }
        /// The real-time recording a slow motion was made from, kept so it can be
        /// re-timed later: where it slows, by how much.
        var sourceURL: URL? = nil
        /// For an edit: its settings, and the original it was made from - so it
        /// can be opened again exactly as it was left.
        var edit: EditRecord? = nil

        var neutralData: Data? { try? Data(contentsOf: neutralURL) }
        var gradedData: Data? { gradedURL.flatMap { try? Data(contentsOf: $0) } }
    }

    /// Where an edit's original is: the full-size neutral or DNG in the library,
    /// or the negative this app kept. Copied from edit to edit, so re-editing
    /// always starts from the photograph as it was taken.
    struct EditSource: Codable, Equatable {
        var assetID: String?
        var rawFile: String?
    }

    struct EditRecord: Codable, Equatable {
        var state: PhotoEditor.EditState
        var source: EditSource
    }

    /// What the gallery needs to know about a clip without opening it.
    struct VideoNote: Codable, Equatable {
        /// Seconds, as it plays.
        var duration: Double
        /// "Video", "Slow motion 4x", "Time-lapse x30".
        var kind: String
        /// How the clip in the library was cut and timed from its source.
        var plan: ClipPlan?
        /// Frames a second of the kept real-time recording, for slow motion.
        var sourceRate: Double?
    }

    private struct Meta: Codable {
        var assetID: String
        /// Optional, so sidecars written before it existed still decode.
        var neutralAssetID: String?
        var settings: Recipe?
        var video: VideoNote?
        var edit: EditRecord?
    }

    /// Millisecond prefix so a plain filename sort is a chronological sort - no
    /// index file to fall out of step with the directory it describes.
    private static func stem(for date: Date) -> String {
        String(format: "%015.0f", date.timeIntervalSince1970 * 1000)
    }

    @discardableResult
    static func write(assetID: String,
                      neutralAssetID: String? = nil,
                      neutral: Data,
                      graded: Data? = nil,
                      raw: Data? = nil,
                      video: VideoNote? = nil,
                      source: URL? = nil,
                      edit: EditRecord? = nil,
                      settings: Recipe?,
                      date: Date = Date()) -> Stored? {
        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
            let id = stem(for: date)
            let neutralURL = directory.appendingPathComponent("\(id)-neutral.jpg")
            try neutral.write(to: neutralURL, options: .atomic)
            var gradedURL: URL?
            if let graded {
                let url = directory.appendingPathComponent("\(id)-graded.jpg")
                try graded.write(to: url, options: .atomic)
                gradedURL = url
            }
            var rawURL: URL?
            if let raw {
                let url = directory.appendingPathComponent("\(id)-raw.dng")
                try raw.write(to: url, options: .atomic)
                rawURL = url
                trimRaw()
            }
            var sourceURL: URL?
            if let source {
                let url = directory.appendingPathComponent("\(id)-source.mov")
                try? FileManager.default.removeItem(at: url)
                try FileManager.default.moveItem(at: source, to: url)
                sourceURL = url
                trimSources()
            }

            let meta = Meta(assetID: assetID, neutralAssetID: neutralAssetID,
                            settings: settings, video: video, edit: edit)
            try JSONEncoder().encode(meta)
                .write(to: directory.appendingPathComponent("\(id)-meta.json"),
                       options: .atomic)

            return Stored(id: id, date: date, assetID: assetID,
                          neutralAssetID: neutralAssetID,
                          neutralURL: neutralURL, settings: settings,
                          gradedURL: gradedURL, rawURL: rawURL, video: video,
                          sourceURL: sourceURL, edit: edit)
        } catch {
            Diagnostics.log("shot store write failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Newest first, and only those whose photograph is still in the library.
    ///
    /// Anything whose asset has gone is deleted here too rather than merely hidden.
    /// A sidecar describing a picture that no longer exists is not history, it is
    /// rubbish, and hiding it would leave the folder growing quietly forever.
    static func load(limit: Int) -> [Stored] {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: directory.path) else {
            return []
        }

        let ids = Set(names.compactMap { name -> String? in
            guard name.hasSuffix("-meta.json") else { return nil }
            return String(name.dropLast("-meta.json".count))
        })

        var entries: [Stored] = []
        for id in ids.sorted(by: >) {
            let neutralURL = directory.appendingPathComponent("\(id)-neutral.jpg")
            let metaURL = directory.appendingPathComponent("\(id)-meta.json")

            guard let data = try? Data(contentsOf: metaURL),
                  var meta = try? JSONDecoder().decode(Meta.self, from: data)
            else { continue }
            // Looks renamed since this note was written, under their new names.
            let lookID = meta.settings?.lookID
            meta.settings?.lookID = LookCatalog.currentID(lookID)
            let editLookID = meta.edit?.state.lookID
            meta.edit?.state.lookID = LookCatalog.currentID(editLookID)

            let seconds = (Double(id) ?? 0) / 1000
            let gradedURL = directory.appendingPathComponent("\(id)-graded.jpg")
            let rawURL = directory.appendingPathComponent("\(id)-raw.dng")
            let sourceURL = directory.appendingPathComponent("\(id)-source.mov")
            entries.append(Stored(id: id,
                                  date: Date(timeIntervalSince1970: seconds),
                                  assetID: meta.assetID,
                                  neutralAssetID: meta.neutralAssetID,
                                  neutralURL: neutralURL,
                                  settings: meta.settings,
                                  gradedURL: manager.fileExists(atPath: gradedURL.path)
                                      ? gradedURL : nil,
                                  rawURL: manager.fileExists(atPath: rawURL.path)
                                      ? rawURL : nil,
                                  video: meta.video,
                                  sourceURL: manager.fileExists(atPath: sourceURL.path)
                                      ? sourceURL : nil,
                                  edit: meta.edit))
        }

        // Only with full access to the library: without it every photograph
        // looks gone. The first launch after the app's identifier changed - a new
        // app to iOS, its permission not yet asked again - removed twenty entries
        // whose photographs were all still there.
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
            return Array(entries.prefix(limit))
        }

        // One fetch for the lot rather than one per entry.
        let alive = PhotoLibrary.surviving(entries.map(\.assetID))
        let (kept, orphaned) = entries.reduce(into: ([Stored](), [Stored]())) { result, entry in
            alive.contains(entry.assetID) ? result.0.append(entry) : result.1.append(entry)
        }

        if !orphaned.isEmpty {
            Diagnostics.log("history: \(orphaned.count) entries whose photo is gone, removing")
            orphaned.forEach { delete(id: $0.id) }
        }

        return Array(kept.prefix(limit))
    }

    static func delete(id: String) {
        for suffix in ["neutral.jpg", "graded.jpg", "raw.dng", "source.mov", "meta.json", "thumb.jpg", "looked.jpg",
                       "settings.json"] {
            // The last three belong to the older layout; sweeping them keeps an
            // upgrade from leaving a slow leak behind.
            try? FileManager.default.removeItem(
                at: directory.appendingPathComponent("\(id)-\(suffix)"))
        }
    }

    /// How many negatives are kept, and the space they may take between them.
    ///
    /// A 12 MP DNG is about 20 MB and a 48 MP one about 80, so a count alone could
    /// mean anything from half a gigabyte to two and a half. Both limits apply,
    /// and the newest are kept.
    static let rawLimit = 30
    static let rawBudget: Int64 = 1_500_000_000

    /// After an edit was changed in place: its render, recipe and settings.
    static func updateEdit(id: String, graded: Data?, settings: Recipe?, edit: EditRecord?) {
        let url = directory.appendingPathComponent("\(id)-meta.json")
        guard let data = try? Data(contentsOf: url),
              var meta = try? JSONDecoder().decode(Meta.self, from: data)
        else { return }
        meta.settings = settings
        meta.edit = edit
        try? JSONEncoder().encode(meta).write(to: url, options: .atomic)
        if let graded {
            try? graded.write(to: directory.appendingPathComponent("\(id)-graded.jpg"),
                              options: .atomic)
        }
    }

    /// Rewrites a clip's note after it has been edited.
    static func updateVideo(id: String, note: VideoNote) {
        let url = directory.appendingPathComponent("\(id)-meta.json")
        guard let data = try? Data(contentsOf: url),
              var meta = try? JSONDecoder().decode(Meta.self, from: data)
        else { return }
        meta.video = note
        try? JSONEncoder().encode(meta).write(to: url, options: .atomic)
    }

    /// Real-time slow-motion recordings kept for re-timing: the newest ten, and
    /// three gigabytes at most. A 20 s take at 100 fps is about 80 MB, at 200 fps
    /// about 140. Older clips keep their slow motion as rendered; only re-timing
    /// them is lost.
    static func trimSources() {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: directory.path) else { return }
        var kept = 0
        var bytes: Int64 = 0
        for name in names.filter({ $0.hasSuffix("-source.mov") }).sorted(by: >) {
            let url = directory.appendingPathComponent(name)
            let size = (try? manager.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
            if kept < 10, bytes + size <= 3_000_000_000 {
                kept += 1
                bytes += size
            } else {
                try? manager.removeItem(at: url)
                Diagnostics.log("clips: dropped the slow-motion source \(name) for space")
            }
        }
    }

    /// Drops the oldest negatives past either limit. The rest of the entry stays:
    /// the frame simply goes back to being edited from its small copy.
    static func trimRaw() {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: directory.path) else { return }
        var kept = 0
        var bytes: Int64 = 0
        var removed = 0
        for name in names.filter({ $0.hasSuffix("-raw.dng") }).sorted(by: >) {
            let url = directory.appendingPathComponent(name)
            let size = (try? manager.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
            if kept < rawLimit, bytes + size <= rawBudget {
                kept += 1
                bytes += size
            } else {
                try? manager.removeItem(at: url)
                removed += 1
            }
        }
        if removed > 0 {
            Diagnostics.log("raw cache: kept \(kept) negatives (\(bytes / 1_000_000) MB), "
                            + "removed \(removed)")
        }
    }

    /// Drops the oldest beyond the limit, so the folder cannot grow without bound
    /// on a phone whose owner never thinks about it.
    static func trim(to limit: Int) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        else { return }
        let ids = Set(names.compactMap { name -> String? in
            guard name.hasSuffix("-meta.json") else { return nil }
            return String(name.dropLast("-meta.json".count))
        })
        for id in ids.sorted(by: >).dropFirst(limit) {
            delete(id: id)
        }
    }
}
