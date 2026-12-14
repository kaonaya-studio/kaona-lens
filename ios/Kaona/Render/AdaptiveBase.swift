import CoreImage
import Foundation

/// How one photograph is brought to a common starting point before a preset.
///
/// Per channel, in the gamma-encoded space the pipeline works in: a gain that
/// carries both the exposure correction and the white balance, then a levels
/// stretch from `black` to `white`. Small on purpose - it corrects what would
/// throw a preset off, not the photograph's character.
struct AdaptiveCorrection: Codable, Equatable {
    var red: Float = 1
    var green: Float = 1
    var blue: Float = 1
    var black: Float = 0
    var white: Float = 1

    var isIdentity: Bool {
        abs(red - 1) < 0.002 && abs(green - 1) < 0.002 && abs(blue - 1) < 0.002
            && black < 0.002 && white > 0.998
    }

    /// Part of the way towards another correction - for the viewfinder, which
    /// follows the scene smoothly instead of jumping with every frame.
    func moved(toward target: AdaptiveCorrection, by amount: Float) -> AdaptiveCorrection {
        func mix(_ a: Float, _ b: Float) -> Float { a + (b - a) * amount }
        return AdaptiveCorrection(red: mix(red, target.red), green: mix(green, target.green),
                                  blue: mix(blue, target.blue), black: mix(black, target.black),
                                  white: mix(white, target.white))
    }

    var summary: String {
        String(format: "gain %.3f/%.3f/%.3f levels %.3f-%.3f", red, green, blue, black, white)
    }
}

/// The adaptive base: why a preset looks right on one photograph and wrong on
/// the next, and what is done about it.
///
/// A Lightroom preset is a set of moves made on one particular photograph - its
/// exposure, its light, its contrast. Applied to a darker, warmer or flatter
/// picture, the same moves land somewhere else: the preset that was golden on a
/// sunny afternoon goes muddy indoors and purple under LEDs. Lightroom leaves
/// that to the photographer, who corrects the base first and then applies the
/// preset.
///
/// This does that first step automatically, for every photograph and every
/// viewfinder frame: the middle tones are brought towards a common brightness,
/// a colour cast is taken out of what should be grey, and the black and white
/// points are set. The preset then always starts from the same kind of base,
/// which is what makes it give the same kind of result.
enum AdaptiveBase {

    struct Stats {
        var p01 = 0.0, p50 = 0.46, p99 = 1.0
        var neutralShare = 0.0
        var neutral = (r: 0.5, g: 0.5, b: 0.5)
    }

    /// The tones and the neutral colour of an image, from a 64-pixel copy.
    static func measure(_ image: CIImage, context: CIContext) -> Stats? {
        let extent = image.extent
        guard extent.width > 1, extent.height > 1, !extent.isInfinite else { return nil }
        let side = 64
        let scale = CGFloat(side) / max(extent.width, extent.height)
        let small = image
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let width = max(1, Int(extent.width * scale)), height = max(1, Int(extent.height * scale))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            context.render(small, toBitmap: buffer.baseAddress!, rowBytes: width * 4,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           format: .RGBA8, colorSpace: RenderPipeline.workingColorSpace)
        }

