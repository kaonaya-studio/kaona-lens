package com.lucasmoreau.kaona.render

/**
 * A 3D look-up table read from a .cube file, as the iPhone app reads it.
 *
 * Red varies fastest, then green, then blue - which is also how a 3D texture
 * is laid out, so the values go to the GPU in the file's order. The looks
 * were fitted on gamma-encoded sRGB and are applied there, never in linear.
 */
class CubeLut(val size: Int, val data: FloatArray, val title: String?) {

    class FormatException(message: String) : Exception(message)

    companion object {
        fun parse(text: String): CubeLut {
            var size = 0
            var title: String? = null
            val values = ArrayList<Float>(33 * 33 * 33 * 3)
            for (raw in text.lineSequence()) {
                val line = raw.trim()
                if (line.isEmpty() || line.startsWith("#")) continue
                val upper = line.uppercase()
                when {
                    upper.startsWith("TITLE") -> {
                        val start = line.indexOf('"')
                        val end = line.lastIndexOf('"')
                        if (start >= 0 && end > start) title = line.substring(start + 1, end)
                    }
                    upper.startsWith("LUT_3D_SIZE") ->
                        size = line.split(Regex("\\s+")).getOrNull(1)?.toIntOrNull()
                            ?: throw FormatException("LUT_3D_SIZE without a number")
                    upper.startsWith("LUT_1D_SIZE") -> throw FormatException("1D LUTs are not looks")
                    upper.startsWith("DOMAIN_") || upper.startsWith("LUT_IN_VIDEO_RANGE") -> Unit
                    else -> {
                        val parts = line.split(Regex("\\s+"))
                        if (parts.size >= 3) {
                            for (i in 0 until 3) {
                                values.add(parts[i].toFloatOrNull()
                                    ?: throw FormatException("not a number: ${parts[i]}"))
                            }
                        }
                    }
                }
            }
            if (size < 2) throw FormatException("no LUT_3D_SIZE")
            if (values.size != size * size * size * 3) {
                throw FormatException("expected ${size * size * size} entries, found ${values.size / 3}")
            }
            return CubeLut(size, values.toFloatArray(), title?.takeIf { it.isNotBlank() })
        }
    }
}
