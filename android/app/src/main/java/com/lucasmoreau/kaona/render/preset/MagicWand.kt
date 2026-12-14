package com.lucasmoreau.kaona.render.preset

import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.render.RgbImage
import java.util.Locale
import kotlin.math.abs
import kotlin.math.log2
import kotlin.math.pow

/**
 * One tap that makes a photograph look its best, as the wand in Photos does -
 * expressed as the editor's own sliders, so every suggestion can be seen and
 * changed.
 *
 * On the iPhone two readings are combined: Apple's auto-enhance analysis
 * (Core Image's `autoAdjustmentFilters` - a tone curve, shadow and highlight
 * amounts, vibrance, faces taken into account) and the photograph's own spread
 * of brightness. Android has no such analysis, so [Reading] is empty unless the
 * caller has one, and the measurement decides everything - which is exactly
 * the iPhone's path when Apple finds nothing to do.
 *
 * Measured on the picture as it stands - look, preset and edit included - so
 * the wand corrects what is on screen, not the photograph before the look.
 */
object MagicWand {

    data class Suggestion(
        /** Lightroom-unit changes, added to the sliders. */
        val deltas: Map<String, Double> = emptyMap(),
        /**
         * The auto-enhance tone curve, in the editor's 0-255 units. Used as the
         * Master curve when that is still straight; otherwise its effect is in
         * [curveAsSliders]. Always null without a [Reading].
         */
        val curve: List<LightroomPreset.Point>? = null,
        /** The slider changes that stand in for the curve, used only when the curve cannot be. */
        val curveAsSliders: Map<String, Double> = emptyMap(),
        /** A change to the editor's own white balance, -1...1. */
        val temperature: Double = 0.0,
        /** What it will do, in words. English for now, as the iPhone's source strings. */
        val summary: String = "",
    )

    /**
     * What an auto-enhance analysis would do - on the iPhone, the values read
     * off the filters Core Image returns. Points of [toneCurve] are 0-1; Core
     * Image gives five. A null field is a filter that was not suggested.
     */
    data class Reading(
        val toneCurve: List<Pair<Double, Double>>? = null,
        val highlightAmount: Double? = null,
        val shadowAmount: Double? = null,
        val vibrance: Double? = null,
    )

