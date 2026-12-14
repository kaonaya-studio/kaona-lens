// Checks ios/Kaona/Account/FramePresets.swift - the import of Kaona Frame's
// presets - away from the app: names that would lead out of the looks' folder,
// invisible characters, sizes, numbers that are not, the manifest, and a
// recipe of the phone's own never taken over. Stubs.swift stands in for the
// app's types. On the Mac, from the repository:
//
//   cd tools/frame_presets_harness && swiftc -swift-version 5 -o /tmp/frame_presets //       main.swift Stubs.swift ../../ios/Kaona/Account/FramePresets.swift && /tmp/frame_presets

import Foundation

var failures = 0
func expect(_ ok: Bool, _ what: String) {
    print(ok ? "ok   " : "FAIL ", what)
    if !ok { failures += 1 }
}

UserDefaults.standard.removeObject(forKey: "kaona.sync.frame")
let known: (String) -> Bool = { ["memoire", "noir"].contains($0) }

func entry(_ id: String, _ name: Any, at: Double = 1000, recipe: [String: Any] = [:], extra: [String: Any] = [:]) -> [String: Any] {
    var r: [String: Any] = ["lookID": "memoire", "intensity": 0.8, "grain": 0.2]
    for (k, v) in recipe { r[k] = v }
    var e: [String: Any] = ["id": id, "name": name, "updatedAt": at, "recipe": r, "deleted": false]
    for (k, v) in extra { e[k] = v }
    return e
}

// Valid, renamed look.
var p = FramePresets.parse(["a": entry("a", "Mémoire 35mm", recipe: ["lookID": "eternal"])], knownLook: known)
expect(p.count == 1 && p[0].recipe.lookID == "memoire" && p[0].recipe.intensity == 0.8, "valid preset, renamed look resolved")

// Names that must be refused.
let badNames: [Any] = ["../../Library/x", "a/b", "a\\b", "..", ".", ".hidden", "\u{202E}evil", "tab\there",
                       String(repeating: "x", count: 121), "", "   ", 42, "line\u{2028}sep"]
for name in badNames {
    let r = FramePresets.parse(["z": entry("z", name)], knownLook: known)
    expect(r.isEmpty, "name refused: \(String(reflecting: name).prefix(30))")
}
expect(FramePresets.parse(["z": entry("z", String(repeating: "x", count: 120))], knownLook: known).count == 1, "120 chars accepted")
expect(FramePresets.parse(["z": entry("z", "  Padded  ")], knownLook: known).first?.name == "Padded", "trimmed")

// Identifiers.
for id in ["../x", "a b", "é", String(repeating: "a", count: 65), ""] {
    expect(FramePresets.parse([entry(id, "N")], knownLook: known).isEmpty, "id refused: \(id.prefix(20))")
}
expect(FramePresets.parse(["other": entry("a", "N")], knownLook: known).isEmpty, "map key different from id refused")
expect(FramePresets.parse([entry("a", "N", at: 0)], knownLook: known).isEmpty, "updatedAt 0 refused")
expect(FramePresets.parse([entry("a", "N").merging(["updatedAt": "1000"]) { $1 }], knownLook: known).isEmpty, "updatedAt string refused")

// Numbers.
p = FramePresets.parse([entry("a", "N", recipe: ["intensity": "1", "grain": true, "halation": 5.0, "blackPoint": -9, "tint": NSNull()])], knownLook: known)
let r = p[0].recipe
expect(r.intensity == 1 && r.grain == 0 && r.halation == 1 && r.blackPoint == -0.4 && r.tint == 0, "numbers: string->default, bool->default, clamped")

// Look.
expect(FramePresets.parse([entry("a", "N", recipe: ["lookID": "zzz"])], knownLook: known)[0].recipe.lookID == nil, "unknown look -> neutral")
expect(FramePresets.parse([entry("a", "N", recipe: ["lookID": "../noir"])], knownLook: known)[0].recipe.lookID == nil, "traversal look -> neutral")

// XMP.
let crs = "<x crs:Exposure2012=\"0\"/>"
expect(FramePresets.parse([entry("a", "N", extra: ["xmpText": crs])], knownLook: known)[0].xmp == crs, "xmp kept")
expect(FramePresets.parse([entry("a", "N", extra: ["xmpText": "<x/>"])], knownLook: known)[0].xmp == nil, "xmp without crs: dropped")
expect(FramePresets.parse([entry("a", "N", extra: ["xmpText": crs + String(repeating: " ", count: 65 * 1024)])], knownLook: known)[0].xmp == nil, "xmp over 64 KB dropped")

// Cap.
var many: [Any] = []
for i in 0..<500 { many.append(entry("p\(i)", "P \(i)")) }
expect(FramePresets.parse(many, knownLook: known).count == 400, "at most 400 entries")

// Not a list or a map.
expect(FramePresets.parse("nope", knownLook: known).isEmpty && FramePresets.parse(nil, knownLook: known).isEmpty, "garbage -> nothing")

