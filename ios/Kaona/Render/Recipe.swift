import Foundation

/// A named rendering: everything that decides how a frame looks, and nothing that
/// decides what is in it.
///
/// Framing, resolution and capture format are deliberately absent. They are
/// composition and output decisions, and folding them in would make recalling a
/// recipe destructive - you would reach for a colour treatment and have your
/// aspect ratio changed underneath you.
///
/// Exposure compensation is absent for the same reason twice over: it belongs to
/// the scene in front of you, not to the treatment, and it is already a physical
/// setting on the sensor rather than a step in the render.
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
    /// Added after the first recipes were written, so it decodes as zero for any
    /// that predate it rather than making the whole file unreadable.
    var vignette: Float = 0
    var bokeh: Float = 0
    var lensCharacter: Float = 0
    /// The adaptive base the photograph was made with, if any.
    var adaptive: AdaptiveCorrection? = nil
}

extension Recipe {
    /// Rebuilds render settings from a stored recipe.
    ///
    /// `cropsToAspect` is false and `bokeh` is zero on purpose: both were already
    /// applied to the frame this will be re-rendered from. Cropping a cropped image
    /// would eat it a second time, and defocus needs a depth map that no longer
    /// exists once the shutter has closed.
    func settings(resolving looks: [Look]) -> RenderPipeline.Settings {
        let id = LookCatalog.currentID(lookID)
        var settings = RenderPipeline.Settings(look: looks.first { $0.id == id },
                                intensity: intensity,
                                grain: grain,
                                halation: halation,
                                blackPoint: blackPoint,
                                aspect: .fourThree,
                                cropsToAspect: false,
                                temperature: temperature,
                                tint: tint,
                                vignette: vignette,
                                bokeh: 0,
                                lensCharacter: lensCharacter)
        settings.takeDetail(from: settings.look)
        settings.adaptive = adaptive
        return settings
    }

    /// One line for the history strip.
    ///
    /// Only the settings actually doing something are listed. A full dump reading
    /// "grain 0, halation 0, vignette 0" buries the two values that made the
    /// photograph among nine that did nothing.
    func summary(lookName: String?) -> String {
        var parts: [String] = [lookName ?? String(localized: "Neutral")]
        if lookID != nil { parts.append("\(Int(intensity * 100))%") }
        if grain > 0.005 { parts.append(String(localized: "grain \(Int(grain * 100))")) }
        if halation > 0.005 { parts.append(String(localized: "halation \(Int(halation * 100))")) }
        if bokeh > 0.005 { parts.append(String(format: "f/%.1f", 22 - bokeh * 20.6)) }
        if lensCharacter > 0.005 { parts.append(String(localized: "lens \(Int(lensCharacter * 100))")) }
        if vignette > 0.005 { parts.append(String(localized: "vignette \(Int(vignette * 100))")) }
        if abs(blackPoint) > 0.005 { parts.append(String(localized: "black \(String(format: "%+.0f", blackPoint * 100))")) }
        if abs(temperature) > 0.005 { parts.append(String(localized: "temp \(String(format: "%+.0f", temperature * 100))")) }
        if abs(tint) > 0.005 { parts.append(String(localized: "tint \(String(format: "%+.0f", tint * 100))")) }
        return parts.joined(separator: " · ")
    }
}

/// Recipes on disk as readable JSON.
///
/// A file rather than `UserDefaults`: recipes are the one thing here a person
/// might want to copy off the phone, hand to someone else, or keep when the app is
/// reinstalled. A defaults key is invisible; a JSON file can be pulled out through
/// Files and read.
enum RecipeStore {

    static var url: URL {
        let documents = FileManager.default.urls(for: .documentDirectory,
                                                 in: .userDomainMask)[0]
        return documents.appendingPathComponent("recipes.json")
    }

    static func load() -> [Recipe] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        do {
            // Looks renamed since a recipe was saved are found under their new name.
            return try JSONDecoder().decode([Recipe].self, from: data).map { recipe in
                var current = recipe
                current.lookID = LookCatalog.currentID(recipe.lookID)
                return current
            }
        } catch {
            Diagnostics.log("recipes unreadable: \(error.localizedDescription)")
            return []
        }
    }

    static func save(_ recipes: [Recipe]) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(recipes).write(to: url, options: .atomic)
        } catch {
            Diagnostics.log("recipes could not be written: \(error.localizedDescription)")
        }
    }
}
