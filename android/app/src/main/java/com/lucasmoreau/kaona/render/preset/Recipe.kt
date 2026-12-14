package com.lucasmoreau.kaona.render.preset

import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale
import java.util.UUID
import kotlin.math.abs

/**
 * A named rendering: everything that decides how a frame looks, and nothing
 * that decides what is in it - the iPhone's `Recipe`, with its JSON.
 *
 * Framing, resolution and capture format are deliberately absent: recalling a
 * colour treatment must never change the aspect ratio underneath you. Exposure
 * compensation too: it belongs to the scene, not to the treatment.
 *
 * Not ported, because they are not data: `settings(resolving:)`, which builds
 * the pipeline's settings from a recipe (look found by id through
 * `LookCatalog.currentID`, `cropsToAspect` false and `bokeh` zero because both
 * were already applied to the frame, clarity/texture/dehaze taken from the
 * look's preset, then `adaptive`), and `RecipeStore`, which keeps the list as
 * pretty-printed JSON in Documents/recipes.json - [listToJson] and
 * [listFromJson] are that file's format - mapping each lookID through
 * `LookCatalog.currentID` on load and treating an unreadable file as no recipes.
 */
data class Recipe(
    val id: UUID = UUID.randomUUID(),
    val name: String,
    /** The look's id, null for Neutral. "lookID" in the JSON. */
    val lookId: String?,
    val intensity: Float,
    val grain: Float,
    val halation: Float,
    val blackPoint: Float,
    val temperature: Float,
    val tint: Float,
    /** Added after the first recipes were written, so it reads as zero for any that predate it. */
    val vignette: Float = 0f,
    val bokeh: Float = 0f,
    val lensCharacter: Float = 0f,
    /** The adaptive base the photograph was made with, if any. */
    val adaptive: AdaptiveCorrection? = null,
) {
    /**
     * One line for the history strip. Only the settings actually doing
     * something are listed: "grain 0, halation 0" would bury the two values
     * that made the photograph among nine that did nothing. English for now,
     * as the iPhone's source strings are.
     */
    fun summary(lookName: String?): String {
        val parts = mutableListOf(lookName ?: "Neutral")
        if (lookId != null) parts.add("${(intensity * 100).toInt()}%")
        if (grain > 0.005f) parts.add("grain ${(grain * 100).toInt()}")
        if (halation > 0.005f) parts.add("halation ${(halation * 100).toInt()}")
        if (bokeh > 0.005f) parts.add(String.format(Locale.US, "f/%.1f", (22f - bokeh * 20.6f).toDouble()))
        if (lensCharacter > 0.005f) parts.add("lens ${(lensCharacter * 100).toInt()}")
        if (vignette > 0.005f) parts.add("vignette ${(vignette * 100).toInt()}")
        if (abs(blackPoint) > 0.005f) parts.add("black ${signed(blackPoint * 100)}")
        if (abs(temperature) > 0.005f) parts.add("temp ${signed(temperature * 100)}")
        if (abs(tint) > 0.005f) parts.add("tint ${signed(tint * 100)}")
        return parts.joinToString(" · ")
    }

    /**
     * As the iPhone's JSONEncoder writes it: keys in sorted order, the id as an
     * upper-case UUID, nil values left out, numbers as the Floats they are
     * (0.7, not 0.699999988079071).
     */
    fun toJson(): JSONObject {
        val json = JSONObject()
        adaptive?.let { json.put("adaptive", it.toJson()) }
        json.put("blackPoint", blackPoint)
        json.put("bokeh", bokeh)
        json.put("grain", grain)
        json.put("halation", halation)
        json.put("id", id.toString().uppercase(Locale.ROOT))
        json.put("intensity", intensity)
        json.put("lensCharacter", lensCharacter)
        lookId?.let { json.put("lookID", it) }
        json.put("name", name)
        json.put("temperature", temperature)
        json.put("tint", tint)
        json.put("vignette", vignette)
        return json
    }

    companion object {
        /**
         * Reads one recipe. Throws org.json.JSONException when a setting every
         * recipe has is missing, as the iPhone's decoder refuses one; the later
         * additions - vignette, bokeh, lens, adaptive - and the id fall back to
         * their defaults instead.
         */
        fun fromJson(json: JSONObject): Recipe = Recipe(
            id = json.optString("id").takeIf { it.isNotEmpty() }
                ?.let { runCatching { UUID.fromString(it) }.getOrNull() } ?: UUID.randomUUID(),
            name = json.getString("name"),
            lookId = if (json.isNull("lookID")) null else json.getString("lookID"),
            intensity = json.getDouble("intensity").toFloat(),
            grain = json.getDouble("grain").toFloat(),
            halation = json.getDouble("halation").toFloat(),
            blackPoint = json.getDouble("blackPoint").toFloat(),
            temperature = json.getDouble("temperature").toFloat(),
            tint = json.getDouble("tint").toFloat(),
            vignette = json.optDouble("vignette", 0.0).toFloat(),
            bokeh = json.optDouble("bokeh", 0.0).toFloat(),
            lensCharacter = json.optDouble("lensCharacter", 0.0).toFloat(),
            adaptive = json.optJSONObject("adaptive")?.let { adaptiveFromJson(it) },
        )

        /** The recipes file: a pretty-printed array, as RecipeStore writes it on the iPhone. */
        fun listToJson(recipes: List<Recipe>): String {
            val array = JSONArray()
            for (recipe in recipes) array.put(recipe.toJson())
            return array.toString(2)
        }

        /** Every recipe in a recipes file; throws org.json.JSONException when it is not one. */
        fun listFromJson(text: String): List<Recipe> {
            val array = JSONArray(text)
            return List(array.length()) { fromJson(array.getJSONObject(it)) }
        }

        /** A Float as `String(format: "%+.0f")` writes it. */
        private fun signed(value: Float): String = String.format(Locale.US, "%+.0f", value.toDouble())
    }
}

/** An adaptive correction as the iPhone encodes it inside a recipe. */
fun AdaptiveCorrection.toJson(): JSONObject = JSONObject()
    .put("black", black)
    .put("blue", blue)
    .put("green", green)
    .put("red", red)
    .put("white", white)

/** The reverse of [toJson]; a missing number takes the identity's value. */
fun adaptiveFromJson(json: JSONObject): AdaptiveCorrection = AdaptiveCorrection(
    red = json.optDouble("red", 1.0).toFloat(),
    green = json.optDouble("green", 1.0).toFloat(),
    blue = json.optDouble("blue", 1.0).toFloat(),
    black = json.optDouble("black", 0.0).toFloat(),
    white = json.optDouble("white", 1.0).toFloat(),
)
