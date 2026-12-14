package com.lucasmoreau.kaona.render.preset

import android.content.Context
import com.lucasmoreau.kaona.render.AdaptiveScale
import com.lucasmoreau.kaona.render.RgbImage
import java.util.Locale
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.log2
import kotlin.math.pow

/**
 * How one photograph is brought to a common starting point before a preset.
 *
 * Per channel, in the gamma-encoded space the pipeline works in: a gain that
 * carries both the exposure correction and the white balance, then a levels
 * stretch from [black] to [white]. Small on purpose - it corrects what would
 * throw a preset off, not the photograph's character.
 */
data class AdaptiveCorrection(
    val red: Float = 1f,
    val green: Float = 1f,
    val blue: Float = 1f,
    val black: Float = 0f,
    val white: Float = 1f,
) {
    val isIdentity: Boolean
        get() = abs(red - 1f) < 0.002f && abs(green - 1f) < 0.002f && abs(blue - 1f) < 0.002f &&
            black < 0.002f && white > 0.998f

    /**
     * Part of the way towards another correction - for the viewfinder, which
     * follows the scene smoothly instead of jumping with every frame.
     */
    fun moved(toward: AdaptiveCorrection, by: Float): AdaptiveCorrection {
        fun mix(a: Float, b: Float): Float = a + (b - a) * by
        return AdaptiveCorrection(red = mix(red, toward.red), green = mix(green, toward.green),
            blue = mix(blue, toward.blue), black = mix(black, toward.black), white = mix(white, toward.white))
    }

    val summary: String
        get() = String.format(Locale.US, "gain %.3f/%.3f/%.3f levels %.3f-%.3f",
            red.toDouble(), green.toDouble(), blue.toDouble(), black.toDouble(), white.toDouble())

    /**
     * The correction as the GPU applies it - the iPhone's CIColorMatrix then
     * CIColorClamp: `clamp(c * scale + bias, 0, 1)` per channel, with
     * `span = max(white - black, 0.5)`, `scale = gain / span`, `bias = -black / span`.
     *
     * Null for the identity, which the iPhone skips altogether (no clamp either).
     */
    fun scale(): AdaptiveScale? {
        if (isIdentity) return null
        // The span in Float, as Swift computes it from the Float fields; the
        // divisions in Double, as CGFloat does them.
        val span = maxOf(white - black, 0.5f).toDouble()
        val bias = -black.toDouble() / span
        return AdaptiveScale((red / span).toFloat(), (green / span).toFloat(), (blue / span).toFloat(),
            bias.toFloat())
    }
}

/**
 * The adaptive base: why a preset looks right on one photograph and wrong on
 * the next, and what is done about it.
 *
 * A Lightroom preset is a set of moves made on one particular photograph.
 * Applied to a darker, warmer or flatter picture, the same moves land somewhere
 * else. Lightroom leaves that to the photographer, who corrects the base first;
 * this does that first step automatically, for every photograph and every
 * viewfinder frame: the middle tones towards a common brightness, a colour cast
 * out of what should be grey, and the black and white points set.
 *
 * Pure CPU work on [RgbImage]s - cheap (a 64-pixel copy), callable on any thread.
 */
object AdaptiveBase {

    /** The Settings switch, under the iPhone's key. On when never set. */
    const val SETTING_KEY = "kaona.settings.adaptivePresets"

    data class Stats(
        val p01: Double = 0.0,
        val p50: Double = 0.46,
        val p99: Double = 1.0,
        val neutralShare: Double = 0.0,
        val neutral: Rgb = Rgb(0.5, 0.5, 0.5),
    )

    /**
     * The tones and the neutral colour of an image, from a copy 64 pixels on
     * its long side. Null for an image of one pixel or less across.
     *
     * The iPhone has Core Image scale the frame (bilinear, one sample per
     * output pixel - no averaging) and read it back as 8-bit RGBA. This does
     * the same on the CPU: the same sample positions, Core Image's bottom-up
     * rows included, and the same rounding to 255 levels.
     */
    fun measure(image: RgbImage): Stats? {
        val sourceWidth = image.width.toDouble()
        val sourceHeight = image.height.toDouble()
        if (!(sourceWidth > 1 && sourceHeight > 1)) return null
        val side = 64
        val scale = side / maxOf(sourceWidth, sourceHeight)
        val width = maxOf(1, (sourceWidth * scale).toInt())
        val height = maxOf(1, (sourceHeight * scale).toInt())

        val lightness = DoubleArray(width * height)
        var count = 0
        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        val pixel = FloatArray(3)
        var k = 0
        for (row in 0 until height) {
            // Core Image counts rows from the bottom; this row, read from the
            // top, is its row height - 1 - row.
            val y = sourceHeight - (height - 1 - row + 0.5) / scale
            for (column in 0 until width) {
                bilinear(image, (column + 0.5) / scale, y, pixel)
                val r = byte(pixel[0]) / 255.0
                val g = byte(pixel[1]) / 255.0
                val b = byte(pixel[2]) / 255.0
                val l = 0.2126 * r + 0.7152 * g + 0.0722 * b
                lightness[k++] = l
                val high = swiftMax(r, g, b)
                val low = swiftMin(r, g, b)
                val saturation = if (high > 1e-6) (high - low) / high else 0.0
                // What should be grey: colourless, and neither black nor clipped.
                if (saturation < 0.15 && l > 0.2 && l < 0.92) {
                    count += 1
                    sumR += r
                    sumG += g
                    sumB += b
                }
            }
        }
        lightness.sort()
        fun percentile(q: Double): Double = lightness[(q * (lightness.size - 1)).toInt()]
        return Stats(
            p01 = percentile(0.01),
            p50 = percentile(0.50),
            p99 = percentile(0.99),
            neutralShare = count.toDouble() / lightness.size,
            neutral = if (count > 0) Rgb(sumR / count, sumG / count, sumB / count) else Rgb(0.5, 0.5, 0.5),
        )
    }