    fun suggest(image: RgbImage, blacksFadedByDesign: Boolean, reading: Reading = Reading()): Suggestion {
        val stats = measure(image)
        val deltas = LinkedHashMap<String, Double>()

        fun linear(x: Double): Double = if (x <= 0.04045) x / 12.92 else ((x + 0.055) / 1.055).pow(2.4)

        // Tones. The auto-enhance curve, when there is one, is the heart of what
        // the wand does - it stretches the blacks and lifts the upper tones in a
        // way the sliders could not reproduce. So the curve itself is offered,
        // and kept as slider changes only for when Master is already a preset's.
        var curveAsSliders = LinkedHashMap<String, Double>()
        var autoCurve: List<LightroomPreset.Point>? = null
        val curve = reading.toneCurve
        if (curve != null && curve.size == 5) {
            autoCurve = curve.map { (x, y) ->
                LightroomPreset.Point(swiftMin(swiftMax(x, 0.0), 1.0) * 255, swiftMin(swiftMax(y, 0.0), 1.0) * 255)
            }
            val middle = curve[2]
            if (middle.first > 0.05 && middle.second > 0.02) {
                curveAsSliders["LumiereExposure"] =
                    swiftClamp(log2(linear(middle.second) / linear(middle.first)), -1.2, 1.2)
            }
            val slope = (curve[3].second - curve[1].second) / swiftMax(curve[3].first - curve[1].first, 0.01)
            curveAsSliders["Contrast2012"] = swiftClamp((slope - 1) * 110, -30.0, 40.0)
            if (!blacksFadedByDesign) {
                curveAsSliders["Blacks2012"] = swiftClamp(-curve[0].first * 400, -40.0, 0.0)
            }
        } else {
            // No analysis: the picture's own spread of tones decides.
            if (stats.p50 > 0.02) {
                deltas["LumiereExposure"] = swiftClamp(log2(linear(0.46) / linear(stats.p50)) * 0.75, -1.0, 1.0)
            }
            deltas["Contrast2012"] = swiftClamp((0.62 - (stats.p90 - stats.p10)) * 80, -20.0, 30.0)
            deltas["Whites2012"] = swiftClamp((0.96 - stats.p99) * 150, -40.0, 40.0)
            if (!blacksFadedByDesign) {
                deltas["Blacks2012"] = swiftClamp((0.03 - stats.p01) * 180, -40.0, 30.0)
            }
        }

        // Shadows and highlights: the analysis's, which knows where faces are.
        val highlight = reading.highlightAmount
        if (highlight != null) {
            deltas["Highlights2012"] = swiftClamp((highlight - 1) * 120, -60.0, 0.0)
        } else if (stats.p99 > 0.985) {
            deltas["Highlights2012"] = -25.0
        }
        val shadow = reading.shadowAmount
        if (shadow != null) {
            deltas["Shadows2012"] = swiftClamp(shadow * 70, 0.0, 60.0)
        } else if (stats.p10 < 0.08) {
            deltas["Shadows2012"] = 20.0
        }

        // Colour: the analysis's vibrance, or more for a dull picture.
        val vibrance = reading.vibrance
        if (vibrance != null) {
            deltas["Vibrance"] = swiftClamp(vibrance * 100, -30.0, 40.0)
        } else if (stats.meanSaturation < 0.28) {
            deltas["Vibrance"] = swiftClamp((0.28 - stats.meanSaturation) * 150, 0.0, 30.0)
        }

        // White balance, very gently, and only from what is really grey: light
        // wood and skin are warm by nature, and a first version cooled a desk
        // photograph for it. Only near-colourless pixels count, and only many.
        var temperature = 0.0
        if (stats.neutralShare > 0.12) {
            temperature = swiftClamp(-(stats.neutralRed - stats.neutralBlue) * 1.2, -0.08, 0.08)
            if (abs(temperature) < 0.02) temperature = 0.0
        }

        // Small changes are noise: leave them out, so the summary is what matters.
        fun significant(values: Map<String, Double>): LinkedHashMap<String, Double> =
            values.filterTo(LinkedHashMap<String, Double>()) { (key, value) ->
                abs(value) >= (if (key == "LumiereExposure") 0.05 else 2.0)
            }
        val kept = significant(deltas)
        curveAsSliders = significant(curveAsSliders)

        val words = ArrayList<String>()
        if (autoCurve != null) words.add(L.t("Tone curve"))
        for ((key, label) in LABELS) {
            val value = kept[key] ?: continue
            words.add(if (key == "LumiereExposure") String.format(Locale.US, "%s %+.1f", L.t(label), value)
            else String.format(Locale.US, "%s %+.0f", L.t(label), value))
        }
        if (temperature != 0.0) words.add(if (temperature > 0) L.t("Warmer") else L.t("Cooler"))

        return Suggestion(deltas = kept, curve = autoCurve, curveAsSliders = curveAsSliders,
            temperature = temperature,
            summary = if (words.isEmpty()) L.t("Already looks its best") else words.joinToString(" · "))
    }

    /** The sliders the summary names, in the order it names them. */
    private val LABELS = listOf(
        "LumiereExposure" to "Exposure", "Contrast2012" to "Contrast", "Highlights2012" to "Highlights",
        "Shadows2012" to "Shadows", "Whites2012" to "Whites", "Blacks2012" to "Blacks", "Vibrance" to "Vibrance",
    )

    // The picture's own numbers

