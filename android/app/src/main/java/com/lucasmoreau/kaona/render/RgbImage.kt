package com.lucasmoreau.kaona.render

import android.graphics.Bitmap
import android.graphics.Color

/**
 * A picture as plain numbers, for the work done on the CPU - analysis, the
 * eraser's fill, a LUT bake. Gamma-encoded sRGB, 0...1, three floats per pixel,
 * rows from the top. The same convention as the iPhone's `[Float]` buffers.
 */
class RgbImage(val width: Int, val height: Int, val data: FloatArray = FloatArray(width * height * 3)) {
    init {
        require(data.size == width * height * 3) { "expected ${width * height * 3} floats, got ${data.size}" }
    }

    operator fun get(x: Int, y: Int, channel: Int): Float = data[(y * width + x) * 3 + channel]

    operator fun set(x: Int, y: Int, channel: Int, value: Float) {
        data[(y * width + x) * 3 + channel] = value
    }

    fun toBitmap(): Bitmap {
        val pixels = IntArray(width * height)
        for (i in pixels.indices) {
            val r = (data[i * 3].coerceIn(0f, 1f) * 255f + 0.5f).toInt()
            val g = (data[i * 3 + 1].coerceIn(0f, 1f) * 255f + 0.5f).toInt()
            val b = (data[i * 3 + 2].coerceIn(0f, 1f) * 255f + 0.5f).toInt()
            pixels[i] = Color.argb(255, r, g, b)
        }
        return Bitmap.createBitmap(pixels, width, height, Bitmap.Config.ARGB_8888)
    }

    companion object {
        /** The bitmap's pixels, scaled first when [maxSide] asks for a smaller copy. */
        fun from(bitmap: Bitmap, maxSide: Int = 0): RgbImage {
            val source = if (maxSide > 0 && maxOf(bitmap.width, bitmap.height) > maxSide) {
                val scale = maxSide.toFloat() / maxOf(bitmap.width, bitmap.height)
                Bitmap.createScaledBitmap(bitmap, (bitmap.width * scale).toInt().coerceAtLeast(1),
                    (bitmap.height * scale).toInt().coerceAtLeast(1), true)
            } else bitmap
            val w = source.width
            val h = source.height
            val pixels = IntArray(w * h)
            source.getPixels(pixels, 0, w, 0, 0, w, h)
            val out = FloatArray(w * h * 3)
            for (i in pixels.indices) {
                val p = pixels[i]
                out[i * 3] = Color.red(p) / 255f
                out[i * 3 + 1] = Color.green(p) / 255f
                out[i * 3 + 2] = Color.blue(p) / 255f
            }
            if (source !== bitmap) source.recycle()
            return RgbImage(w, h, out)
        }
    }
}