    /** The correction those numbers call for. */
    fun correction(stats: Stats): AdaptiveCorrection {
        fun linear(x: Double): Double = if (x <= 0.04045) x / 12.92 else ((x + 0.055) / 1.055).pow(2.4)

        // The middle towards a common brightness - most of the way, not all of
        // it: a dusk photograph should stay a dusk photograph. Night scenes are
        // left darker still, and a small difference is left alone entirely.
        var stops = 0.0
        if (stats.p50 > 0.01) {
            stops = log2(linear(0.46) / linear(stats.p50))
            stops *= if (stats.p50 < 0.12) 0.4 else 0.7
            stops = swiftClamp(stops, -0.9, 0.9)
            if (abs(stops) < 0.15) stops = 0.0
        }
        val exposure = 2.0.pow(stops / 2.2)

        // A cast out of what should be grey, when there is enough of it to trust.
        var gainR = 1.0
        var gainG = 1.0
        var gainB = 1.0
        if (stats.neutralShare > 0.06) {
            val n = stats.neutral
            val y = 0.2126 * n.r + 0.7152 * n.g + 0.0722 * n.b
            fun gain(c: Double): Double = swiftClamp(1 + (y / swiftMax(c, 0.01) - 1) * 0.6, 0.92, 1.08)
            gainR = gain(n.r)
            gainG = gain(n.g)
            gainB = gain(n.b)
        }

        // Black and white points, gently: a washed-out frame gets some depth
        // back, one that does not reach white is eased towards it. Gently,
        // because most presets bring a strong curve of their own.
        val black = swiftClamp((stats.p01 * exposure - 0.015) * 0.5, 0.0, 0.035)
        val top = stats.p99 * exposure
        val white = if (top < 0.95) swiftClamp(1 - (0.95 - top) * 0.4, 0.93, 1.0) else 1.0

        return AdaptiveCorrection(red = (exposure * gainR).toFloat(), green = (exposure * gainG).toFloat(),
            blue = (exposure * gainB).toFloat(), black = black.toFloat(), white = white.toFloat())
    }

    /**
     * Measured and worked out in one go - the iPhone's
     * `RenderPipeline.adaptiveCorrection(forBase:)`. [base] is the picture after
     * its source stage (house curve for raw, none for a rendered frame), before
     * white balance and look.
     */
    fun correction(base: RgbImage): AdaptiveCorrection? = measure(base)?.let { correction(it) }

    /** The correction applied on the CPU, as the GPU does it (see [AdaptiveCorrection.scale]). */
    fun apply(image: RgbImage, correction: AdaptiveCorrection): RgbImage {
        val scale = correction.scale() ?: return image
        val source = image.data
        val out = FloatArray(source.size)
        for (i in 0 until image.width * image.height) {
            out[i * 3] = (source[i * 3] * scale.r + scale.bias).coerceIn(0f, 1f)
            out[i * 3 + 1] = (source[i * 3 + 1] * scale.g + scale.bias).coerceIn(0f, 1f)
            out[i * 3 + 2] = (source[i * 3 + 2] * scale.b + scale.bias).coerceIn(0f, 1f)
        }
        return RgbImage(image.width, image.height, out)
    }

    /** The Settings switch, read from the "kaona" preferences CameraViewModel keeps. */
    fun isEnabled(context: Context): Boolean = try {
        context.getSharedPreferences("kaona", Context.MODE_PRIVATE).getBoolean(SETTING_KEY, true)
    } catch (e: ClassCastException) {
        true // Something other than a switch under that key: as if never set, like the iPhone.
    }

    /**
     * Whether a look gets an adaptive base: Lightroom presets, which were made on
     * someone else's photograph. This app's own looks were fitted on a standard
     * rendering and need none. [enabled] is the Settings switch - [isEnabled].
     */
    fun applies(isPreset: Boolean, enabled: Boolean): Boolean = enabled && isPreset

    /** A colour at a point between pixel centres, edges held - Core Image's linear sampler. */
    private fun bilinear(image: RgbImage, x: Double, y: Double, out: FloatArray) {
        val fx = x - 0.5
        val fy = y - 0.5
        val x0 = floor(fx)
        val y0 = floor(fy)
        val tx = (fx - x0).toFloat()
        val ty = (fy - y0).toFloat()
        val lastX = image.width - 1
        val lastY = image.height - 1
        val left = x0.toInt().coerceIn(0, lastX)
        val right = (x0.toInt() + 1).coerceIn(0, lastX)
        val upper = y0.toInt().coerceIn(0, lastY)
        val lower = (y0.toInt() + 1).coerceIn(0, lastY)
        for (c in 0 until 3) {
            val a = image[left, upper, c] * (1 - tx) + image[right, upper, c] * tx
            val b = image[left, lower, c] * (1 - tx) + image[right, lower, c] * tx
            out[c] = a * (1 - ty) + b * ty
        }
    }

    /** A value as an 8-bit channel holds it, rounded to the nearest of 255 levels. */
    private fun byte(v: Float): Int = (v.coerceIn(0f, 1f) * 255f + 0.5f).toInt()
}
