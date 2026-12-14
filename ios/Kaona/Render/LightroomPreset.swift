import Foundation

/// A Lightroom preset, read from the XMP Lightroom writes, and turned into a LUT.
///
/// The app's looks are 3D LUTs, so the natural shape for a preset is one too: every
/// colour and tone adjustment Lightroom makes is a function from a colour to a
/// colour, and a LUT is that function sampled. What a LUT cannot hold is anything
/// that depends on a pixel's *neighbours* - clarity, texture, dehaze, sharpening,
/// noise reduction - and those are reported rather than silently dropped. Grain and
/// vignette are not colour either, but this app has its own, so they become part of
/// a recipe instead.
///
/// This is a reconstruction, not Adobe's engine. Lightroom works in a linear,
/// wide-gamut space with scene-adaptive highlight and shadow recovery; here the
/// same sliders act on an already-developed picture, in the gamma-encoded sRGB the
/// rest of this pipeline uses. Curves, HSL, colour grading and saturation carry
/// across closely because they are defined almost entirely by their controls.
/// Highlights and Shadows carry across approximately, because in Lightroom they are
/// local operations and a LUT can only be global.
struct LightroomPreset {

    let name: String
    private var numbers: [String: Double]
    private let strings: [String: String]
    /// A point on a tone curve, in Lightroom's own 0-255 units.
    struct Point: Equatable, Hashable, Codable {
        var x: Double
        var y: Double
    }

    /// The channels a point curve can apply to, in the order Lightroom lists them.
    static let curveChannels = ["Master", "Red", "Green", "Blue"]

    /// Lightroom's eight HSL bands, in its own order.
    static let colourBands = ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"]

    /// Point curves, keyed Master / Red / Green / Blue.
    private var curves: [String: [Point]]

    enum ParseError: LocalizedError {
        case notAPreset
        var errorDescription: String? { String(localized: "This file does not contain Lightroom settings.") }
    }

    /// A preset that changes nothing - every setting at zero, every curve straight.
    ///
    /// What the editor adjusts when the photograph has no preset, or has one of
    /// this app's own looks. The same sliders, curves and colour bands then work on
    /// any picture, not only on imported presets.
    static let identity = LightroomPreset(name: "Neutral")

    private init(name: String) {
        self.name = name
        self.numbers = [:]
        self.strings = [:]
        self.curves = [:]
    }

