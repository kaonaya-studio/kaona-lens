package com.lucasmoreau.kaona.ui.editor

import com.lucasmoreau.kaona.render.eraser.EraseStroke
import com.lucasmoreau.kaona.render.preset.LightroomPreset
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.abs

/** The framings the editor offers, written for a frame held upright. */
enum class CropRatio(val label: String, val portrait: Double?) {
    ORIGINAL("Original", null),
    SQUARE("1:1", 1.0),
    FOUR_FIVE("4:5", 4.0 / 5.0),
    THREE_FOUR("3:4", 3.0 / 4.0),
    TWO_THREE("2:3", 2.0 / 3.0),
    NINE_SIXTEEN("9:16", 9.0 / 16.0);

    companion object {
        fun from(label: String?): CropRatio = entries.firstOrNull { it.label == label } ?: ORIGINAL
    }
}

/** Turns, straightening, aspect, zoom and position - the iPhone's CropState, in its units. */
data class CropState(
    /** Quarter turns, anticlockwise counted negative. */
    val turns: Int = 0,
    /** Fine straightening, in degrees, clockwise positive. */
    val straighten: Double = 0.0,
    val ratio: CropRatio = CropRatio.ORIGINAL,
    /** Null follows the photograph; true or false forces the ratio's way round. */
    val landscape: Boolean? = null,
    /** 1 is the largest frame that fits; more is tighter. */
    val scale: Double = 1.0,
    /** Where the frame sits, in source pixels from the centre - y counted upwards, as Core Image counts. */
    val shiftX: Double = 0.0,
    val shiftY: Double = 0.0,
) {
    val isIdentity: Boolean
        get() = turns % 4 == 0 && abs(straighten) < 0.01 && ratio == CropRatio.ORIGINAL &&
            scale <= 1.0001 && shiftX == 0.0 && shiftY == 0.0 && landscape == null

    fun toJson(): JSONObject {
        val json = JSONObject()
            .put("turns", turns)
            .put("straighten", straighten)
            .put("ratio", ratio.label)
            .put("scale", scale)
            .put("shift", JSONArray().put(shiftX).put(shiftY))
        landscape?.let { json.put("landscape", it) }
        return json
    }

    companion object {
        fun fromJson(json: JSONObject?): CropState {
            if (json == null) return CropState()
            val shift = json.optJSONArray("shift")
            return CropState(
                turns = json.optInt("turns", 0),
                straighten = json.optDouble("straighten", 0.0),
                ratio = CropRatio.from(json.optString("ratio")),
                landscape = if (json.has("landscape") && !json.isNull("landscape")) json.getBoolean("landscape") else null,
                scale = json.optDouble("scale", 1.0),
                shiftX = shift?.optDouble(0, 0.0) ?: 0.0,
                shiftY = shift?.optDouble(1, 0.0) ?: 0.0,
            )
        }
    }
}

/** Everything an edit consists of, for undo, for copying between photos, and to reopen it as it was left. */
data class EditState(
    val lookId: String?,
    val intensity: Float,
    val grain: Float,
    val halation: Float,
    val blackPoint: Float,
    val temperature: Float,
    val tint: Float,
    val vignette: Float,
    val lensCharacter: Float,
    val values: Map<String, Double>,
    val curves: Map<String, List<LightroomPreset.Point>>,
    val crop: CropState,
    /** Null when nothing was erased. */
    val erase: List<EraseStroke>? = null,
) {
    fun toJson(): JSONObject {
        val json = JSONObject()
            .put("intensity", intensity.toDouble())
            .put("grain", grain.toDouble())
            .put("halation", halation.toDouble())
            .put("blackPoint", blackPoint.toDouble())
            .put("temperature", temperature.toDouble())
            .put("tint", tint.toDouble())
            .put("vignette", vignette.toDouble())
            .put("lensCharacter", lensCharacter.toDouble())
            .put("crop", crop.toJson())
        lookId?.let { json.put("lookID", it) }
        val settings = JSONObject()
        for ((key, value) in values) settings.put(key, value)
        json.put("values", settings)
        val shaped = JSONObject()
        for ((channel, points) in curves) {
            shaped.put(channel, JSONArray().also { array ->
                for (point in points) array.put(JSONObject().put("x", point.x).put("y", point.y))
            })
        }
        json.put("curves", shaped)
        erase?.let { strokes -> json.put("erase", JSONArray().also { array -> strokes.forEach { array.put(it.toJson()) } }) }
        return json
    }

    companion object {
        fun fromJson(json: JSONObject): EditState {
            val values = HashMap<String, Double>()
            json.optJSONObject("values")?.let { settings ->
                for (key in settings.keys()) values[key] = settings.optDouble(key, 0.0)
            }
            val curves = HashMap<String, List<LightroomPreset.Point>>()
            json.optJSONObject("curves")?.let { shaped ->
                for (channel in shaped.keys()) {
                    val array = shaped.optJSONArray(channel) ?: continue
                    curves[channel] = List(array.length()) { index ->
                        val point = array.getJSONObject(index)
                        LightroomPreset.Point(point.getDouble("x"), point.getDouble("y"))
                    }
                }
            }
            val erase = json.optJSONArray("erase")?.let { array ->
                List(array.length()) { EraseStroke.fromJson(array.getJSONObject(it)) }
            }
            return EditState(
                lookId = if (json.has("lookID") && !json.isNull("lookID")) json.getString("lookID") else null,
                intensity = json.optDouble("intensity", 1.0).toFloat(),
                grain = json.optDouble("grain", 0.0).toFloat(),
                halation = json.optDouble("halation", 0.0).toFloat(),
                blackPoint = json.optDouble("blackPoint", 0.0).toFloat(),
                temperature = json.optDouble("temperature", 0.0).toFloat(),
                tint = json.optDouble("tint", 0.0).toFloat(),
                vignette = json.optDouble("vignette", 0.0).toFloat(),
                lensCharacter = json.optDouble("lensCharacter", 0.0).toFloat(),
                values = values,
                curves = curves,
                crop = CropState.fromJson(json.optJSONObject("crop")),
                erase = erase?.takeIf { it.isNotEmpty() },
            )
        }
    }
}
