package com.lucasmoreau.kaona.render.preset

import com.lucasmoreau.kaona.render.CubeLut
import java.util.Formatter
import java.util.Locale
import java.util.UUID
import java.util.stream.IntStream
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.pow
import kotlin.math.sqrt

/**
 * A Lightroom preset, read from the XMP Lightroom writes, and turned into a LUT -
 * the iPhone's `LightroomPreset`, number for number.
 *
 * Every colour and tone adjustment Lightroom makes is a function from a colour
 * to a colour, and a LUT is that function sampled. What a LUT cannot hold is
 * anything that depends on a pixel's neighbours - clarity, texture, dehaze,
 * sharpening, noise reduction. Grain and vignette are not colour either, but
 * this app has its own, so they become part of a recipe instead.
 *
 * A reconstruction, not Adobe's engine: the same sliders act on an already
 * developed picture, in gamma-encoded sRGB. Curves, HSL, colour grading and
 * saturation carry across closely; Highlights and Shadows approximately,
 * because in Lightroom they are local and a LUT can only be global.
 *
 * Immutable, so one preset can be baked on several threads at once;
 * [adjusted] returns a changed copy.
 */
class LightroomPreset private constructor(
    val name: String,
    private val numbers: Map<String, Double>,
    private val strings: Map<String, String>,
    /** Point curves, keyed Master / Red / Green / Blue. */
    private val curves: Map<String, List<Point>>,
) {
    /** A point on a tone curve, in Lightroom's own 0-255 units. */
    data class Point(val x: Double, val y: Double)

    /** One of the editor's settings: its key, its label, its range in Lightroom's units. */
    data class Control(val key: String, val label: String, val range: ClosedFloatingPointRange<Double>)

    class ParseError : Exception("This file does not contain Lightroom settings.")

    private fun value(key: String): Double = numbers[key] ?: 0.0

    // Editing

    /** A setting's value as the preset has it - zero when it has none. */
    fun current(key: String): Double = value(key)

    /**
     * This preset with some settings changed. The original is untouched, so
     * the editor can always return to the preset as it was.
     */
    fun adjusted(overrides: Map<String, Double>, curves: Map<String, List<Point>> = emptyMap()): LightroomPreset {
        val numbers = HashMap(this.numbers)
        for ((key, value) in overrides) numbers[key] = value
        val shaped = HashMap(this.curves)
        for ((channel, points) in curves) {
            // A straight line is no curve at all; storing it would only cost time.
            if (points == STRAIGHT) shaped.remove(channel) else shaped[channel] = points.sortedBy { it.x }
        }
        return LightroomPreset(name, numbers, strings, shaped)
    }

    /** A channel's curve as the preset has it, or a straight line. */
    fun curvePoints(channel: String): List<Point> = curves[channel] ?: STRAIGHT

    /**
     * The whole function sampled into a LUT in memory, for the editor.
     *
     * Straight to floats rather than through `.cube` text, and spread across
     * cores by blue slice: the editor re-bakes on every slider movement. A look
     * that is a LUT of its own - one of this app's - goes first, [after], and the
     * adjustments are laid over it: editing on top of a look, not instead of it.
     */
    fun lut(dimension: Int, after: CubeLut? = null): CubeLut {
        val n = dimension
        val step = 1 / (n - 1).toDouble()
        val values = FloatArray(n * n * n * 3)
        IntStream.range(0, n).parallel().forEach { bi ->
            for (gi in 0 until n) {
                for (ri in 0 until n) {
                    var colour = Rgb(ri * step, gi * step, bi * step)
                    if (after != null) colour = after.sample(colour)
                    val (r, g, b) = apply(colour)
                    val i = ((bi * n + gi) * n + ri) * 3
                    values[i] = r.toFloat()
                    values[i + 1] = g.toFloat()
                    values[i + 2] = b.toFloat()
                }
            }
        }
        return CubeLut(n, values, name)
    }

    // What does not fit in a LUT

    /** Grain, on this app's own 0-1 scale. */
    val grain: Double get() = swiftMin(1.0, swiftMax(0.0, value("GrainAmount") / 100))

    /** Vignette, on this app's scale: positive darkens. Lightroom's negative amount is the darkening one. */
    val vignette: Double get() = swiftMin(1.0, swiftMax(0.0, -value("PostCropVignetteAmount") / 100))

    /**
     * Settings this preset uses that cannot be carried. Empty now: clarity,
     * texture and dehaze are applied by the pipeline, and sharpening and noise
     * reduction belong to the raw development, which this app does its own way.
     */
    val unsupported: List<String> get() = emptyList()

    // The colour function

    /**
     * Everything the preset does to one colour, in gamma-encoded sRGB, 0-1.
     *
     * In Lightroom's order: the basic tone sliders, the parametric curve, the
     * point curves, HSL, global saturation, and colour grading last.
     */
    fun apply(input: Rgb): Rgb {
        // Exposure and white balance are deliberately not applied: in a preset
        // they are almost always corrections for the photograph it was made on
        // rather than part of the look. The camera does both jobs itself.
        var r = input.r
        var g = input.g
        var b = input.b

        // The editor's own exposure, never the preset's: in stops, in linear
        // light, where a stop is a doubling.
        val exposure = value("LumiereExposure") + value("LumiereCalibExposure")
        if (exposure != 0.0) {
            val gain = 2.0.pow(exposure)
            r = gamma(linear(r) * gain)
            g = gamma(linear(g) * gain)
            b = gamma(linear(b) * gain)
        }

        // Basic tone, on lightness: the new lightness, with the colour's
        // difference from grey carried along - scaled with the tone where the
        // tone falls, by a quarter at most where it rises. Scaled by the full
        // ratio, lifted blacks turned faint tints into electric blue; lifting
        // blacks in Lightroom fades them - more light, not more colour.
        val before = lightness(r, g, b)
        val after = basicTone(before)
        if (before > 1e-5) {
            val chroma = swiftMin(after / before, 1.25)
            r = after + (r - before) * chroma
            g = after + (g - before) * chroma
            b = after + (b - before) * chroma
        } else {
            r = after
            g = after
            b = after
        }

        // The parametric curve, then the point curves: both are tone curves,
        // and Lightroom applies them to each channel.
        r = parametric(r)
        g = parametric(g)
        b = parametric(b)
        curves["Master"]?.let { master ->
            r = curve(master, r)
            g = curve(master, g)
            b = curve(master, b)
        }
        curves["Red"]?.let { r = curve(it, r) }
        curves["Green"]?.let { g = curve(it, g) }
        curves["Blue"]?.let { b = curve(it, b) }

        var c = hsl(clamp(r), clamp(g), clamp(b))
        c = saturation(c.r, c.g, c.b)
        c = colourGrade(c.r, c.g, c.b)
        r = c.r
        g = c.g
        b = c.b
        // The calibration's balance, last: see calibration().
        val red = numbers["LumiereCalibR"]
        val green = numbers["LumiereCalibG"]
        val blue = numbers["LumiereCalibB"]
        if (red != null && green != null && blue != null) {
            r *= red
            g *= green
            b *= blue
        }
        return Rgb(clamp(r), clamp(g), clamp(b))
    }

    /**
     * The whole function sampled on a cube, as `.cube` text - red fastest, as
     * the format specifies. Six decimals in the C locale, as the iPhone writes.
     */
    fun cube(dimension: Int = 33): String {
        val n = dimension
        val step = 1 / (n - 1).toDouble()
        // Computed across cores, written in order: the numbers are the same.
        val values = DoubleArray(n * n * n * 3)
        IntStream.range(0, n).parallel().forEach { bi ->
            for (gi in 0 until n) {
                for (ri in 0 until n) {
                    val (r, g, b) = apply(Rgb(ri * step, gi * step, bi * step))
                    val i = ((bi * n + gi) * n + ri) * 3
                    values[i] = r
                    values[i + 1] = g
                    values[i + 2] = b
                }
            }
        }
        val text = StringBuilder(n * n * n * 28 + 128)
        text.append("TITLE \"").append(name).append("\"\n")
        text.append("LUT_3D_SIZE ").append(n).append('\n')
        text.append("DOMAIN_MIN 0 0 0\n")
        text.append("DOMAIN_MAX 1 1 1\n")
        val out = Formatter(text, Locale.US)
        for (i in 0 until n * n * n) {
            out.format("%.6f %.6f %.6f\n", values[i * 3], values[i * 3 + 1], values[i * 3 + 2])
        }
        return text.toString()
    }

    // The stages

    /**
     * Contrast, Highlights, Shadows, Whites, Blacks, each as a smooth push that
     * leaves pure black and pure white where they are unless it is the Blacks
     * or Whites slider itself.
     */
    private fun basicTone(l: Double): Double {
        val contrast = value("Contrast2012") / 100
        val highlights = value("Highlights2012") / 100
        val shadows = value("Shadows2012") / 100
        val whites = value("Whites2012") / 100
        val blacks = value("Blacks2012") / 100

        var y = l
        y += contrast * 0.5 * (l - 0.5) * 4 * l * (1 - l)
        y += shadows * 0.25 * 4 * l * (1 - l).pow(2.0) * 1.7
        y += highlights * 0.25 * 4 * l.pow(2.0) * (1 - l) * 1.7
        y += whites * 0.12 * l.pow(3.0)
        y += blacks * 0.12 * (1 - l).pow(3.0)
        return clamp(y)
    }

    /**
     * Lightroom's parametric curve: four zones divided at the three split
     * points, each lifted or lowered by its slider, blending smoothly into its
     * neighbours.
     */
    private fun parametric(x: Double): Double {
        val s1 = (numbers["ParametricShadowSplit"] ?: 25.0) / 100
        val s2 = (numbers["ParametricMidtoneSplit"] ?: 50.0) / 100
        val s3 = (numbers["ParametricHighlightSplit"] ?: 75.0) / 100
        var y = x
        y = zone(y, x, s1 / 2, s1, value("ParametricShadows"))
        y = zone(y, x, (s1 + s2) / 2, s2 - s1, value("ParametricDarks"))
        y = zone(y, x, (s2 + s3) / 2, s3 - s2, value("ParametricLights"))
        y = zone(y, x, (s3 + 1) / 2, 1 - s3, value("ParametricHighlights"))
        return clamp(y)
    }

    /** One parametric zone's push added to [y] - or [y] untouched, as the Swift loop skips. */
    private fun zone(y: Double, x: Double, centre: Double, width: Double, amount: Double): Double {
        if (amount == 0.0) return y
        val reach = swiftMax(width, 0.1) * 1.5
        val distance = abs(x - centre) / reach
        if (!(distance < 1)) return y
        val bump = 0.5 * (1 + cos(PI * distance))
        return y + amount / 100 * 0.12 * bump * 4 * x * (1 - x)
    }

    /** A point curve, through Lightroom's points, as a monotone cubic: see [evaluate]. */
    private fun curve(points: List<Point>, value: Double): Double = evaluate(points, value)

    /**
     * Hue, saturation and luminance per colour band: Lightroom's eight bands
     * centred where its own sliders are, each colour belonging to the two bands
     * either side of it in proportion to how close it is - so the adjustments
     * blend across the wheel instead of stepping.
     */
    private fun hsl(r: Double, g: Double, b: Double): Rgb {
        val start = toHSL(r, g, b)
        var h = start.h
        var s = start.s
        var l = start.l
        if (!(s > 1e-4)) return Rgb(r, g, b)

        var hueShift = 0.0
        var saturation = 0.0
        var luminance = 0.0
        val count = BAND_CENTRES.size
        for (index in 0 until count) {
            val here = BAND_CENTRES[index]
            val next = if (index + 1 < count) BAND_CENTRES[index + 1] else 360.0
            val previous = if (index > 0) BAND_CENTRES[index - 1] else BAND_CENTRES[count - 1] - 360
            var d = h - here
            if (d > 180) d -= 360
            if (d < -180) d += 360
            val span = if (d >= 0) next - here else here - previous
            val weight = swiftMax(0.0, 1 - abs(d) / span)
            if (!(weight > 0)) continue
            hueShift += weight * value(HUE_KEYS[index]) / 100 * 30
            saturation += weight * value(SATURATION_KEYS[index]) / 100
            luminance += weight * value(LUMINANCE_KEYS[index]) / 100
        }

        h = (h + hueShift) % 360 // Swift's truncatingRemainder: the sign of the dividend
        if (h < 0) h += 360
        s = clamp(s * (1 + saturation))
        // Luminance moves coloured things, not greys: scaled by how saturated
        // the colour is, the way Lightroom leaves neutral tones alone.
        l = clamp(l + luminance * 0.3 * s * swiftMin(l, 1 - l) * 2)
        return fromHSL(h, s, l)
    }

    private fun saturation(r: Double, g: Double, b: Double): Rgb {
        val hsl = toHSL(r, g, b)
        var s = hsl.s
        s *= 1 + value("Saturation") / 100
        // Vibrance favours what is not yet saturated, which is why it is gentler
        // on skin and on already vivid colour than Saturation is.
        s *= 1 + value("Vibrance") / 100 * (1 - s) * 0.8
        return fromHSL(hsl.h, clamp(s), hsl.l)
    }

    /**
     * Colour grading: a tint for shadows, midtones and highlights, and one for
     * everything, each with its own lift. Since Lightroom 10 the shadow and
     * highlight wheels are stored in the old Split Toning fields.
     */
    private fun colourGrade(r: Double, g: Double, b: Double): Rgb {
        val l = lightness(r, g, b)
        val balance = value("SplitToningBalance") / 100
        val blending = (numbers["ColorGradeBlending"] ?: 50.0) / 100
        // Balance moves the crossover between shadows and highlights; blending
        // widens how far each range reaches into the others.
        val shifted = l.pow(2.0.pow(balance))
        val sharpness = 1 + (1 - blending) * 3
        val shadowMask = (1 - shifted).pow(sharpness)
        val highlightMask = shifted.pow(sharpness)
        val midtoneMask = swiftMax(0.0, 1 - shadowMask - highlightMask)

        val out = doubleArrayOf(r, g, b)
        tint(out, value("SplitToningShadowHue"), value("SplitToningShadowSaturation"),
            value("ColorGradeShadowLum"), shadowMask)
        tint(out, value("ColorGradeMidtoneHue"), value("ColorGradeMidtoneSat"),
            value("ColorGradeMidtoneLum"), midtoneMask)
        tint(out, value("SplitToningHighlightHue"), value("SplitToningHighlightSaturation"),
            value("ColorGradeHighlightLum"), highlightMask)
        tint(out, value("ColorGradeGlobalHue"), value("ColorGradeGlobalSat"),
            value("ColorGradeGlobalLum"), 1.0)
        return Rgb(out[0], out[1], out[2])
    }

    /** One colour-grading wheel, added into [out]. */
    private fun tint(out: DoubleArray, hue: Double, amount: Double, lift: Double, mask: Double) {
        if (!(mask > 0) || !(amount != 0.0 || lift != 0.0)) return
        val colour = fromHSL(hue, 1.0, 0.5)
        val grey = lightness(colour.r, colour.g, colour.b)
        val strength = amount / 100 * 0.22 * mask
        out[0] += (colour.r - grey) * strength + lift / 100 * 0.15 * mask
        out[1] += (colour.g - grey) * strength + lift / 100 * 0.15 * mask
        out[2] += (colour.b - grey) * strength + lift / 100 * 0.15 * mask
    }

    // Colour arithmetic

    private class Hsl(val h: Double, val s: Double, val l: Double)

    private fun clamp(x: Double): Double = swiftMin(1.0, swiftMax(0.0, x))

    private fun linear(x: Double): Double =
        if (x <= 0.04045) x / 12.92 else ((x + 0.055) / 1.055).pow(2.4)

    private fun gamma(x: Double): Double {
        val c = swiftMax(0.0, x)
        return if (c <= 0.0031308) c * 12.92 else 1.055 * c.pow(1 / 2.4) - 0.055
    }

    private fun lightness(r: Double, g: Double, b: Double): Double = 0.2126 * r + 0.7152 * g + 0.0722 * b

    private fun toHSL(r: Double, g: Double, b: Double): Hsl {
        val maxC = swiftMax(r, g, b)
        val minC = swiftMin(r, g, b)
        val l = (maxC + minC) / 2
        val d = maxC - minC
        if (!(d > 1e-9)) return Hsl(0.0, 0.0, l)
        val s = if (l > 0.5) d / (2 - maxC - minC) else d / (maxC + minC)
        var h = if (maxC == r) (g - b) / d + (if (g < b) 6.0 else 0.0)
        else if (maxC == g) (b - r) / d + 2
        else (r - g) / d + 4
        h *= 60
        return Hsl(h, s, l)
    }

    private fun fromHSL(h: Double, s: Double, l: Double): Rgb {
        if (!(s > 1e-9)) return Rgb(l, l, l)
        val q = if (l < 0.5) l * (1 + s) else l + s - l * s
        val p = 2 * l - q
        fun channel(t0: Double): Double {
            var t = t0
            if (t < 0) t += 1
            if (t > 1) t -= 1
            if (t < 1.0 / 6) return p + (q - p) * 6 * t
            if (t < 0.5) return q
            if (t < 2.0 / 3) return p + (q - p) * (2.0 / 3 - t) * 6
            return p
        }
        val hue = h / 360
        return Rgb(channel(hue + 1.0 / 3), channel(hue), channel(hue - 1.0 / 3))
    }

    // Writing

    /**
     * This preset as an XMP that Lightroom imports as a preset, and that this
     * app reads back as it reads any other.
     *
     * Every setting the preset carries is written, not only the ones the editor
     * shows. Exposure is written twice: as Lightroom's own, which Lightroom
     * applies, and under this app's key, which this app keeps (it ignores a
     * preset's own exposure on import). Grain and vignette come from the
     * editor's Finish tab, on this app's 0-1 scales.
     */
    fun xmp(named: String, grain: Double, vignette: Double): String {
        fun escape(text: String): String = text.replace("&", "&amp;")
            .replace("<", "&lt;")
            .replace(">", "&gt;")
            .replace("\"", "&quot;")

        fun format(key: String, value: Double): String {
            if (key.contains("Exposure")) return String.format(Locale.US, "%+.2f", value)
            if (value == roundedAwayFromZero(value)) {
                return if (value == 0.0) "0" else String.format(Locale.US, "%+.0f", value)
            }
            return String.format(Locale.US, "%.3f", value)
        }

        val numbers = HashMap(this.numbers)
        val exposure = numbers["LumiereExposure"] ?: 0.0
        numbers["Exposure2012"] = exposure
        numbers["GrainAmount"] = roundedAwayFromZero(grain * 100)
        numbers["PostCropVignetteAmount"] = roundedAwayFromZero(-vignette * 100)

        // Written once each, below, in their own form. Lightroom's XML parser
        // rejects a file that names an attribute twice.
        val header = setOf(
            "Name", "UUID", "PresetType", "Version", "ProcessVersion", "HasSettings",
            "SupportsAmount", "SupportsColor", "SupportsMonochrome",
            "SupportsHighDynamicRange", "SupportsNormalDynamicRange",
            "SupportsSceneReferred", "SupportsOutputReferred", "ToneCurveName2012",
        )
        val attributes = ArrayList<Pair<String, String>>()
        for (key in numbers.keys.sorted()) {
            if (key !in header) attributes.add(key to format(key, numbers.getValue(key)))
        }
        // Text settings - profile names and the like - kept as they were.
        for (key in strings.keys.sorted()) {
            if (key !in numbers && key !in header) attributes.add(key to escape(strings.getValue(key)))
        }
        val uuid = UUID.randomUUID().toString().replace("-", "").uppercase(Locale.ROOT)

        val lines = ArrayList<String>()
        lines.add("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\" x:xmptk=\"Kaona\">")
        lines.add(" <rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">")
        lines.add("  <rdf:Description rdf:about=\"\"")
        lines.add("    xmlns:crs=\"http://ns.adobe.com/camera-raw-settings/1.0/\"")
        lines.add("   crs:PresetType=\"Normal\"")
        lines.add("   crs:UUID=\"$uuid\"")
        lines.add("   crs:SupportsAmount=\"False\"")
        lines.add("   crs:SupportsColor=\"True\"")
        lines.add("   crs:SupportsMonochrome=\"True\"")
        lines.add("   crs:SupportsHighDynamicRange=\"True\"")
        lines.add("   crs:SupportsNormalDynamicRange=\"True\"")
        lines.add("   crs:SupportsSceneReferred=\"True\"")
        lines.add("   crs:SupportsOutputReferred=\"True\"")
        lines.add("   crs:Version=\"15.0\"")
        lines.add("   crs:ProcessVersion=\"11.0\"")
        lines.add("   crs:HasSettings=\"True\"")
        if (curves.isNotEmpty()) {
            lines.add("   crs:ToneCurveName2012=\"Custom\"")
        }
        for ((key, value) in attributes) {
            lines.add("   crs:$key=\"$value\"")
        }
        lines[lines.size - 1] = lines[lines.size - 1] + ">"
        lines.add("   <crs:Name>")
        lines.add("    <rdf:Alt>")
        lines.add("     <rdf:li xml:lang=\"x-default\">${escape(named)}</rdf:li>")
        lines.add("    </rdf:Alt>")
        lines.add("   </crs:Name>")
        for ((channel, element) in CURVE_ELEMENTS) {
            val points = curves[channel] ?: STRAIGHT
            lines.add("   <crs:$element>")
            lines.add("    <rdf:Seq>")
            for (point in points) {
                val x = roundedAwayFromZero(point.x).toInt()
                val y = roundedAwayFromZero(point.y).toInt()
                lines.add("     <rdf:li>$x, $y</rdf:li>")
            }
            lines.add("    </rdf:Seq>")
            lines.add("   </crs:$element>")
        }
        lines.add("  </rdf:Description>")
        lines.add(" </rdf:RDF>")
        lines.add("</x:xmpmeta>")
        return lines.joinToString("\n") + "\n"
    }

    // Calibration

    /**
     * What it takes to keep this preset from drifting on photographs other than
     * the one it was made on, as settings to write with [calibrated].
     *
     * Measured on what the preset does to grey, from shadow to highlight. A look
     * may tint grey on purpose - warm highlights, cool shadows - and that is
     * kept: only an overall cast stronger than a hint is reduced, by half. The
     * preset keeps its character, and loses its accident.
     */
    fun calibration(): Map<String, Double> {
        val stripped = HashMap(numbers)
        for (key in listOf("LumiereCalibR", "LumiereCalibG", "LumiereCalibB", "LumiereCalibExposure")) {
            stripped.remove(key)
        }
        val bare = LightroomPreset(name, stripped, strings, curves)
        fun luma(c: Rgb): Double = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b

        var castR = 0.0
        var castG = 0.0
        var castB = 0.0
        var brightness = 0.0
        val ramp = doubleArrayOf(0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8)
        for (value in ramp) {
            val out = bare.apply(Rgb(value, value, value))
            val y = luma(out)
            castR += out.r - y
            castG += out.g - y
            castB += out.b - y
            brightness += y
        }
        val n = ramp.size.toDouble()
        castR /= n
        castG /= n
        castB /= n
        brightness /= n

        var gainR = 1.0
        var gainG = 1.0
        var gainB = 1.0
        val strength = swiftMax(abs(castR), abs(castG), abs(castB))
        if (strength > 0.02 && brightness > 0.05) {
            gainR = swiftClamp(1 - 0.5 * castR / brightness, 0.9, 1.1)
            gainG = swiftClamp(1 - 0.5 * castG / brightness, 0.9, 1.1)
            gainB = swiftClamp(1 - 0.5 * castB / brightness, 0.9, 1.1)
        }

        // Brightness is left as the preset has it: bringing a bright, airy
        // preset back towards mid-grey took its character away. Differences
        // between photographs are the adaptive base's job, before the preset.
        return mapOf(
            "LumiereCalibR" to gainR, "LumiereCalibG" to gainG, "LumiereCalibB" to gainB,
            "LumiereCalibExposure" to 0.0,
            "LumiereCalibrated" to ENGINE_VERSION.toDouble(),
        )
    }

    /** Whether this preset was calibrated, and baked, by the current engine. */
    val isCurrent: Boolean get() = value("LumiereCalibrated") >= ENGINE_VERSION.toDouble()

    companion object {
        /** The channels a point curve can apply to, in the order Lightroom lists them. */
        val CURVE_CHANNELS = listOf("Master", "Red", "Green", "Blue")

        /** Lightroom's eight HSL bands, in its own order. */
        val COLOUR_BANDS = listOf("Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta")

        val STRAIGHT = listOf(Point(0.0, 0.0), Point(255.0, 255.0))

        /**
         * The settings the editor offers, in Lightroom's own units - its Basic
         * panel. Exposure is under this app's own key: a preset's exposure is
         * ignored on import (it corrects the photograph the preset was made on),
         * but nudging brightness on this one is a fair thing to want.
         */
        val EDITABLE = listOf(
            Control("LumiereExposure", "Exposure", -2.0..2.0),
            Control("Contrast2012", "Contrast", -100.0..100.0),
            Control("Highlights2012", "Highlights", -100.0..100.0),
            Control("Shadows2012", "Shadows", -100.0..100.0),
            Control("Whites2012", "Whites", -100.0..100.0),
            Control("Blacks2012", "Blacks", -100.0..100.0),
            Control("Vibrance", "Vibrance", -100.0..100.0),
            Control("Saturation", "Saturation", -100.0..100.0),
            // Not colour, so not in the LUT: applied by the pipeline around it.
            Control("Clarity2012", "Clarity", -100.0..100.0),
            Control("Texture", "Texture", -100.0..100.0),
            Control("Dehaze", "Dehaze", -100.0..100.0),
        )

        /**
         * Raised whenever the way presets are rendered changes, so presets
         * calibrated and baked before are done again. 2: shadows lifted by a
         * preset fade instead of gaining colour.
         */
        const val ENGINE_VERSION = 2

        private val ATTRIBUTE = Regex("""crs:([A-Za-z0-9]+)="([^"]*)"""")
        private val CURVE_ITEM = Regex("""<rdf:li>\s*([0-9.]+)\s*,\s*([0-9.]+)\s*</rdf:li>""")
        private val CURVE_ELEMENTS = listOf(
            "Master" to "ToneCurvePV2012", "Red" to "ToneCurvePV2012Red",
            "Green" to "ToneCurvePV2012Green", "Blue" to "ToneCurvePV2012Blue",
        )
        private val CURVE_BODIES = CURVE_ELEMENTS.map { (key, element) ->
            key to Regex("""<crs:$element>\s*<rdf:Seq>(.*?)</rdf:Seq>""", RegexOption.DOT_MATCHES_ALL)
        }
        private val CALIBRATION_ATTRIBUTE =
            Regex(""" crs:Lumiere(CalibR|CalibG|CalibB|CalibExposure|Calibrated)="[^"]*"""")

        // HSL's keys, built once rather than concatenated for every colour.
        private val BAND_CENTRES = doubleArrayOf(0.0, 30.0, 60.0, 120.0, 180.0, 240.0, 270.0, 300.0)
        private val HUE_KEYS = COLOUR_BANDS.map { "HueAdjustment$it" }
        private val SATURATION_KEYS = COLOUR_BANDS.map { "SaturationAdjustment$it" }
        private val LUMINANCE_KEYS = COLOUR_BANDS.map { "LuminanceAdjustment$it" }

        /**
         * A preset that changes nothing - every setting at zero, every curve
         * straight. What the editor adjusts when the photograph has no preset,
         * or has one of this app's own looks.
         */
        val IDENTITY = LightroomPreset("Neutral", emptyMap(), emptyMap(), emptyMap())

        /** Reads an XMP; throws [ParseError] when it holds no Lightroom settings. */
        fun parse(xmp: String, name: String): LightroomPreset {
            if (!xmp.contains("crs:")) throw ParseError()

            // The first occurrence of each key. Lightroom writes every setting
            // twice - the file's own settings and again inside the preset - with
            // the same values; the first is also the only one outside a nested
            // profile block, where a different crs:Name would be picked up.
            val numbers = HashMap<String, Double>()
            val strings = HashMap<String, String>()
            for (match in ATTRIBUTE.findAll(xmp)) {
                val key = match.groupValues[1]
                val raw = match.groupValues[2]
                if (key !in strings) strings[key] = raw
                if (key !in numbers) parseDecimal(raw.replace("+", ""))?.let { numbers[key] = it }
            }

            val curves = HashMap<String, List<Point>>()
            for ((key, expression) in CURVE_BODIES) {
                val body = expression.find(xmp)?.groupValues?.get(1) ?: continue
                val points = ArrayList<Point>()
                for (item in CURVE_ITEM.findAll(body)) {
                    val x = parseDecimal(item.groupValues[1]) ?: continue
                    val y = parseDecimal(item.groupValues[2]) ?: continue
                    points.add(Point(x, y))
                }
                if (points.size >= 2) curves[key] = points.sortedBy { it.x }
            }
            return LightroomPreset(name, numbers, strings, curves)
        }

        /**
         * Where a curve through these points sends a value, both 0-1.
         *
         * A monotone cubic (Fritsch-Carlson) rather than a plain spline: a plain
         * spline overshoots between close points, and on a tone curve an
         * overshoot is a band where brighter input comes out darker. The curve
         * editor draws with this same function, so what it shows is what the
         * photograph gets. [points] are in 0-255, sorted by x, at least one.
         */
        fun evaluate(points: List<Point>, value: Double): Double {
            fun clamp(x: Double): Double = swiftMin(1.0, swiftMax(0.0, x))
            val xs = DoubleArray(points.size) { points[it].x / 255 }
            val ys = DoubleArray(points.size) { points[it].y / 255 }
            val x = clamp(value)
            if (x <= xs[0]) return ys[0]
            if (x >= xs[xs.size - 1]) return ys[ys.size - 1]

            val n = xs.size
            val slopes = DoubleArray(n - 1)
            for (i in 0 until n - 1) {
                slopes[i] = (ys[i + 1] - ys[i]) / swiftMax(xs[i + 1] - xs[i], 1e-9)
            }
            val tangents = DoubleArray(n)
            tangents[0] = slopes[0]
            tangents[n - 1] = slopes[n - 2]
            for (i in 1 until n - 1) {
                tangents[i] = if (slopes[i - 1] * slopes[i] <= 0) 0.0 else (slopes[i - 1] + slopes[i]) / 2
            }
            // Fritsch-Carlson: rein in tangents that would let the curve overshoot.
            for (i in 0 until n - 1) {
                if (slopes[i] == 0.0) continue
                val a = tangents[i] / slopes[i]
                val b = tangents[i + 1] / slopes[i]
                val s = a * a + b * b
                if (s > 9) {
                    val t = 3 / sqrt(s)
                    tangents[i] = t * a * slopes[i]
                    tangents[i + 1] = t * b * slopes[i]
                }
            }

            var i = 0
            while (i < n - 2 && x > xs[i + 1]) i += 1
            val h = xs[i + 1] - xs[i]
            val t = (x - xs[i]) / h
            val t2 = t * t
            val t3 = t2 * t
            return clamp((2 * t3 - 3 * t2 + 1) * ys[i] + (t3 - 2 * t2 + t) * h * tangents[i] +
                (-2 * t3 + 3 * t2) * ys[i + 1] + (t3 - t2) * h * tangents[i + 1])
        }

        /** The XMP without any calibration this app wrote into it before. */
        fun uncalibrated(xmp: String): String = xmp.replace(CALIBRATION_ATTRIBUTE, "")

        /**
         * The preset's XMP with a calibration written into it - as attributes of
         * its description, where this app reads them back, Lightroom ignores
         * them, and exporting the preset carries them along.
         */
        fun calibrated(xmp: String, calibration: Map<String, Double>): String {
            val tag = "<rdf:Description"
            val index = xmp.indexOf(tag)
            if (index < 0) return xmp
            val attributes = StringBuilder()
            for (key in calibration.keys.sorted()) {
                attributes.append(String.format(Locale.US, " crs:%s=\"%.4f\"", key, calibration[key] ?: 0.0))
            }
            val at = index + tag.length
            return xmp.substring(0, at) + attributes + xmp.substring(at)
        }
    }
}