    init(xmp: String, name: String) throws {
        guard xmp.contains("crs:") else { throw ParseError.notAPreset }
        self.name = name

        // The first occurrence of each key. Lightroom writes every setting twice -
        // once as the file's own settings and again inside the preset definition -
        // with the same values; the first is also the only one outside a nested
        // profile block, where a different `crs:Name` would otherwise be picked up.
        var numbers: [String: Double] = [:]
        var strings: [String: String] = [:]
        let attribute = try NSRegularExpression(pattern: #"crs:([A-Za-z0-9]+)="([^"]*)""#)
        let range = NSRange(xmp.startIndex..., in: xmp)
        for match in attribute.matches(in: xmp, range: range) {
            guard let keyRange = Range(match.range(at: 1), in: xmp),
                  let valueRange = Range(match.range(at: 2), in: xmp)
            else { continue }
            let key = String(xmp[keyRange])
            let raw = String(xmp[valueRange])
            if strings[key] == nil { strings[key] = raw }
            if numbers[key] == nil,
               let value = Double(raw.replacingOccurrences(of: "+", with: "")) {
                numbers[key] = value
            }
        }
        self.numbers = numbers
        self.strings = strings

        var curves: [String: [(Double, Double)]] = [:]
        for (key, element) in [("Master", "ToneCurvePV2012"), ("Red", "ToneCurvePV2012Red"),
                               ("Green", "ToneCurvePV2012Green"), ("Blue", "ToneCurvePV2012Blue")] {
            let pattern = "<crs:\(element)>\\s*<rdf:Seq>(.*?)</rdf:Seq>"
            let expression = try NSRegularExpression(pattern: pattern,
                                                     options: [.dotMatchesLineSeparators])
            guard let match = expression.firstMatch(in: xmp, range: range),
                  let body = Range(match.range(at: 1), in: xmp)
            else { continue }
            let item = try NSRegularExpression(pattern: #"<rdf:li>\s*([0-9.]+)\s*,\s*([0-9.]+)\s*</rdf:li>"#)
            let text = String(xmp[body])
            var points: [(Double, Double)] = []
            for point in item.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let xr = Range(point.range(at: 1), in: text),
                      let yr = Range(point.range(at: 2), in: text),
                      let x = Double(text[xr]), let y = Double(text[yr])
                else { continue }
                points.append((x, y))
            }
            if points.count >= 2 { curves[key] = points.sorted { $0.0 < $1.0 } }
        }
        self.curves = curves.mapValues { $0.map { Point(x: $0.0, y: $0.1) } }
    }

    private func value(_ key: String) -> Double { numbers[key] ?? 0 }

    // MARK: - Editing

    /// The settings the editor offers, in Lightroom's own units.
    ///
    /// Lightroom's Basic panel, which is what most presets are built around and
    /// what people reach for when a preset is nearly right. Exposure is here under
    /// its own key because the preset's own exposure is ignored on import - it
    /// corrects the photograph the preset was made on - but nudging brightness on
    /// this one is a fair thing to want.
    static let editable: [(key: String, label: String, range: ClosedRange<Double>)] = [
        ("LumiereExposure", "Exposure", -2...2),
        ("Contrast2012", "Contrast", -100...100),
        ("Highlights2012", "Highlights", -100...100),
        ("Shadows2012", "Shadows", -100...100),
        ("Whites2012", "Whites", -100...100),
        ("Blacks2012", "Blacks", -100...100),
        ("Vibrance", "Vibrance", -100...100),
        ("Saturation", "Saturation", -100...100),
        // Not colour, so not in the LUT: applied by the pipeline around it.
        ("Clarity2012", "Clarity", -100...100),
        ("Texture", "Texture", -100...100),
        ("Dehaze", "Dehaze", -100...100),
    ]

    /// A setting's value as the preset has it.
    func current(_ key: String) -> Double { value(key) }

    /// This preset with some settings changed. The originals are untouched, so the
    /// editor can always return to the preset as it was.
    func adjusted(_ overrides: [String: Double],
                  curves curveOverrides: [String: [Point]] = [:]) -> LightroomPreset {
        var copy = self
        for (key, value) in overrides { copy.numbers[key] = value }
        for (channel, points) in curveOverrides {
            // A straight line is no curve at all; storing it would only cost time.
            if points == LightroomPreset.straight { copy.curves[channel] = nil }
            else { copy.curves[channel] = points.sorted { $0.x < $1.x } }
        }
        return copy
    }

    static let straight = [Point(x: 0, y: 0), Point(x: 255, y: 255)]

    /// A channel's curve as the preset has it, or a straight line.
    func curvePoints(_ channel: String) -> [Point] {
        curves[channel] ?? LightroomPreset.straight
    }

    /// The whole function sampled into a LUT in memory, for the editor.
    ///
    /// Written straight to Float32 rather than through `.cube` text, and spread
    /// across cores by blue slice: the editor re-bakes on every slider movement,
    /// and formatting then re-parsing thirty-six thousand lines of text each time
    /// would be most of the wait.
    func lut(dimension: Int, after base: CubeLUT? = nil) -> CubeLUT {
        let n = dimension
        let step = 1 / Double(n - 1)
        var values = [Float](repeating: 1, count: n * n * n * 4)
        values.withUnsafeMutableBufferPointer { buffer in
            let out = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: n) { bi in
                for gi in 0..<n {
                    for ri in 0..<n {
                        var colour = (Double(ri) * step, Double(gi) * step, Double(bi) * step)
                        // A look that is a LUT of its own - one of this app's - goes
                        // first, and the adjustments are laid over it: editing on top
                        // of a look rather than instead of it.
                        if let base { colour = base.sample(colour) }
                        let (r, g, b) = apply(colour)
                        let i = ((bi * n + gi) * n + ri) * 4
                        out[i] = Float(r)
                        out[i + 1] = Float(g)
                        out[i + 2] = Float(b)
                    }
                }
            }
        }
        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        return CubeLUT(title: name, dimension: n, data: data)
    }

