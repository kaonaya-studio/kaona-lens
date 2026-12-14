package com.lucasmoreau.kaona.render

import kotlin.math.abs
import kotlin.math.pow
import kotlin.math.sqrt

/**
 * Temperature and tint as one 3x3 matrix, the stand-in for CITemperatureAndTint.
 *
 * The iPhone moves the *source* neutral - 6500 K minus 3000 K per unit of the
 * slider - and adapts it to 6500 K. Here the same two white points are found
 * on the daylight/blackbody locus, tint pushes along the isotherm, and a
 * Bradford adaptation between them becomes a matrix on sRGB values. Applied to
 * gamma-encoded values, as the iPhone's sRGB working space applies it.
 *
 * Positive temperature warms, positive tint goes towards magenta.
 */
object WhiteBalance {
    val IDENTITY = floatArrayOf(1f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 1f)

    /** Column-major, ready for glUniformMatrix3fv. */
    fun matrix(temperature: Float, tint: Float): FloatArray {
        if (abs(temperature) <= 0.001f && abs(tint) <= 0.001f) return IDENTITY
        val source = whitePoint((6500.0 - temperature * 3000.0).coerceIn(1700.0, 25000.0), tint * 120.0)
        val target = whitePoint(6500.0, 0.0)
        // Warming means the frame is rendered as if lit by the warmer source:
        // a neutral grey is carried from the target white to the source white.
        val adapt = bradford(target, source)
        val m = multiply(XYZ_TO_RGB, multiply(adapt, RGB_TO_XYZ))
        // Row-major m -> column-major for GL.
        return floatArrayOf(
            m[0].toFloat(), m[3].toFloat(), m[6].toFloat(),
            m[1].toFloat(), m[4].toFloat(), m[7].toFloat(),
            m[2].toFloat(), m[5].toFloat(), m[8].toFloat(),
        )
    }

    /** XYZ (Y = 1) of a correlated colour temperature, shifted by [tint] along the isotherm. */
    private fun whitePoint(kelvin: Double, tint: Double): DoubleArray {
        val t = kelvin
        // Kim et al.'s cubic fit of the Planckian locus.
        val x = when {
            t <= 4000 -> -0.2661239e9 / (t * t * t) - 0.2343589e6 / (t * t) + 0.8776956e3 / t + 0.179910
            else -> -3.0258469e9 / (t * t * t) + 2.1070379e6 / (t * t) + 0.2226347e3 / t + 0.240390
        }
        val y = when {
            t <= 2222 -> -1.1063814 * x.pow(3) - 1.34811020 * x * x + 2.18555832 * x - 0.20219683
            t <= 4000 -> -0.9549476 * x.pow(3) - 1.37418593 * x * x + 2.09137015 * x - 0.16748867
            else -> 3.0817580 * x.pow(3) - 5.87338670 * x * x + 3.75112997 * x - 0.37001483
        }
        // To CIE 1960 uv, step off the locus perpendicularly, back to xy.
        val d = -2 * x + 12 * y + 3
        var u = 4 * x / d
        var v = 6 * y / d
        if (abs(tint) > 1e-6) {
            val (nu, nv) = isothermNormal(t)
            val duv = tint / 3000.0
            u += nu * duv
            v += nv * duv
        }
        val dd = 2 * u - 8 * v + 4
        val xx = 3 * u / dd
        val yy = 2 * v / dd
        return doubleArrayOf(xx / yy, 1.0, (1 - xx - yy) / yy)
    }

    /**
     * Unit normal to the locus at [kelvin], in uv. The locus runs towards lower
     * u and v as the temperature rises, so a quarter turn of its tangent points
     * below it - towards magenta.
     */
    private fun isothermNormal(kelvin: Double): Pair<Double, Double> {
        val a = uvAt(kelvin - 10)
        val b = uvAt(kelvin + 10)
        val du = b.first - a.first
        val dv = b.second - a.second
        val length = sqrt(du * du + dv * dv).coerceAtLeast(1e-12)
        return Pair(-dv / length, du / length)
    }

    private fun uvAt(kelvin: Double): Pair<Double, Double> {
        val p = whitePointNoTint(kelvin)
        val d = p[0] + 15 * p[1] + 3 * p[2]
        return Pair(4 * p[0] / d, 6 * p[1] / d)
    }

    private fun whitePointNoTint(kelvin: Double): DoubleArray = whitePoint(kelvin, 0.0)

    private fun bradford(from: DoubleArray, to: DoubleArray): DoubleArray {
        val s = apply(BRADFORD, from)
        val d = apply(BRADFORD, to)
        val scale = doubleArrayOf(d[0] / s[0], 0.0, 0.0, 0.0, d[1] / s[1], 0.0, 0.0, 0.0, d[2] / s[2])
        return multiply(BRADFORD_INVERSE, multiply(scale, BRADFORD))
    }

    private fun apply(m: DoubleArray, v: DoubleArray) = doubleArrayOf(
        m[0] * v[0] + m[1] * v[1] + m[2] * v[2],
        m[3] * v[0] + m[4] * v[1] + m[5] * v[2],
        m[6] * v[0] + m[7] * v[1] + m[8] * v[2],
    )

    private fun multiply(a: DoubleArray, b: DoubleArray) = DoubleArray(9) { i ->
        val r = i / 3
        val c = i % 3
        a[r * 3] * b[c] + a[r * 3 + 1] * b[3 + c] + a[r * 3 + 2] * b[6 + c]
    }

    private val BRADFORD = doubleArrayOf(
        0.8951, 0.2664, -0.1614,
        -0.7502, 1.7135, 0.0367,
        0.0389, -0.0685, 1.0296,
    )
    private val BRADFORD_INVERSE = doubleArrayOf(
        0.9869929, -0.1470543, 0.1599627,
        0.4323053, 0.5183603, 0.0492912,
        -0.0085287, 0.0400428, 0.9684867,
    )
    private val RGB_TO_XYZ = doubleArrayOf(
        0.4124564, 0.3575761, 0.1804375,
        0.2126729, 0.7151522, 0.0721750,
        0.0193339, 0.1191920, 0.9503041,
    )
    private val XYZ_TO_RGB = doubleArrayOf(
        3.2404542, -1.5371385, -0.4985314,
        -0.9692660, 1.8760108, 0.0415560,
        0.0556434, -0.2040259, 1.0572252,
    )
}
