package com.lucasmoreau.kaona.render

/**
 * A five-point tone curve, the stand-in for Core Image's CIToneCurve: a smooth
 * curve through the points that never overshoots them (monotone cubic,
 * Fritsch-Carlson), flat beyond the ends. Sampled into a table for the GPU.
 */
class ToneCurve(xs: FloatArray, ys: FloatArray) {
    private val x = xs.copyOf()
    private val y = ys.copyOf()
    private val tangents = FloatArray(x.size)

    init {
        require(x.size == y.size && x.size >= 2)
        val n = x.size
        val slopes = FloatArray(n - 1) { (y[it + 1] - y[it]) / (x[it + 1] - x[it]).coerceAtLeast(1e-6f) }
        tangents[0] = slopes[0]
        tangents[n - 1] = slopes[n - 2]
        for (i in 1 until n - 1) {
            tangents[i] = if (slopes[i - 1] * slopes[i] <= 0f) 0f else (slopes[i - 1] + slopes[i]) / 2f
        }
        for (i in 0 until n - 1) {
            if (slopes[i] == 0f) {
                tangents[i] = 0f
                tangents[i + 1] = 0f
                continue
            }
            val a = tangents[i] / slopes[i]
            val b = tangents[i + 1] / slopes[i]
            val h = a * a + b * b
            if (h > 9f) {
                val t = 3f / kotlin.math.sqrt(h)
                tangents[i] = t * a * slopes[i]
                tangents[i + 1] = t * b * slopes[i]
            }
        }
    }

    fun evaluate(value: Float): Float {
        if (value <= x.first()) return y.first()
        if (value >= x.last()) return y.last()
        var i = 0
        while (i < x.size - 2 && value > x[i + 1]) i++
        val h = x[i + 1] - x[i]
        val t = (value - x[i]) / h
        val t2 = t * t
        val t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * y[i] + (t3 - 2 * t2 + t) * h * tangents[i] +
            (-2 * t3 + 3 * t2) * y[i + 1] + (t3 - t2) * h * tangents[i + 1]
    }

    fun table(size: Int = 256): FloatArray = FloatArray(size) { evaluate(it / (size - 1f)) }

    companion object {
        fun of(vararg points: Float): ToneCurve {
            require(points.size % 2 == 0)
            return ToneCurve(FloatArray(points.size / 2) { points[it * 2] },
                FloatArray(points.size / 2) { points[it * 2 + 1] })
        }

        /** Halation's two bands, from the iPhone's `applyHalation`. */
        val HALATION_CORE = of(0f, 0f, 0.62f, 0f, 0.80f, 0.18f, 0.92f, 0.62f, 1f, 1f)
        val HALATION_DIFFUSE = of(0f, 0f, 0.38f, 0f, 0.60f, 0.14f, 0.82f, 0.48f, 1f, 1f)

        /**
         * Where black sits, from `applyBlackPoint`. A lift raises black and
         * compresses the lower half towards it; a crush folds the shadows into
         * black. The upper half is left alone either way.
         */
        fun blackPoint(amount: Float): ToneCurve {
            val shift = amount.coerceIn(-0.4f, 0.4f)
            return if (shift > 0) {
                of(0f, shift,
                    0.25f, minOf(0.25f + shift * 0.80f, 0.95f),
                    0.50f, minOf(0.50f + shift * 0.35f, 0.97f),
                    0.75f, 0.75f, 1f, 1f)
            } else {
                val depth = -shift
                of(0f, 0f,
                    0.25f, maxOf(0f, 0.25f - depth * 0.85f),
                    0.50f, maxOf(0f, 0.50f - depth * 0.30f),
                    0.75f, 0.75f, 1f, 1f)
            }
        }
    }
}