    // MARK: - What does not fit in a LUT

    /// Grain, on this app's own 0-1 scale.
    var grain: Double { min(1, max(0, value("GrainAmount") / 100)) }

    /// Vignette, on this app's scale: positive darkens. Lightroom's negative
    /// amount is the darkening one.
    var vignette: Double { min(1, max(0, -value("PostCropVignetteAmount") / 100)) }

    /// Settings this preset uses that cannot be carried, for telling the
    /// photographer what was left behind rather than letting them discover it.
    var unsupported: [String] {
        // Clarity, texture and dehaze are applied by the pipeline now. Sharpening
        // and noise reduction belong to the raw development, which this app does
        // its own way.
        []
    }

    // MARK: - The colour function

    /// Everything the preset does to one colour, in gamma-encoded sRGB, 0-1.
    ///
    /// In Lightroom's order: the basic tone sliders, the parametric curve, the
    /// point curves, HSL, global saturation, and colour grading last.
    func apply(_ input: (Double, Double, Double)) -> (Double, Double, Double) {
        // Exposure and white balance are deliberately not applied.
        //
        // In a preset they are almost always corrections for the photograph it was
        // made on rather than part of the look: Preset 15 carries +2.95 stops of
        // exposure and 6400 K against a 5150 K original - it was built to rescue a
        // dark, cool picture, and applied to one this camera has already exposed
        // and balanced it burns the frame out and turns wood violet. The camera
        // does both of those jobs itself; the preset keeps the ones it is for.
        var r = input.0, g = input.1, b = input.2

        // The editor's own exposure, never the preset's: in stops, in linear light,
        // where a stop is a doubling.
        let exposure = value("LumiereExposure") + value("LumiereCalibExposure")
        if exposure != 0 {
            let gain = pow(2, exposure)
            r = gamma(linear(r) * gain)
            g = gamma(linear(g) * gain)
            b = gamma(linear(b) * gain)
        }

        // Basic tone, on lightness: the new lightness, with the colour's
        // difference from grey carried along. Scaled with the tone where the tone
        // falls; where it rises, scaled by a quarter at most.
        //
        // It was scaled by the full ratio, as a multiplication of all three
        // channels. A preset lifting its blacks raises a near-black pixel four or
        // five times, and its faint tint went up with it: the shadows of a bush
        // came out as patches of electric blue. Lifting blacks in Lightroom fades
        // them - more light, not more colour.
        let before = lightness(r, g, b)
        let after = basicTone(before)
        if before > 1e-5 {
            let chroma = min(after / before, 1.25)
            r = after + (r - before) * chroma
            g = after + (g - before) * chroma
            b = after + (b - before) * chroma
        } else {
            r = after; g = after; b = after
        }

        // The parametric curve, then the point curves: both are tone curves, and
        // Lightroom applies them to each channel.
        r = parametric(r); g = parametric(g); b = parametric(b)
        if let master = curves["Master"] {
            r = curve(master, r); g = curve(master, g); b = curve(master, b)
        }
        if let red = curves["Red"] { r = curve(red, r) }
        if let green = curves["Green"] { g = curve(green, g) }
        if let blue = curves["Blue"] { b = curve(blue, b) }

        (r, g, b) = hsl(clamp(r), clamp(g), clamp(b))
        (r, g, b) = saturation(r, g, b)
        (r, g, b) = colourGrade(r, g, b)
        // The calibration's balance, last: see `calibration()`.
        if let red = numbers["LumiereCalibR"], let green = numbers["LumiereCalibG"],
           let blue = numbers["LumiereCalibB"] {
            r *= red; g *= green; b *= blue
        }
        return (clamp(r), clamp(g), clamp(b))
    }