    private class Stats(
        val p01: Double = 0.0, val p10: Double = 0.0, val p50: Double = 0.5,
        val p90: Double = 1.0, val p99: Double = 1.0,
        val meanSaturation: Double = 0.3,
        val neutralShare: Double = 0.0,
        val neutralRed: Double = 0.0, val neutralBlue: Double = 0.0,
    )

    /**
     * The iPhone draws the picture 128 pixels wide into an 8-bit sRGB context
     * and reads it back. Here: an area-average to the same size - Core Graphics
     * filters when it shrinks, unlike Core Image's transform - then the same
     * rounding to 255 levels.
     */
    private fun measure(image: RgbImage): Stats {
        if (image.width < 1 || image.height < 1) return Stats()
        val width = 128
        val height = maxOf(1, (image.height.toDouble() * width.toDouble() / maxOf(image.width, 1).toDouble()).toInt())
        val small = areaAverage(image, width, height)

        val lightness = DoubleArray(width * height)
        var saturation = 0.0
        var neutral = 0
        var red = 0.0
        var blue = 0.0
        for (i in 0 until width * height) {
            val r = byte(small[i * 3]) / 255.0
            val g = byte(small[i * 3 + 1]) / 255.0
            val b = byte(small[i * 3 + 2]) / 255.0
            val l = 0.2126 * r + 0.7152 * g + 0.0722 * b
            lightness[i] = l
            val high = swiftMax(r, g, b)
            val low = swiftMin(r, g, b)
            val s = if (high > 1e-6) (high - low) / high else 0.0
            saturation += s
            if (s < 0.12 && l > 0.25 && l < 0.9) {
                neutral += 1
                red += r
                blue += b
            }
        }
        lightness.sort()
        fun percentile(q: Double): Double = lightness[(q * (lightness.size - 1)).toInt()]
        return Stats(
            p01 = percentile(0.01),
            p10 = percentile(0.10),
            p50 = percentile(0.50),
            p90 = percentile(0.90),
            p99 = percentile(0.99),
            meanSaturation = saturation / lightness.size,
            neutralShare = neutral.toDouble() / lightness.size,
            neutralRed = if (neutral > 0) red / neutral else 0.0,
            neutralBlue = if (neutral > 0) blue / neutral else 0.0,
        )
    }

    /**
     * The picture at [width] x [height], each pixel the mean of the source
     * area it covers, partly covered pixels weighted by how much of them.
     */
    private fun areaAverage(image: RgbImage, width: Int, height: Int): FloatArray {
        val out = FloatArray(width * height * 3)
        val scaleX = image.width.toDouble() / width
        val scaleY = image.height.toDouble() / height
        for (row in 0 until height) {
            val top = row * scaleY
            val bottom = (row + 1) * scaleY
            for (column in 0 until width) {
                val left = column * scaleX
                val right = (column + 1) * scaleX
                var r = 0.0
                var g = 0.0
                var b = 0.0
                var total = 0.0
                var y = top.toInt()
                while (y < bottom && y < image.height) {
                    val wy = minOf(bottom, y + 1.0) - maxOf(top, y.toDouble())
                    var x = left.toInt()
                    while (x < right && x < image.width) {
                        val w = wy * (minOf(right, x + 1.0) - maxOf(left, x.toDouble()))
                        if (w > 0) {
                            r += image[x, y, 0] * w
                            g += image[x, y, 1] * w
                            b += image[x, y, 2] * w
                            total += w
                        }
                        x++
                    }
                    y++
                }
                val o = (row * width + column) * 3
                if (total > 0) {
                    out[o] = (r / total).toFloat()
                    out[o + 1] = (g / total).toFloat()
                    out[o + 2] = (b / total).toFloat()
                }
            }
        }
        return out
    }

    /** A value as an 8-bit channel holds it, rounded to the nearest of 255 levels. */
    private fun byte(v: Float): Int = (v.coerceIn(0f, 1f) * 255f + 0.5f).toInt()
}
