package com.lucasmoreau.kaona.render.preset

import kotlin.math.abs
import kotlin.math.sign
import kotlin.math.truncate

/**
 * A colour as three doubles - the iPhone code's `(Double, Double, Double)`.
 * Gamma-encoded sRGB, 0...1, unless a function says otherwise.
 */
data class Rgb(val r: Double, val g: Double, val b: Double)

// Swift's own min and max, kept so that every clamp in the ported maths falls
// out exactly as on the iPhone. They differ from Math.min/max in two corners:
// Swift's max(0, x) returns x when x is -0.0, and returns 0 - not NaN - when x
// is NaN (a NaN compares false, so the other argument wins).

/** Swift's `min(x, y)`: [y] only when it is strictly smaller. */
internal fun swiftMin(x: Double, y: Double): Double = if (y < x) y else x

/** Swift's `max(x, y)`: [y] whenever it is not smaller. */
internal fun swiftMax(x: Double, y: Double): Double = if (y >= x) y else x

/** Swift's three-argument min and max: `min(min(x, y), z)`. */
internal fun swiftMin(x: Double, y: Double, z: Double): Double = swiftMin(swiftMin(x, y), z)
internal fun swiftMax(x: Double, y: Double, z: Double): Double = swiftMax(swiftMax(x, y), z)

/** `min(high, max(low, x))`, written the way the Swift files write their clamps. */
internal fun swiftClamp(x: Double, low: Double, high: Double): Double = swiftMin(high, swiftMax(low, x))

/**
 * Swift's `Double.rounded()`: to nearest, halves away from zero (2.5 -> 3,
 * -2.5 -> -3). Not kotlin.math.round, which takes halves to even.
 */
internal fun roundedAwayFromZero(x: Double): Double {
    if (x.isNaN() || x.isInfinite()) return x
    val whole = truncate(x)
    return if (abs(x - whole) >= 0.5) whole + sign(x) else whole
}

private val DECIMAL = Regex("""[-+]?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?""")

/**
 * A number as Swift's `Double(String)` reads one written in decimal, or null.
 *
 * Stricter than toDoubleOrNull, which would also take "1.5f", "2d", "NaN" and
 * padding - none of which Swift reads as a number from an XMP attribute.
 */
internal fun parseDecimal(text: String): Double? =
    if (DECIMAL.matches(text)) text.toDoubleOrNull() else null
