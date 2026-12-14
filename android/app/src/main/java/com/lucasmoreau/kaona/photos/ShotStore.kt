package com.lucasmoreau.kaona.photos

import android.content.Context
import android.net.Uri
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.app.Prefs
import org.json.JSONObject
import java.io.File

/**
 * The settings a photograph was made with: enough to re-grade it, to adopt
 * them as a recipe, or to show them in its information. Also what a named
 * recipe stores - framing and resolution are left alone, as on the iPhone.
 */
data class ShotRecipe(
    val lookId: String = "",
    val intensity: Float = 0.7f,
    val grain: Float = 0f,
    val halation: Float = 0f,
    val blackPoint: Float = 0f,
    val temperature: Float = 0f,
    val tint: Float = 0f,
    val vignette: Float = 0f,
    val lens: Float = 0f,
    val aspect: String = "4:3",
    val name: String = "",
) {
    fun toJson(): JSONObject = JSONObject()
        .put("look", lookId).put("intensity", intensity.toDouble()).put("grain", grain.toDouble())
        .put("halation", halation.toDouble()).put("blackPoint", blackPoint.toDouble())
        .put("temperature", temperature.toDouble()).put("tint", tint.toDouble())
        .put("vignette", vignette.toDouble()).put("lens", lens.toDouble())
        .put("aspect", aspect).put("name", name)

    companion object {
        fun fromJson(json: JSONObject) = ShotRecipe(
            lookId = json.optString("look", ""),
            intensity = json.optDouble("intensity", 0.7).toFloat(),
            grain = json.optDouble("grain", 0.0).toFloat(),
            halation = json.optDouble("halation", 0.0).toFloat(),
            blackPoint = json.optDouble("blackPoint", 0.0).toFloat(),
            temperature = json.optDouble("temperature", 0.0).toFloat(),
            tint = json.optDouble("tint", 0.0).toFloat(),
            vignette = json.optDouble("vignette", 0.0).toFloat(),
            lens = json.optDouble("lens", 0.0).toFloat(),
            aspect = json.optString("aspect", "4:3"),
            name = json.optString("name", ""),
        )
    }
}

/** A clip, for the gallery: what kind, and how long it plays. */
data class VideoNote(val kind: String, val duration: Double) {
    fun toJson(): JSONObject = JSONObject().put("kind", kind).put("duration", duration)

    companion object {
        fun fromJson(json: JSONObject) = VideoNote(json.optString("kind", "Video"), json.optDouble("duration", 0.0))
    }
}

/** One photograph or clip Kaona made, as the gallery knows it. */
data class Shot(
    val id: String,
    val date: Long,
    /** The photograph itself, in the library. */
    val uri: Uri,
    /** The neutral, when one was kept in the library: what the editor reopens. */
    val neutralUri: Uri? = null,
    val recipe: ShotRecipe? = null,
    /** The editor's state, when the photograph is an edit - reopened as it was left. */
    val edit: JSONObject? = null,
    val video: VideoNote? = null,
    val latitude: Double? = null,
    val longitude: Double? = null,
) {
    val isVideo: Boolean get() = video != null
    val hasLocation: Boolean get() = latitude != null && longitude != null
}

/**
 * The gallery's notes beside the library: a small neutral copy of each shot,
 * so it can be re-graded without the original, and what it was made with.
 * Kept to the session limit, newest first; a photograph deleted in the
 * gallery app is simply not shown.
 */
object ShotStore {
    private lateinit var directory: File
    private var demo = false

    fun init(context: Context) {
        directory = File(context.filesDir, "shots").apply { mkdirs() }
    }

    /**
     * The demo's gallery, apart from the real one: the owner's photographs
     * and the places they were taken stay out of the screenshots, and the
     * seeds cannot push them out of the session.
     */
    fun useDemo(context: Context) {
        directory = File(context.filesDir, "shots-demo").apply { mkdirs() }
        demo = true
    }

    /** How many shots the gallery keeps: the session limit, or every seed of the demo. */
    private val reach: Int get() = if (demo) 1000 else Prefs.sessionLimit

    fun neutralFile(id: String) = File(directory, "$id-neutral.jpg")

    fun newId(): String = System.currentTimeMillis().toString().padStart(15, '0')

    fun write(shot: Shot, neutralJpeg: ByteArray?): Shot {
        if (neutralJpeg != null) neutralFile(shot.id).writeBytes(neutralJpeg)
        val json = JSONObject()
            .put("id", shot.id).put("date", shot.date).put("uri", shot.uri.toString())
        shot.neutralUri?.let { json.put("neutralUri", it.toString()) }
        shot.recipe?.let { json.put("recipe", it.toJson()) }
        shot.edit?.let { json.put("edit", it) }
        shot.video?.let { json.put("video", it.toJson()) }
        shot.latitude?.let { json.put("latitude", it) }
        shot.longitude?.let { json.put("longitude", it) }
        File(directory, "${shot.id}-meta.json").writeText(json.toString())
        trim(reach)
        return shot
    }

    fun load(limit: Int = reach): List<Shot> {
        val metas = directory.listFiles { f -> f.name.endsWith("-meta.json") }.orEmpty()
            .sortedByDescending { it.name }
            .take(limit)
        return metas.mapNotNull { file ->
            try {
                val json = JSONObject(file.readText())
                Shot(
                    id = json.getString("id"),
                    date = json.optLong("date"),
                    uri = Uri.parse(json.getString("uri")),
                    neutralUri = json.optString("neutralUri").takeIf { it.isNotEmpty() }?.let(Uri::parse),
                    recipe = json.optJSONObject("recipe")?.let(ShotRecipe::fromJson),
                    edit = json.optJSONObject("edit"),
                    video = json.optJSONObject("video")?.let(VideoNote::fromJson),
                    latitude = if (json.has("latitude")) json.getDouble("latitude") else null,
                    longitude = if (json.has("longitude")) json.getDouble("longitude") else null,
                )
            } catch (e: Exception) {
                Diagnostics.log("shots: unreadable ${file.name}: ${e.message}")
                null
            }
        }
    }

    fun remove(id: String) {
        File(directory, "$id-meta.json").delete()
        neutralFile(id).delete()
    }

    /** Keeps the newest [limit]; the notes cannot outlive the gallery's reach. */
    fun trim(limit: Int) {
        val metas = directory.listFiles { f -> f.name.endsWith("-meta.json") }.orEmpty()
            .sortedByDescending { it.name }
        metas.drop(limit).forEach { remove(it.name.removeSuffix("-meta.json")) }
    }
}
