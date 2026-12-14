// Bakes the looks that ship as Lightroom presets.
//
// Each `.xmp` in the looks folder is a look's source: its settings, and its name
// as the picker shows it. This calibrates it and samples it into the `.cube`
// beside it, exactly as the app does when someone imports a preset - compiled
// with the app's own converter, so what ships is what the phone would have
// computed, not a second implementation's idea of it.
//
// On the Mac, from the repository:
//
//   swiftc -O ios/Kaona/Render/LightroomPreset.swift ios/Kaona/Render/CubeLUT.swift \
//          tools/bake_looks.swift -o bake_looks
//   ./bake_looks ios/Kaona/Resources/Looks android/app/src/main/assets/looks
//
// The first folder is read and written in place; every folder after it receives a
// copy of each preset and its cube, so the Android app ships the same files.
//
// Run it again whenever `LightroomPreset.engineVersion` is raised: a bundled look
// is never recalibrated on the phone, since the bundle cannot be written to.
// Running it twice changes nothing.

import Foundation

@main
struct BakeLooks {
    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count >= 2 else {
            print("usage: bake_looks looks-folder [copy-to-folder ...]")
            exit(1)
        }
        let folder = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let copies = arguments.dropFirst(2).map { URL(fileURLWithPath: $0, isDirectory: true) }

        let files = ((try? FileManager.default.contentsOfDirectory(at: folder,
                                                                   includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "xmp" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else {
            print("no .xmp in \(folder.path)")
            exit(1)
        }

        var failed = 0
        for url in files {
            let id = url.deletingPathExtension().lastPathComponent
            do {
                var text = try String(contentsOf: url, encoding: .utf8)
                let name = title(in: text) ?? id
                // As `LookCatalog.importPreset` does it.
                text = LightroomPreset.uncalibrated(text)
                var preset = try LightroomPreset(xmp: text, name: name)
                let calibration = preset.calibration()
                text = LightroomPreset.calibrated(text, with: calibration)
                preset = try LightroomPreset(xmp: text, name: name)

                let cube = url.deletingPathExtension().appendingPathExtension("cube")
                try text.write(to: url, atomically: true, encoding: .utf8)
                try preset.cube().write(to: cube, atomically: true, encoding: .utf8)
                // Read back, as the app will read it.
                let parsed = try CubeLUT(contentsOf: cube)

                for target in copies {
                    try FileManager.default.createDirectory(at: target,
                                                            withIntermediateDirectories: true)
                    for file in [url, cube] {
                        let destination = target.appendingPathComponent(file.lastPathComponent)
                        try? FileManager.default.removeItem(at: destination)
                        try FileManager.default.copyItem(at: file, to: destination)
                    }
                }

                print(String(format: "%@  \"%@\"  %d^3  balance %.4f/%.4f/%.4f  grain %.2f  vignette %.2f"
                                + "  clarity %+.0f  texture %+.0f  dehaze %+.0f",
                             id.padding(toLength: 10, withPad: " ", startingAt: 0), parsed.title,
                             parsed.dimension,
                             calibration["LumiereCalibR"] ?? 1, calibration["LumiereCalibG"] ?? 1,
                             calibration["LumiereCalibB"] ?? 1, preset.grain, preset.vignette,
                             preset.current("Clarity2012"), preset.current("Texture"),
                             preset.current("Dehaze")))
            } catch {
                failed += 1
                print("\(id): FAILED - \(error.localizedDescription)")
            }
        }
        print("\(files.count - failed) of \(files.count) looks baked")
        exit(failed == 0 ? 0 : 1)
    }

    /// The name stored inside the preset, which is the one the picker shows.
    static func title(in xmp: String) -> String? {
        guard let expression = try? NSRegularExpression(
                pattern: #"<crs:Name>\s*<rdf:Alt>\s*<rdf:li[^>]*>([^<]*)"#),
              let match = expression.firstMatch(in: xmp, range: NSRange(xmp.startIndex..., in: xmp)),
              let range = Range(match.range(at: 1), in: xmp)
        else { return nil }
        let name = xmp[range].trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}
