import CoreGraphics
import CoreImage
import Foundation

/// One tap that makes a photograph look its best, as the wand in Photos does -
/// expressed as the editor's own sliders, so every suggestion can be seen and
/// changed.
///
/// Two readings are combined. Apple's own analysis - the one behind Photos'
/// auto-enhance, `autoAdjustmentFilters` - says how to curve the tones, how much
/// to open the shadows and hold the highlights, and how much colour to add,
/// taking faces into account. The photograph's own spread of brightness says
/// where its black and white points are and how far the middle sits from
/// mid-grey. Apple's answer is used where it has one; the measurement fills in
/// the rest and stands in when Apple finds nothing to do.
///
/// Measured on the picture as it stands - look, preset and edit included - so
/// the wand corrects what is on screen, not the photograph before the look.
enum MagicWand {

    struct Suggestion {
        /// Lightroom-unit changes, added to the sliders.
        var deltas: [String: Double] = [:]
        /// Apple's tone curve, in the editor's 0-255 units: how it brightens,
        /// darkens and stretches the tones. Used as the Master curve when that is
        /// still straight; otherwise its effect is in `curveAsSliders`.
        var curve: [LightroomPreset.Point]?
        /// The slider changes that stand in for the curve, used only when the
        /// curve cannot be.
        var curveAsSliders: [String: Double] = [:]
        /// A change to the editor's own white balance, -1...1.
        var temperature: Double = 0
        /// What it will do, in words.
        var summary: String = ""
    }

