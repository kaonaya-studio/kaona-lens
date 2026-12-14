package com.lucasmoreau.kaona.render.preset

import com.lucasmoreau.kaona.render.CubeLut
import java.util.Formatter
import java.util.Locale

/**
 * The colour this LUT maps an input to, interpolated between grid points -
 * the iPhone's `CubeLUT.sample`.
 *
 * Trilinear, as Core Image samples a cube (and as the GPU does, corners on
 * texel centres), so a look sampled here matches the look the pipeline applies.
 * Inputs outside 0...1 are clamped to the cube's faces.
 */
fun CubeLut.sample(colour: Rgb): Rgb {
    val n = size
    val last = (n - 1).toDouble()
    val (r0, fr) = split(colour.r, n, last)
    val (g0, fg) = split(colour.g, n, last)
    val (b0, fb) = split(colour.b, n, last)
    val r1 = r0 + 1
    val g1 = g0 + 1
    val b1 = b0 + 1
    val values = data

    fun at(r: Int, g: Int, b: Int, c: Int): Double = values[((b * n + g) * n + r) * 3 + c].toDouble()

    fun channel(c: Int): Double {
        val c00 = at(r0, g0, b0, c) * (1 - fr) + at(r1, g0, b0, c) * fr
        val c10 = at(r0, g1, b0, c) * (1 - fr) + at(r1, g1, b0, c) * fr
        val c01 = at(r0, g0, b1, c) * (1 - fr) + at(r1, g0, b1, c) * fr
        val c11 = at(r0, g1, b1, c) * (1 - fr) + at(r1, g1, b1, c) * fr
        val c0 = c00 * (1 - fg) + c10 * fg
        val c1 = c01 * (1 - fg) + c11 * fg
        return c0 * (1 - fb) + c1 * fb
    }
    return Rgb(channel(0), channel(1), channel(2))
}

/** The lower grid index along one axis and the fraction past it. */
private fun split(v: Double, n: Int, last: Double): Pair<Int, Double> {
    val x = swiftMin(swiftMax(v, 0.0), 1.0) * last
    val i = minOf(x.toInt(), n - 2)
    return Pair(i, x - i)
}

/**
 * This LUT as `.cube` text, red varying fastest, as the format requires - the
 * iPhone's `CubeLUT.cubeText(title:)`, line for line.
 *
 * Six decimals in the C locale, whatever the phone's language: a French
 * locale would otherwise write "0,500000" and no reader would take the file.
 */
fun CubeLut.toCubeText(title: String): String {
    val count = size * size * size
    val text = StringBuilder(count * 28 + 64)
    text.append("TITLE \"").append(title).append("\"\n")
    text.append("LUT_3D_SIZE ").append(size).append('\n')
    val out = Formatter(text, Locale.US)
    for (i in 0 until count) {
        // Swift passes each Float to %f as a Double; so does this.
        out.format("%.6f %.6f %.6f\n",
            data[i * 3].toDouble(), data[i * 3 + 1].toDouble(), data[i * 3 + 2].toDouble())
    }
    return text.toString()
}
