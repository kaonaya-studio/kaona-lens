package com.lucasmoreau.kaona.app

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import com.lucasmoreau.kaona.BuildConfig
import com.lucasmoreau.kaona.photos.ShotStore
import org.json.JSONArray
import java.io.File

/**
 * The Play Store screenshots, made on a phone - the iPhone's Demo, for Android.
 *
 * A photograph stands in for the camera: shown in the viewfinder through the
 * same pipeline as a camera frame, and, for the gallery, developed and filed
 * through the same path as a long exposure - the look, the library, the
 * sidecar - with the place it is said to have been taken. What the
 * screenshots show is what Kaona does to a picture, not a mock-up of it.
 *
 * Debug builds only, and off unless the app is started with `--ez demo true`.
 * The demo keeps to itself: settings of its own, from the defaults at each
 * launch; a gallery of its own; its photographs in DCIM/Kaona Demo. The phone
 * owner's settings, photographs and places are neither shown nor changed.
 * The photographs and `seed.json` are read from the app's own folder, put
 * there with run-as, which a debug build allows - tools/android-screenshots.sh
 * does it all:
 *
 *     adb push demo /data/local/tmp/kaona-demo
 *     adb shell run-as com.lucasmoreau.kaona cp -r /data/local/tmp/kaona-demo/. files/Demo/
 *     adb shell am start -S -n com.lucasmoreau.kaona/.MainActivity --ez demo true --es scene looks
 *
 * Extras: `frame` (the viewfinder's photograph), `seed` (true: files every
 * photograph listed in seed.json - once), `look` and `intensity` (the
 * viewfinder's look, a float 0...1),
 * `brush` (the eraser's radius, a float in dp), `scene` (`looks`, `manual`,
 * `gallery`, `map`, `photo`, `settings`, `pro`, `presets`, `editor-wand`,
 * `editor-curves`, `editor-colour`, `editor-erase`, `editor-erased`), `shot`
 * (which photograph of the gallery, newest first), `editorLook`, `dial`
 * (`shutter`, `iso`, `focus`) and `stroke` ("x,y;x,y;..." as fractions of the
 * photograph from its top left corner).
 */
object Demo {
    var isOn = false; private set
    var scene = ""; private set
    var shotIndex = 0; private set
    var seeding = false; private set
    var editorLook: String? = null; private set
    var dial = "shutter"; private set
    var stroke: List<Pair<Float, Float>> = emptyList(); private set
    private var frameName = "frame.jpg"
    private var folder: File? = null

    val opensEditor: Boolean get() = scene.startsWith("editor")

    fun read(intent: Intent?, context: Context) {
        if (!BuildConfig.DEBUG || intent?.getBooleanExtra("demo", false) != true) return
        isOn = true
        scene = intent.getStringExtra("scene").orEmpty()
        shotIndex = intent.getIntExtra("shot", 0)
        seeding = intent.getBooleanExtra("seed", false)
        editorLook = intent.getStringExtra("editorLook")
        dial = intent.getStringExtra("dial") ?: "shutter"
        frameName = intent.getStringExtra("frame") ?: "frame.jpg"
        stroke = intent.getStringExtra("stroke").orEmpty().split(";").mapNotNull { pair ->
            val xy = pair.split(",").mapNotNull { it.trim().toFloatOrNull() }
            if (xy.size == 2) xy[0] to xy[1] else null
        }
        folder = File(context.filesDir, "Demo")
        Prefs.useDemo(context)
        ShotStore.useDemo(context)
        // Pro, as a debug build is unless told otherwise - asked again of the demo's settings.
        com.lucasmoreau.kaona.store.Store.setSimulatesFree(false)
        // As the iPhone's launch arguments set its defaults: the look in the
        // viewfinder, the eraser's brush.
        intent.getStringExtra("look")?.let { Prefs.look = it }
        if (intent.hasExtra("intensity")) Prefs.intensity = intent.getFloatExtra("intensity", 0.7f)
        if (intent.hasExtra("brush")) {
            Prefs.store.edit().putFloat("kaona.erase.brush", intent.getFloatExtra("brush", 22f)).apply()
        }
        Diagnostics.log("demo: on, scene '$scene'" + if (seeding) ", seeding" else "")
    }

    /** The photograph in the viewfinder, at the size the camera's frames reach the pipeline. */
    fun frame(): Bitmap? = image(frameName, 1600)

    /** Decoded once, upright, in software memory so the GPU can take it. */
    fun image(name: String, maxEdge: Int): Bitmap? {
        val file = File(folder ?: return null, name)
        if (!file.exists()) {
            Diagnostics.log("demo: no $name")
            return null
        }
        return runCatching {
            ImageDecoder.decodeBitmap(ImageDecoder.createSource(file)) { decoder, info, _ ->
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                decoder.setTargetColorSpace(android.graphics.ColorSpace.get(android.graphics.ColorSpace.Named.SRGB))
                val long = maxOf(info.size.width, info.size.height)
                if (long > maxEdge) {
                    val scale = maxEdge.toFloat() / long
                    decoder.setTargetSize((info.size.width * scale).toInt(), (info.size.height * scale).toInt())
                }
            }
        }.onFailure { Diagnostics.log("demo: cannot read $name - ${it.message}") }.getOrNull()
    }

    /** One photograph to file: which look it was taken with, and where. */
    class Seed(val file: String, val look: String?, val intensity: Float?, val latitude: Double, val longitude: Double)

    fun seeds(): List<Seed> {
        val file = File(folder ?: return emptyList(), "seed.json")
        if (!file.exists()) return emptyList()
        return runCatching {
            val array = JSONArray(file.readText())
            List(array.length()) { index ->
                val item = array.getJSONObject(index)
                Seed(
                    file = item.getString("file"),
                    look = item.optString("look").takeIf { it.isNotEmpty() },
                    intensity = if (item.has("intensity")) item.getDouble("intensity").toFloat() else null,
                    latitude = item.getDouble("latitude"),
                    longitude = item.getDouble("longitude"),
                )
            }
        }.onFailure { Diagnostics.log("demo: seed.json - ${it.message}") }.getOrDefault(emptyList())
    }
}