        var lightness: [Double] = []
        lightness.reserveCapacity(width * height)
        var count = 0
        var sum = (r: 0.0, g: 0.0, b: 0.0)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
            lightness.append(l)
            let high = max(r, g, b), low = min(r, g, b)
            let saturation = high > 1e-6 ? (high - low) / high : 0
            // What should be grey: colourless, and neither black nor clipped.
            if saturation < 0.15, l > 0.2, l < 0.92 {
                count += 1
                sum.r += r; sum.g += g; sum.b += b
            }
        }
        guard !lightness.isEmpty else { return nil }
        lightness.sort()
        func percentile(_ q: Double) -> Double { lightness[Int(q * Double(lightness.count - 1))] }
        var stats = Stats()
        stats.p01 = percentile(0.01)
        stats.p50 = percentile(0.50)
        stats.p99 = percentile(0.99)
        stats.neutralShare = Double(count) / Double(lightness.count)
        if count > 0 {
            stats.neutral = (sum.r / Double(count), sum.g / Double(count), sum.b / Double(count))
        }
        return stats
    }

    /// The correction those numbers call for.
    static func correction(for stats: Stats) -> AdaptiveCorrection {
        func linear(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        func clamp(_ x: Double, _ low: Double, _ high: Double) -> Double { min(high, max(low, x)) }

        // The middle towards a common brightness - most of the way, not all of it:
        // a dusk photograph should stay a dusk photograph. Night scenes are left
        // darker still, and a small difference is left alone entirely.
        var stops = 0.0
        if stats.p50 > 0.01 {
            stops = log2(linear(0.46) / linear(stats.p50))
            stops *= stats.p50 < 0.12 ? 0.4 : 0.7
            stops = clamp(stops, -0.9, 0.9)
            if abs(stops) < 0.15 { stops = 0 }
        }
        let exposure = pow(2, stops / 2.2)

        // A cast out of what should be grey, when there is enough of it to trust.
        var gains = (r: 1.0, g: 1.0, b: 1.0)
        if stats.neutralShare > 0.06 {
            let n = stats.neutral
            let y = 0.2126 * n.r + 0.7152 * n.g + 0.0722 * n.b
            func gain(_ c: Double) -> Double { clamp(1 + (y / max(c, 0.01) - 1) * 0.6, 0.92, 1.08) }
            gains = (gain(n.r), gain(n.g), gain(n.b))
        }

        // Black and white points, gently: a washed-out frame gets some depth back,
        // one that does not reach white is eased towards it. Gently, because most
        // presets bring a strong curve of their own - stretched harder, their
        // tinted shadows clipped into specks of saturated colour in testing.
        let black = clamp((stats.p01 * exposure - 0.015) * 0.5, 0, 0.035)
        let top = stats.p99 * exposure
        let white = top < 0.95 ? clamp(1 - (0.95 - top) * 0.4, 0.93, 1) : 1

        return AdaptiveCorrection(red: Float(exposure * gains.r), green: Float(exposure * gains.g),
                                  blue: Float(exposure * gains.b),
                                  black: Float(black), white: Float(white))
    }

    static func apply(_ image: CIImage, _ c: AdaptiveCorrection) -> CIImage {
        guard !c.isIdentity else { return image }
        let span = CGFloat(max(c.white - c.black, 0.5))
        let bias = -CGFloat(c.black) / span
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: CGFloat(c.red) / span, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: CGFloat(c.green) / span, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(c.blue) / span, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0),
        ])
        .applyingFilter("CIColorClamp")
        .cropped(to: image.extent)
    }

    /// On by default; Settings has the switch.
    static var enabled: Bool {
        UserDefaults.standard.object(forKey: "kaona.settings.adaptivePresets") as? Bool ?? true
    }

    /// Whether a look gets an adaptive base: Lightroom presets, which were made
    /// on someone else's photograph. This app's own looks were fitted on a
    /// standard rendering and need none.
    static func applies(to look: Look?) -> Bool {
        enabled && (look?.isPreset ?? false)
    }
}

extension RenderPipeline {
    /// The adaptive correction for an image that has been through its source
    /// stage (house curve for raw, none for a rendered frame).
    func adaptiveCorrection(forBase base: CIImage) -> AdaptiveCorrection? {
        AdaptiveBase.measure(base, context: ciContext).map(AdaptiveBase.correction(for:))
    }

    /// The same, from a source as it arrives.
    func adaptiveCorrection(for source: CIImage, kind: Source) -> AdaptiveCorrection? {
        var bare = Settings.neutral
        bare.cropsToAspect = false
        return adaptiveCorrection(forBase: process(source, source: kind, settings: bare))
    }
}