// Merging.
var recipes = [Recipe(name: "Mine", lookID: nil, intensity: 1, grain: 0, halation: 0, blackPoint: 0, temperature: 0, tint: 0)]
let v1 = FramePresets.parse([entry("a", "Frame A", at: 1000), entry("b", "Mine", at: 1000)], knownLook: known)
expect(FramePresets.mergeRecipes(v1, into: &recipes, fits: { _ in true }) == 1 && recipes.count == 2, "first merge adds one, own name kept")
expect(FramePresets.mergeRecipes(v1, into: &recipes, fits: { _ in true }) == 0 && recipes.count == 2, "second merge adds nothing")
recipes.removeAll { $0.name == "Frame A" }
expect(FramePresets.mergeRecipes(v1, into: &recipes, fits: { _ in true }) == 0 && recipes.count == 1, "deleted here stays deleted")
let v2 = FramePresets.parse([entry("a", "Frame A2", at: 2000, recipe: ["grain": 0.5])], knownLook: known)
expect(FramePresets.mergeRecipes(v2, into: &recipes, fits: { _ in true }) == 1 && recipes.contains { $0.name == "Frame A2" && $0.grain == 0.5 }, "newer version comes back")
let v3 = FramePresets.parse([entry("a", "Frame A3", at: 3000)], knownLook: known)
_ = FramePresets.mergeRecipes(v3, into: &recipes, fits: { _ in true })
expect(!recipes.contains { $0.name == "Frame A2" } && recipes.contains { $0.name == "Frame A3" }, "renamed version replaces the earlier one")
expect(recipes.contains { $0.name == "Mine" && $0.intensity == 1 }, "own recipe untouched")
let tomb = FramePresets.parse([["id": "c", "updatedAt": 5000.0, "deleted": true]], knownLook: known)
expect(tomb.count == 1 && FramePresets.mergeRecipes(tomb, into: &recipes, fits: { _ in true }) == 0, "tombstone parsed, never added")

// A Frame preset named like one of this phone's recipes never takes it over.
var own = [Recipe(name: "Mine", lookID: nil, intensity: 1, grain: 0, halation: 0, blackPoint: 0, temperature: 0, tint: 0)]
UserDefaults.standard.removeObject(forKey: "kaona.sync.frame")
_ = FramePresets.mergeRecipes(FramePresets.parse([entry("b", "Mine", at: 1000)], knownLook: known), into: &own, fits: { _ in true })
_ = FramePresets.mergeRecipes(FramePresets.parse([entry("b", "Mine", at: 2000)], knownLook: known), into: &own, fits: { _ in true })
expect(own.contains { $0.name == "Mine" && $0.intensity == 1 }, "collision: own recipe survives an update under the same name")
_ = FramePresets.mergeRecipes(FramePresets.parse([entry("b", "Renamed", at: 3000)], knownLook: known), into: &own, fits: { _ in true })
expect(own.contains { $0.name == "Mine" && $0.intensity == 1 } && own.contains { $0.name == "Renamed" }, "collision: own recipe survives a rename")
// The same preset already brought by another phone is claimed, and replaced by its next version.
var same = [Recipe(name: "Shared", lookID: "memoire", intensity: 0.8, grain: 0.2, halation: 0, blackPoint: 0, temperature: 0, tint: 0)]
_ = FramePresets.mergeRecipes(FramePresets.parse([entry("s", "Shared", at: 1000)], knownLook: known), into: &same, fits: { _ in true })
_ = FramePresets.mergeRecipes(FramePresets.parse([entry("s", "Shared 2", at: 2000)], knownLook: known), into: &same, fits: { _ in true })
expect(same.count == 1 && same[0].name == "Shared 2", "same preset from another phone is claimed and replaced")
// Over the account's budget: not added, and tried again later.
var full: [Recipe] = []
expect(FramePresets.mergeRecipes(FramePresets.parse([entry("f", "Full", at: 1000)], knownLook: known), into: &full, fits: { _ in false }) == 0 && full.isEmpty, "over budget: not added")
expect(FramePresets.mergeRecipes(FramePresets.parse([entry("f", "Full", at: 1000)], knownLook: known), into: &full, fits: { _ in true }) == 1, "over budget: added once it fits")

// Looks.
LookCatalog.imported = ["Taken"]
let looks = FramePresets.parse([entry("x", "Frame Look", extra: ["xmpText": crs]),
                                entry("y", "Taken", extra: ["xmpText": crs])], knownLook: known)
let made = FramePresets.importLooks(looks)
expect(made == 1 && LookCatalog.importedFrom.count == 1, "one look made, one not from Frame not overwritten")
let src = LookCatalog.importedFrom.first
expect(src?.lastPathComponent == "Frame Look.xmp" && src!.path.hasPrefix(FileManager.default.temporaryDirectory.path), "temp file inside temp folder")
expect(FramePresets.importLooks(looks) == 0, "not made twice")

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