    /// The whole function sampled on a cube, as `.cube` text.
    ///
    /// Red varies fastest, which is what the `.cube` format specifies and what
    /// `CubeLUT` reads.
    func cube(dimension: Int = 33) -> String {
        var lines = ["TITLE \"\(name)\"", "LUT_3D_SIZE \(dimension)",
                     "DOMAIN_MIN 0 0 0", "DOMAIN_MAX 1 1 1"]
        lines.reserveCapacity(dimension * dimension * dimension + 4)
        let step = 1 / Double(dimension - 1)
        for bi in 0..<dimension {
            for gi in 0..<dimension {
                for ri in 0..<dimension {
                    let (r, g, b) = apply((Double(ri) * step, Double(gi) * step, Double(bi) * step))
                    lines.append(String(format: "%.6f %.6f %.6f", r, g, b))
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - The stages

    /// Contrast, Highlights, Shadows, Whites, Blacks, each as a smooth push that
    /// leaves pure black and pure white where they are unless it is the Blacks or
    /// Whites slider itself.
    private func basicTone(_ l: Double) -> Double {
        let contrast = value("Contrast2012") / 100
        let highlights = value("Highlights2012") / 100
        let shadows = value("Shadows2012") / 100
        let whites = value("Whites2012") / 100
        let blacks = value("Blacks2012") / 100

        var y = l
        y += contrast * 0.5 * (l - 0.5) * 4 * l * (1 - l)
        y += shadows * 0.25 * 4 * l * pow(1 - l, 2) * 1.7
        y += highlights * 0.25 * 4 * pow(l, 2) * (1 - l) * 1.7
        y += whites * 0.12 * pow(l, 3)
        y += blacks * 0.12 * pow(1 - l, 3)
        return clamp(y)
    }

    /// Lightroom's parametric curve: four zones divided at the three split points,
    /// each lifted or lowered by its slider, blending smoothly into its neighbours.
    private func parametric(_ x: Double) -> Double {
        let s1 = (numbers["ParametricShadowSplit"] ?? 25) / 100
        let s2 = (numbers["ParametricMidtoneSplit"] ?? 50) / 100
        let s3 = (numbers["ParametricHighlightSplit"] ?? 75) / 100
        let zones: [(centre: Double, width: Double, amount: Double)] = [
            (s1 / 2, s1, value("ParametricShadows")),
            ((s1 + s2) / 2, s2 - s1, value("ParametricDarks")),
            ((s2 + s3) / 2, s3 - s2, value("ParametricLights")),
            ((s3 + 1) / 2, 1 - s3, value("ParametricHighlights")),
        ]
        var y = x
        for zone in zones where zone.amount != 0 {
            let reach = max(zone.width, 0.1) * 1.5
            let distance = abs(x - zone.centre) / reach
            guard distance < 1 else { continue }
            let bump = 0.5 * (1 + cos(.pi * distance))
            y += zone.amount / 100 * 0.12 * bump * 4 * x * (1 - x)
        }
        return clamp(y)
    }

    /// A point curve, through Lightroom's points, as a monotone cubic.
    ///
    /// Monotone rather than a plain spline because a plain spline overshoots
    /// between close points, and on a tone curve an overshoot is a band where
    /// brighter input comes out darker.
    private func curve(_ points: [Point], _ value: Double) -> Double {
        LightroomPreset.evaluate(points, at: value)
    }

    /// Where a curve through these points sends a value, both 0-1.
    static func evaluate(_ points: [Point], at value: Double) -> Double {
        func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
        let xs = points.map { $0.x / 255 }
        let ys = points.map { $0.y / 255 }
        let x = clamp(value)
        if x <= xs[0] { return ys[0] }
        if x >= xs[xs.count - 1] { return ys[ys.count - 1] }

        let n = xs.count
        var slopes = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            slopes[i] = (ys[i + 1] - ys[i]) / max(xs[i + 1] - xs[i], 1e-9)
        }
        var tangents = [Double](repeating: 0, count: n)
        tangents[0] = slopes[0]
        tangents[n - 1] = slopes[n - 2]
        for i in 1..<(n - 1) {
            tangents[i] = slopes[i - 1] * slopes[i] <= 0 ? 0 : (slopes[i - 1] + slopes[i]) / 2
        }
        // Fritsch-Carlson: rein in tangents that would let the curve overshoot.
        for i in 0..<(n - 1) where slopes[i] != 0 {
            let a = tangents[i] / slopes[i], b = tangents[i + 1] / slopes[i]
            let s = a * a + b * b
            if s > 9 {
                let t = 3 / s.squareRoot()
                tangents[i] = t * a * slopes[i]
                tangents[i + 1] = t * b * slopes[i]
            }
        }

        var i = 0
        while i < n - 2 && x > xs[i + 1] { i += 1 }
        let h = xs[i + 1] - xs[i]
        let t = (x - xs[i]) / h
        let t2 = t * t, t3 = t2 * t
        return clamp((2 * t3 - 3 * t2 + 1) * ys[i] + (t3 - 2 * t2 + t) * h * tangents[i]
                     + (-2 * t3 + 3 * t2) * ys[i + 1] + (t3 - t2) * h * tangents[i + 1])
    }

    /// Hue, saturation and luminance per colour band.
    ///
    /// Lightroom's eight bands centred where its own sliders are, each colour
    /// belonging to the two bands either side of it in proportion to how close it
    /// is - so the adjustments blend across the wheel instead of stepping.
    private func hsl(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let bands: [(centre: Double, name: String)] = [
            (0, "Red"), (30, "Orange"), (60, "Yellow"), (120, "Green"),
            (180, "Aqua"), (240, "Blue"), (270, "Purple"), (300, "Magenta"),
        ]
        var (h, s, l) = toHSL(r, g, b)
        guard s > 1e-4 else { return (r, g, b) }

        var hueShift = 0.0, saturation = 0.0, luminance = 0.0
        for index in bands.indices {
            let here = bands[index].centre
            let next = index + 1 < bands.count ? bands[index + 1].centre : 360
            let previous = index > 0 ? bands[index - 1].centre : bands[bands.count - 1].centre - 360
            var d = h - here
            if d > 180 { d -= 360 }
            if d < -180 { d += 360 }
            let span = d >= 0 ? next - here : here - previous
            let weight = max(0, 1 - abs(d) / span)
            guard weight > 0 else { continue }
            let name = bands[index].name
            hueShift += weight * value("HueAdjustment" + name) / 100 * 30
            saturation += weight * value("SaturationAdjustment" + name) / 100
            luminance += weight * value("LuminanceAdjustment" + name) / 100
        }

        h = (h + hueShift).truncatingRemainder(dividingBy: 360)
        if h < 0 { h += 360 }
        s = clamp(s * (1 + saturation))
        // Luminance moves coloured things, not greys: scaled by how saturated the
        // colour is, the way Lightroom leaves neutral tones alone.
        l = clamp(l + luminance * 0.3 * s * min(l, 1 - l) * 2)
        return fromHSL(h, s, l)
    }

    private func saturation(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        var (h, s, l) = toHSL(r, g, b)
        s *= 1 + value("Saturation") / 100
        // Vibrance favours what is not yet saturated, which is why it is gentler
        // on skin and on already vivid colour than Saturation is.
        s *= 1 + value("Vibrance") / 100 * (1 - s) * 0.8
        return fromHSL(h, clamp(s), l)
    }

    /// Colour grading: a tint for shadows, midtones and highlights, and one for
    /// everything, each with its own lift.
    ///
    /// Since Lightroom 10 the shadow and highlight wheels are stored in the old
    /// Split Toning fields, which is why they are read from there.
    private func colourGrade(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let l = lightness(r, g, b)
        let balance = value("SplitToningBalance") / 100
        let blending = (numbers["ColorGradeBlending"] ?? 50) / 100
        // Balance moves the crossover between shadows and highlights; blending
        // widens how far each range reaches into the others.
        let shifted = pow(l, pow(2, balance))
        let sharpness = 1 + (1 - blending) * 3
        let shadowMask = pow(1 - shifted, sharpness)
        let highlightMask = pow(shifted, sharpness)
        let midtoneMask = max(0, 1 - shadowMask - highlightMask)

        var out = (r, g, b)
        func tint(_ hue: Double, _ amount: Double, _ lift: Double, _ mask: Double) {
            guard mask > 0, amount != 0 || lift != 0 else { return }
            let colour = fromHSL(hue, 1, 0.5)
            let grey = lightness(colour.0, colour.1, colour.2)
            let strength = amount / 100 * 0.22 * mask
            out.0 += (colour.0 - grey) * strength + lift / 100 * 0.15 * mask
            out.1 += (colour.1 - grey) * strength + lift / 100 * 0.15 * mask
            out.2 += (colour.2 - grey) * strength + lift / 100 * 0.15 * mask
        }
        tint(value("SplitToningShadowHue"), value("SplitToningShadowSaturation"),
             value("ColorGradeShadowLum"), shadowMask)
        tint(value("ColorGradeMidtoneHue"), value("ColorGradeMidtoneSat"),
             value("ColorGradeMidtoneLum"), midtoneMask)
        tint(value("SplitToningHighlightHue"), value("SplitToningHighlightSaturation"),
             value("ColorGradeHighlightLum"), highlightMask)
        tint(value("ColorGradeGlobalHue"), value("ColorGradeGlobalSat"),
             value("ColorGradeGlobalLum"), 1)
        return out
    }

    // MARK: - Colour arithmetic

    private func clamp(_ x: Double) -> Double { min(1, max(0, x)) }

    private func linear(_ x: Double) -> Double {
        x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }

    private func gamma(_ x: Double) -> Double {
        let c = max(0, x)
        return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }

    private func lightness(_ r: Double, _ g: Double, _ b: Double) -> Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    private func toHSL(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let maxC = max(r, g, b), minC = min(r, g, b)
        let l = (maxC + minC) / 2
        let d = maxC - minC
        guard d > 1e-9 else { return (0, 0, l) }
        let s = l > 0.5 ? d / (2 - maxC - minC) : d / (maxC + minC)
        var h: Double
        if maxC == r { h = (g - b) / d + (g < b ? 6 : 0) }
        else if maxC == g { h = (b - r) / d + 2 }
        else { h = (r - g) / d + 4 }
        h *= 60
        return (h, s, l)
    }

    private func fromHSL(_ h: Double, _ s: Double, _ l: Double) -> (Double, Double, Double) {
        guard s > 1e-9 else { return (l, l, l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func channel(_ t0: Double) -> Double {
            var t = t0
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        let hue = h / 360
        return (channel(hue + 1.0 / 3), channel(hue), channel(hue - 1.0 / 3))
    }
}

// MARK: - Writing

extension LightroomPreset {

    /// This preset as an XMP that Lightroom imports as a preset, and that this
    /// app reads back as it reads any other.
    ///
    /// Every setting the preset carries is written, not only the ones the editor
    /// shows, so a preset that came from Lightroom goes back with nothing missing.
    /// Exposure is written twice: as Lightroom's own, which Lightroom applies, and
    /// under this app's key, because this app ignores a preset's exposure on
    /// import - it was set for the photograph the preset was made on - but keeps
    /// one the photographer chose here. Grain and vignette come from the editor's
    /// Finish tab, which is where this app keeps them.
    func xmp(named title: String, grain: Double, vignette: Double) -> String {
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        func format(_ key: String, _ value: Double) -> String {
            if key.contains("Exposure") { return String(format: "%+.2f", value) }
            if value == value.rounded() {
                return value == 0 ? "0" : String(format: "%+.0f", value)
            }
            return String(format: "%.3f", value)
        }

        var numbers = self.numbers
        let exposure = numbers["LumiereExposure"] ?? 0
        numbers["Exposure2012"] = exposure
        numbers["GrainAmount"] = (grain * 100).rounded()
        numbers["PostCropVignetteAmount"] = (-vignette * 100).rounded()

        // Written once each, below, in their own form. Lightroom's XML parser
        // rejects a file that names an attribute twice.
        let header: Set<String> = [
            "Name", "UUID", "PresetType", "Version", "ProcessVersion", "HasSettings",
            "SupportsAmount", "SupportsColor", "SupportsMonochrome",
            "SupportsHighDynamicRange", "SupportsNormalDynamicRange",
            "SupportsSceneReferred", "SupportsOutputReferred", "ToneCurveName2012",
        ]
        var attributes: [(String, String)] = []
        for key in numbers.keys.sorted() where !header.contains(key) {
            attributes.append((key, format(key, numbers[key] ?? 0)))
        }
        // Text settings - profile names and the like - kept as they were.
        for key in strings.keys.sorted() where numbers[key] == nil && !header.contains(key) {
            attributes.append((key, escape(strings[key] ?? "")))
        }
        let uuid = UUID().uuidString.replacingOccurrences(of: "-", with: "")

        var lines: [String] = []
        lines.append("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\" x:xmptk=\"Kaona\">")
        lines.append(" <rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">")
        lines.append("  <rdf:Description rdf:about=\"\"")
        lines.append("    xmlns:crs=\"http://ns.adobe.com/camera-raw-settings/1.0/\"")
        lines.append("   crs:PresetType=\"Normal\"")
        lines.append("   crs:UUID=\"\(uuid)\"")
        lines.append("   crs:SupportsAmount=\"False\"")
        lines.append("   crs:SupportsColor=\"True\"")
        lines.append("   crs:SupportsMonochrome=\"True\"")
        lines.append("   crs:SupportsHighDynamicRange=\"True\"")
        lines.append("   crs:SupportsNormalDynamicRange=\"True\"")
        lines.append("   crs:SupportsSceneReferred=\"True\"")
        lines.append("   crs:SupportsOutputReferred=\"True\"")
        lines.append("   crs:Version=\"15.0\"")
        lines.append("   crs:ProcessVersion=\"11.0\"")
        lines.append("   crs:HasSettings=\"True\"")
        if !curves.isEmpty {
            lines.append("   crs:ToneCurveName2012=\"Custom\"")
        }
        for (key, value) in attributes {
            lines.append("   crs:\(key)=\"\(value)\"")
        }
        lines[lines.count - 1] += ">"
        lines.append("   <crs:Name>")
        lines.append("    <rdf:Alt>")
        lines.append("     <rdf:li xml:lang=\"x-default\">\(escape(title))</rdf:li>")
        lines.append("    </rdf:Alt>")
        lines.append("   </crs:Name>")
        for (channel, element) in [("Master", "ToneCurvePV2012"), ("Red", "ToneCurvePV2012Red"),
                                   ("Green", "ToneCurvePV2012Green"),
                                   ("Blue", "ToneCurvePV2012Blue")] {
            let points = curves[channel] ?? LightroomPreset.straight
            lines.append("   <crs:\(element)>")
            lines.append("    <rdf:Seq>")
            for point in points {
                lines.append("     <rdf:li>\(Int(point.x.rounded())), \(Int(point.y.rounded()))</rdf:li>")
            }
            lines.append("    </rdf:Seq>")
            lines.append("   </crs:\(element)>")
        }
        lines.append("  </rdf:Description>")
        lines.append(" </rdf:RDF>")
        lines.append("</x:xmpmeta>")
        return lines.joined(separator: "\n") + "\n"
    }
}

// MARK: - Calibration

extension LightroomPreset {

    /// What it takes to keep this preset from drifting on photographs other than
    /// the one it was made on.
    ///
    /// Measured on what the preset does to grey, from shadow to highlight. A look
    /// may tint grey on purpose - warm highlights, cool shadows - and that is kept:
    /// only an overall cast stronger than a hint is reduced, by half, which is
    /// where the purple that some presets gave this app's photographs came from.
    /// Half: the preset keeps its character, and loses its accident.
    func calibration() -> [String: Double] {
        var bare = self
        for key in ["LumiereCalibR", "LumiereCalibG", "LumiereCalibB", "LumiereCalibExposure"] {
            bare.numbers[key] = nil
        }
        func luma(_ c: (Double, Double, Double)) -> Double {
            0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2
        }
        func clamp(_ x: Double, _ low: Double, _ high: Double) -> Double { min(high, max(low, x)) }

        var cast = (0.0, 0.0, 0.0)
        var brightness = 0.0
        let ramp = [0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8]
        for value in ramp {
            let out = bare.apply((value, value, value))
            let y = luma(out)
            cast.0 += out.0 - y
            cast.1 += out.1 - y
            cast.2 += out.2 - y
            brightness += y
        }
        let n = Double(ramp.count)
        cast = (cast.0 / n, cast.1 / n, cast.2 / n)
        brightness /= n

        var gains = (1.0, 1.0, 1.0)
        let strength = max(abs(cast.0), abs(cast.1), abs(cast.2))
        if strength > 0.02, brightness > 0.05 {
            gains = (clamp(1 - 0.5 * cast.0 / brightness, 0.9, 1.1),
                     clamp(1 - 0.5 * cast.1 / brightness, 0.9, 1.1),
                     clamp(1 - 0.5 * cast.2 / brightness, 0.9, 1.1))
        }

        // Brightness is left as the preset has it. Tried: bringing a bright,
        // airy preset half way back to mid-grey took its character away, and
        // pushed more of the picture into the deep shadows some presets tint
        // hard, which came out as specks of saturated blue. Differences between
        // photographs are the adaptive base's job, before the preset; how bright
        // the preset makes them is the preset's.
        return ["LumiereCalibR": gains.0, "LumiereCalibG": gains.1, "LumiereCalibB": gains.2,
                "LumiereCalibExposure": 0,
                "LumiereCalibrated": Double(LightroomPreset.engineVersion)]
    }

    /// Raised whenever the way presets are rendered changes, so presets
    /// calibrated and baked before are done again. 2: shadows lifted by a preset
    /// fade instead of gaining colour.
    static let engineVersion = 2

    /// Whether this preset was calibrated, and baked, by the current engine.
    var isCurrent: Bool { value("LumiereCalibrated") >= Double(LightroomPreset.engineVersion) }

    /// The XMP without any calibration this app wrote into it before.
    static func uncalibrated(_ xmp: String) -> String {
        xmp.replacingOccurrences(of: #" crs:Lumiere(CalibR|CalibG|CalibB|CalibExposure|Calibrated)="[^"]*""#,
                                 with: "", options: .regularExpression)
    }

    /// The preset's XMP with a calibration written into it - as attributes of its
    /// description, where this app reads them back, Lightroom ignores them, and
    /// exporting the preset carries them along.
    static func calibrated(_ xmp: String, with calibration: [String: Double]) -> String {
        guard let range = xmp.range(of: "<rdf:Description") else { return xmp }
        let attributes = calibration.keys.sorted().map { key in
            String(format: " crs:%@=\"%.4f\"", key, calibration[key] ?? 0)
        }.joined()
        var text = xmp
        text.insert(contentsOf: attributes, at: range.upperBound)
        return text
    }
}

