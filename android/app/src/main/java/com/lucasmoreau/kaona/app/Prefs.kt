package com.lucasmoreau.kaona.app

import android.content.Context
import android.content.SharedPreferences
import androidx.core.content.edit
import kotlin.properties.ReadWriteProperty
import kotlin.reflect.KProperty

/**
 * Every setting that survives a relaunch, under the iPhone's keys and with its
 * defaults - a look and a black point are a photographer's setup, not a
 * per-session accident.
 */
object Prefs {
    private lateinit var prefs: SharedPreferences

    /**
     * The type each setting is kept in - s, f, i or b - by key. A value that
     * comes from the account (account/AccountSync.kt) is written only under a
     * key listed here, in that type: read back in another, it would crash.
     */
    val types = HashMap<String, Char>()

    fun init(context: Context) {
        prefs = context.getSharedPreferences("kaona", Context.MODE_PRIVATE)
    }

    /**
     * The demo's own settings, back to the defaults at every launch - as the
     * iPhone's screenshots start from a fresh Simulator - so a screenshot
     * never shows the phone owner's night mode or flash, and never changes them.
     */
    fun useDemo(context: Context) {
        prefs = context.getSharedPreferences("kaona-demo", Context.MODE_PRIVATE)
        prefs.edit(commit = true) { clear() }
    }

    val store: SharedPreferences get() = prefs

    // Capture: the look and what goes with it.
    /** "" is Neutral; Mémoire by default, as on the iPhone. */
    /** The suite's Sounds switch (Kaona Kit, KaonaSounds): "off" mutes. Not carried by the account. */
    var sounds by string(KaonaSounds.KEY, "on")
    /** The sound types switched off, as JSON ('["click"]'), the web kit's format. Not carried by the account. */
    var mutedSoundGroups by string(KaonaSounds.MUTED_KEY, "[]")
    var look by string("kaona.look", "memoire")
    var intensity by float("kaona.intensity", 0.7f)
    var grain by float("kaona.grain", 0f)
    var halation by float("kaona.halation", 0f)
    var blackPoint by float("kaona.blackPoint", 0f)
    var temperature by float("kaona.temperature", 0f)
    var tint by float("kaona.tint", 0f)
    var vignette by float("kaona.vignette", 0f)
    var lens by float("kaona.lens", 0f)
    var aspect by string("kaona.aspect", "4:3")
    var exposureBias by float("kaona.exposureBias", 0f)
    var timer by int("kaona.timer", 0)
    var grid by boolean("kaona.grid", false)
    var zebras by boolean("kaona.zebras", false)
    var peaking by boolean("kaona.peaking", false)
    var histogram by boolean("kaona.histogram", false)
    var night by boolean("kaona.night", false)
    var raw by boolean("kaona.raw", false)
    var flash by int("kaona.flash", 0)
    var activeRecipe by string("kaona.activeRecipe", "")

    // What the shutter writes.
    var saveNeutral by boolean("kaona.save.neutral", false)
    var saveLooked by boolean("kaona.save.looked", false)
    var saveFull by boolean("kaona.save.full", true)
    var saveCompressed by boolean("kaona.save.compressed", false)

    // Video.
    var videoQuality by string("kaona.video.quality", "FHD")
    var videoFps by int("kaona.video.fps", 30)
    var videoStabilisation by boolean("kaona.video.stabilisation", true)
    /** One frame kept in this many: 1 is normal speed, above it a time-lapse. */
    var videoLapse by int("kaona.video.lapse", 1)

    // Settings screen.
    var jpegQuality by float("kaona.settings.jpegQuality", 0.95f)
    var sessionLimit by int("kaona.settings.sessionLimit", 20)
    var previewEdge by int("kaona.settings.previewEdge", 1600)
    var location by boolean("kaona.settings.location", true)
    var mirrorSelfies by boolean("kaona.settings.mirrorSelfies", true)
    var scanQR by boolean("kaona.settings.scanQR", true)
    var adaptivePresets by boolean("kaona.settings.adaptivePresets", true)
    /** How bright a stacked frame is lifted to, as mean luminance. */
    var nightTarget by float("kaona.settings.nightTarget", 0.38f)

    /** Removes every kaona.* key, capture settings included, as the iPhone's reset does. */
    /** Every setting back to its default. Recipes are the person's work, not settings: kept, as the iPhone keeps its file. */
    fun resetAll() {
        prefs.edit {
            prefs.all.keys.filter { it.startsWith("kaona.") && it != "kaona.recipes" }.forEach { remove(it) }
        }
    }

    private fun string(key: String, default: String) = object : ReadWriteProperty<Any, String> {
        init { types[key] = 's' }
        override fun getValue(thisRef: Any, property: KProperty<*>) = prefs.getString(key, default) ?: default
        override fun setValue(thisRef: Any, property: KProperty<*>, value: String) = prefs.edit { putString(key, value) }
    }

    private fun float(key: String, default: Float) = object : ReadWriteProperty<Any, Float> {
        init { types[key] = 'f' }
        override fun getValue(thisRef: Any, property: KProperty<*>) = prefs.getFloat(key, default)
        override fun setValue(thisRef: Any, property: KProperty<*>, value: Float) = prefs.edit { putFloat(key, value) }
    }

    private fun int(key: String, default: Int) = object : ReadWriteProperty<Any, Int> {
        init { types[key] = 'i' }
        override fun getValue(thisRef: Any, property: KProperty<*>) = prefs.getInt(key, default)
        override fun setValue(thisRef: Any, property: KProperty<*>, value: Int) = prefs.edit { putInt(key, value) }
    }

    private fun boolean(key: String, default: Boolean) = object : ReadWriteProperty<Any, Boolean> {
        init { types[key] = 'b' }
        override fun getValue(thisRef: Any, property: KProperty<*>) = prefs.getBoolean(key, default)
        override fun setValue(thisRef: Any, property: KProperty<*>, value: Boolean) = prefs.edit { putBoolean(key, value) }
    }
}
