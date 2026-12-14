package com.lucasmoreau.kaona.render

/** The framing, written for a frame held upright, as on the iPhone. */
enum class AspectRatio(val label: String, val widthOverHeight: Float) {
    FOUR_THREE("4:3", 3f / 4f),
    SQUARE("1:1", 1f),
    SIXTEEN_NINE("16:9", 9f / 16f);

    companion object {
        fun from(label: String?): AspectRatio = entries.firstOrNull { it.label == label } ?: FOUR_THREE
    }
}

/**
 * The adaptive base as the GPU applies it: each channel scaled, one bias for
 * all three, then clamped - the iPhone's CIColorMatrix with the span already
 * divided in (`scale = gain / span`, `bias = -black / span`).
 */
class AdaptiveScale(val r: Float, val g: Float, val b: Float, val bias: Float)

/**
 * Everything one render is made with - the iPhone's `RenderPipeline.Settings`.
 *
 * [lut] overrides the look's own table: the editor bakes the look and every
 * slider into one table, and [lutKey] names that bake so the GPU uploads it
 * once rather than on every frame.
 */
data class RenderSettings(
    val look: Look? = null,
    val intensity: Float = 1f,
    val grain: Float = 0f,
    val halation: Float = 0f,
    val blackPoint: Float = 0f,
    val aspect: AspectRatio = AspectRatio.FOUR_THREE,
    val cropsToAspect: Boolean = true,
    val temperature: Float = 0f,
    val tint: Float = 0f,
    val vignette: Float = 0f,
    val lensCharacter: Float = 0f,
    /** Lightroom's spatial three, in its units (-100...100). */
    val clarity: Float = 0f,
    val texture: Float = 0f,
    val dehaze: Float = 0f,
    val adaptive: AdaptiveScale? = null,
    /**
     * Stops of exposure applied in the picture rather than by the camera - for
     * when the camera will not take a compensation, as under a night extension.
     */
    val exposure: Float = 0f,
    val lut: CubeLut? = null,
    val lutKey: String? = null,
) {
    /** The table actually applied, and the name it is cached under. */
    val table: CubeLut? get() = lut ?: look?.lut
    val tableKey: String? get() = if (lut != null) lutKey ?: "bake@${lut.hashCode()}" else look?.id

    /**
     * Clarity, texture and dehaze as the look's preset has them, when the
     * look came from a Lightroom preset - a LUT cannot carry them, so the
     * pipeline applies them around it.
     */
    fun takingDetail(): RenderSettings {
        val preset = look?.preset ?: return copy(clarity = 0f, texture = 0f, dehaze = 0f)
        return copy(
            clarity = preset.current("Clarity2012").toFloat(),
            texture = preset.current("Texture").toFloat(),
            dehaze = preset.current("Dehaze").toFloat(),
        )
    }

    /**
     * With the adaptive base measured on [base] - the photograph before its
     * look - when the look is a preset and Settings has the base on.
     */
    fun adaptedTo(base: android.graphics.Bitmap, enabled: Boolean): RenderSettings {
        if (look?.isPreset != true || !enabled) return copy(adaptive = null)
        val correction = com.lucasmoreau.kaona.render.preset.AdaptiveBase.correction(RgbImage.from(base, 256))
        return copy(adaptive = correction?.scale())
    }

    companion object {
        val NEUTRAL = RenderSettings(look = null, intensity = 0f)
    }
}

/** Viewfinder-only marks. Never asked for on anything headed for a file. */
data class Decorations(val zebras: Boolean = false, val peaking: Boolean = false) {
    companion object {
        val NONE = Decorations()
    }
}