    static func suggest(for image: CGImage, blacksFadedByDesign: Bool) -> Suggestion {
        let stats = measure(image)
        let apple = AppleReading(CIImage(cgImage: image))
        var deltas: [String: Double] = [:]

        func linear(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        func clamp(_ x: Double, _ low: Double, _ high: Double) -> Double { min(high, max(low, x)) }

        // Tones. Apple's tone curve, when it drew one, is the heart of what its
        // wand does - compared side by side on test photographs, it is what
        // stretches the blacks and lifts the upper tones, and the sliders could
        // not reproduce it: Whites barely touches a picture whose brightest
        // part is a grey screen. So the curve itself is offered, and kept as
        // slider changes only for when the Master curve is already a preset's.
        var curveAsSliders: [String: Double] = [:]
        var appleCurve: [LightroomPreset.Point]?
        if let curve = apple.toneCurve, curve.count == 5 {
            appleCurve = curve.map { LightroomPreset.Point(x: min(max($0.x, 0), 1) * 255,
                                                            y: min(max($0.y, 0), 1) * 255) }
            let middle = curve[2]
            if middle.x > 0.05, middle.y > 0.02 {
                curveAsSliders["LumiereExposure"] = clamp(log2(linear(middle.y) / linear(middle.x)), -1.2, 1.2)
            }
            let slope = (curve[3].y - curve[1].y) / max(curve[3].x - curve[1].x, 0.01)
            curveAsSliders["Contrast2012"] = clamp((slope - 1) * 110, -30, 40)
            if !blacksFadedByDesign {
                curveAsSliders["Blacks2012"] = clamp(-curve[0].x * 400, -40, 0)
            }
        } else {
            // Nothing from Apple: the picture's own spread of tones decides.
            if stats.p50 > 0.02 {
                deltas["LumiereExposure"] = clamp(log2(linear(0.46) / linear(stats.p50)) * 0.75, -1, 1)
            }
            deltas["Contrast2012"] = clamp((0.62 - (stats.p90 - stats.p10)) * 80, -20, 30)
            deltas["Whites2012"] = clamp((0.96 - stats.p99) * 150, -40, 40)
            if !blacksFadedByDesign {
                deltas["Blacks2012"] = clamp((0.03 - stats.p01) * 180, -40, 30)
            }
        }

        // Shadows and highlights: Apple's, which knows where faces are.
        if let highlight = apple.highlightAmount {
            deltas["Highlights2012"] = clamp((highlight - 1) * 120, -60, 0)
        } else if stats.p99 > 0.985 {
            deltas["Highlights2012"] = -25
        }
        if let shadow = apple.shadowAmount {
            deltas["Shadows2012"] = clamp(shadow * 70, 0, 60)
        } else if stats.p10 < 0.08 {
            deltas["Shadows2012"] = 20
        }

        // Colour: Apple's vibrance, or more for a dull picture.
        if let vibrance = apple.vibrance {
            deltas["Vibrance"] = clamp(vibrance * 100, -30, 40)
        } else if stats.meanSaturation < 0.28 {
            deltas["Vibrance"] = clamp((0.28 - stats.meanSaturation) * 150, 0, 30)
        }

        // White balance, very gently, and only from what is really grey. Light
        // wood and skin are warm by nature, and a first version cooled a desk
        // photograph for it; Apple's own wand leaves colour alone without faces.
        // So only near-colourless pixels count, and only when there are many.
        var temperature = 0.0
        if stats.neutralShare > 0.12 {
            temperature = clamp(-(stats.neutralRed - stats.neutralBlue) * 1.2, -0.08, 0.08)
            if abs(temperature) < 0.02 { temperature = 0 }
        }

        // Small changes are noise: leave them out, so the summary is what matters.
        func significant(_ values: [String: Double]) -> [String: Double] {
            values.filter { key, value in abs(value) >= (key == "LumiereExposure" ? 0.05 : 2) }
        }
        deltas = significant(deltas)
        curveAsSliders = significant(curveAsSliders)

        let labels = ["LumiereExposure": String(localized: "Exposure"), "Contrast2012": String(localized: "Contrast"),
                      "Highlights2012": String(localized: "Highlights"), "Shadows2012": String(localized: "Shadows"),
                      "Whites2012": String(localized: "Whites"), "Blacks2012": String(localized: "Blacks"), "Vibrance": String(localized: "Vibrance")]
        let order = ["LumiereExposure", "Contrast2012", "Highlights2012", "Shadows2012",
                     "Whites2012", "Blacks2012", "Vibrance"]
        var words: [String] = appleCurve == nil ? [] : [String(localized: "Tone curve")]
        words += order.compactMap { key in
            guard let value = deltas[key] else { return nil }
            return key == "LumiereExposure"
                ? String(format: "%@ %+.1f", labels[key]!, value)
                : String(format: "%@ %+.0f", labels[key]!, value)
        }
        if temperature != 0 { words.append(temperature > 0 ? String(localized: "Warmer") : String(localized: "Cooler")) }

        Diagnostics.log(String(format:
            "editor wand: p01 %.2f p10 %.2f p50 %.2f p90 %.2f p99 %.2f sat %.2f neutral %.0f%% "
            + "| apple %@ -> %@",
            stats.p01, stats.p10, stats.p50, stats.p90, stats.p99, stats.meanSaturation,
            stats.neutralShare * 100, apple.description,
            words.isEmpty ? "nothing" : words.joined(separator: ", ")))

        return Suggestion(deltas: deltas, curve: appleCurve, curveAsSliders: curveAsSliders,
                          temperature: temperature,
                          summary: words.isEmpty ? String(localized: "Already looks its best")
                                                 : words.joined(separator: " · "))
    }

    // MARK: - The picture's own numbers

    private struct Stats {
        var p01 = 0.0, p10 = 0.0, p50 = 0.5, p90 = 1.0, p99 = 1.0
        var meanSaturation = 0.3
        var neutralShare = 0.0
        var neutralRed = 0.0, neutralBlue = 0.0
    }

    private static func measure(_ image: CGImage) -> Stats {
        let width = 128
        let height = max(1, Int(Double(image.height) * Double(width) / Double(max(image.width, 1))))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return Stats() }

        var lightness: [Double] = []
        lightness.reserveCapacity(width * height)
        var saturation = 0.0
        var neutral = 0, red = 0.0, blue = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
            lightness.append(l)
            let high = max(r, g, b), low = min(r, g, b)
            let s = high > 1e-6 ? (high - low) / high : 0
            saturation += s
            if s < 0.12, l > 0.25, l < 0.9 {
                neutral += 1
                red += r
                blue += b
            }
        }
        lightness.sort()
        func percentile(_ q: Double) -> Double { lightness[Int(q * Double(lightness.count - 1))] }
        var stats = Stats()
        stats.p01 = percentile(0.01)
        stats.p10 = percentile(0.10)
        stats.p50 = percentile(0.50)
        stats.p90 = percentile(0.90)
        stats.p99 = percentile(0.99)
        stats.meanSaturation = saturation / Double(lightness.count)
        stats.neutralShare = Double(neutral) / Double(lightness.count)
        if neutral > 0 {
            stats.neutralRed = red / Double(neutral)
            stats.neutralBlue = blue / Double(neutral)
        }
        return stats
    }

    // MARK: - Apple's reading

    /// What Core Image's auto-enhance would do, read off the filters it returns
    /// rather than applied, so it can be shown as sliders.
    private struct AppleReading {
        var toneCurve: [(x: Double, y: Double)]?
        var highlightAmount: Double?
        var shadowAmount: Double?
        var vibrance: Double?
        var description = "nothing"

        init(_ image: CIImage) {
            let filters = image.autoAdjustmentFilters(options: [.redEye: false])
            var found: [String] = []
            for filter in filters {
                switch filter.name {
                case "CIToneCurve":
                    toneCurve = (0..<5).compactMap { index in
                        (filter.value(forKey: "inputPoint\(index)") as? CIVector)
                            .map { (Double($0.x), Double($0.y)) }
                    }
                    found.append("curve")
                case "CIHighlightShadowAdjust":
                    highlightAmount = (filter.value(forKey: "inputHighlightAmount") as? NSNumber)?.doubleValue
                    shadowAmount = (filter.value(forKey: "inputShadowAmount") as? NSNumber)?.doubleValue
                    found.append(String(format: "highlights %.2f shadows %.2f",
                                        highlightAmount ?? 1, shadowAmount ?? 0))
                case "CIVibrance":
                    vibrance = (filter.value(forKey: "inputAmount") as? NSNumber)?.doubleValue
                    found.append(String(format: "vibrance %.2f", vibrance ?? 0))
                default:
                    found.append(filter.name)
                }
            }
            if !found.isEmpty { description = found.joined(separator: ", ") }
        }
    }
}
