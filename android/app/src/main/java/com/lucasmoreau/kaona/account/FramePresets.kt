package com.lucasmoreau.kaona.account

import android.content.Context
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.app.Prefs
import com.lucasmoreau.kaona.photos.ShotRecipe
import com.lucasmoreau.kaona.render.LookCatalog
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * The presets made in Kaona Frame, brought to this phone through the same
 * Kaona ID - the iPhone's `FramePresets`, with the same rules.
 *
 * Frame keeps them as recipes - the same look and the same settings as this
 * app's - under `GET /v1/me/presets`, or, while the server has no such route,
 * in the shared settings under `kaona:presets` as a map of
 * `{ id, name, recipe, xmpText, updatedAt, deleted }`. Each becomes a recipe
 * here; one that carries a Lightroom preset (`xmpText`) also becomes a look,
 * with Pro, as importing one does.
 *
 * One way only. Nothing here ever writes to Frame's presets: they are a value
 * Frame rewrites whole, and a phone that wrote into it could undo what Frame
 * had just saved. Nor is anything deleted here because it was deleted there.
 *
 * Everything in them is untrusted - another device wrote it - and checked
 * before use: the identifier against Frame's own rule, the name as a file's
 * name (it may become one), every setting a finite number within Frame's
 * range, the look one this phone has, the preset's size. Whatever fails is
 * left out, the rest goes on.
 */
object FramePresets {
    /** One of Frame's presets, checked. */
    data class Preset(
        val id: String,
        val name: String,
        val updatedAt: Long,
        val deleted: Boolean,
        val recipe: ShotRecipe,
        /** The Lightroom preset, when Frame sent one. */
        val xmp: String?,
    )

    const val MAX_ENTRIES = 400
    const val MAX_NAME_LENGTH = 120
    const val MAX_XMP_BYTES = 64 * 1024

    private const val MANIFEST = "kaona.sync.frame"
    private val FRAME_ID = Regex("^[A-Za-z0-9_-]{1,64}$")

    // Reading.

    /**
     * Frame's presets on the account: the route when the server has it, the
     * shared setting otherwise. Never fails the synchronisation: a server that
     * does not answer is a server with no presets for now.
     */
    fun fetch(context: Context, token: String, settings: JSONObject): List<Preset> {
        val known = knownLook(context)
        try {
            return parse(JSONArray(KaonaApi.call("GET", "/v1/me/presets", token)), known)
        } catch (e: KaonaApi.Failure) {
            // 404, as Frame expects it: no route yet, the presets are in the settings.
            if (e.status != 404) Diagnostics.log("frame: presets not read - ${e.status}")
        } catch (e: Exception) {
            Diagnostics.log("frame: presets not read - ${e.message}")
        }
        return parse(settings.optJSONObject("kaona:presets")?.opt("v"), known)
    }

    /** Every acceptable preset of a list (the route's) or of a map by identifier (the setting's), at most [MAX_ENTRIES]. */
    fun parse(raw: Any?, knownLook: (String) -> Boolean): List<Preset> {
        val entries = ArrayList<Pair<String?, Any?>>()
        when (raw) {
            is JSONArray -> for (i in 0 until minOf(raw.length(), MAX_ENTRIES)) entries.add(null to raw.opt(i))
            is JSONObject -> for (key in raw.keys()) {
                if (entries.size >= MAX_ENTRIES) break
                entries.add(key to raw.opt(key))
            }
        }
        val out = HashMap<String, Preset>()
        for ((key, value) in entries) {
            val preset = (value as? JSONObject)?.let { preset(it, knownLook) } ?: continue
            // Filed under another identifier than its own: not Frame's doing.
            if (key != null && key != preset.id) continue
            val other = out[preset.id]
            if (other != null && other.updatedAt >= preset.updatedAt) continue
            out[preset.id] = preset
        }
        return out.values.sortedBy { it.id }
    }

    /** One preset, or null when anything in it is not as Frame writes it. */
    fun preset(fields: JSONObject, knownLook: (String) -> Boolean): Preset? {
        val id = fields.opt("id") as? String ?: return null
        if (!isFrameId(id)) return null
        val updatedAt = finite(fields.opt("updatedAt"))?.takeIf { it > 0 } ?: return null
        val deleted = fields.opt("deleted") as? Boolean ?: false
        val source = fields.optJSONObject("recipe") ?: fields
        // A tombstone carries no name; it is kept so a later version is known to be one.
        val name = cleanName(fields.opt("name") ?: source.opt("name")) ?: (if (deleted) id else return null)

        fun value(key: String, low: Float, high: Float, fallback: Float): Float {
            val number = finite(source.opt(key)) ?: return fallback
            return number.toFloat().coerceIn(low, high)
        }
        var look = ""
        val requested = source.opt("lookID") as? String
        if (!requested.isNullOrEmpty() && requested.length <= 64) {
            val current = LookCatalog.currentId(requested)
            if (knownLook(current)) look = current
        }
        val recipe = ShotRecipe(
            lookId = look,
            intensity = value("intensity", 0f, 1f, 1f),
            grain = value("grain", 0f, 1f, 0f),
            halation = value("halation", 0f, 1f, 0f),
            blackPoint = value("blackPoint", -0.4f, 0.4f, 0f),
            temperature = value("temperature", -1f, 1f, 0f),
            tint = value("tint", -1f, 1f, 0f),
            vignette = value("vignette", 0f, 1f, 0f),
            lens = value("lensCharacter", 0f, 1f, 0f),
            name = name,
        )
        // Too heavy, or not a Lightroom preset: the recipe alone comes.
        val xmp = (fields.opt("xmpText") as? String)
            ?.takeIf { it.isNotEmpty() && it.toByteArray(Charsets.UTF_8).size <= MAX_XMP_BYTES && it.contains("crs:") }
        return Preset(id, name, Math.round(updatedAt), deleted, recipe, xmp)
    }

    /** Frame's rule for an identifier: `^[A-Za-z0-9_-]{1,64}$`. */
    fun isFrameId(id: String): Boolean = FRAME_ID.matches(id)

    /**
     * A name usable as a recipe's and as a look file's: trimmed, at most 120
     * UTF-16 units (as Frame and the server count), no invisible character,
     * nothing a path is made of, not hidden. Refused rather than mended: a
     * name changed here would no longer be the one the other devices know.
     */
    fun cleanName(raw: Any?): String? {
        val name = (raw as? String)?.trim() ?: return null
        if (name.isEmpty() || name.length > MAX_NAME_LENGTH || name.startsWith(".") || !LookCatalog.isSafeName(name)) return null
        var i = 0
        while (i < name.length) {
            val point = name.codePointAt(i)
            when (Character.getType(point).toByte()) {
                Character.CONTROL, Character.FORMAT, Character.LINE_SEPARATOR, Character.PARAGRAPH_SEPARATOR -> return null
            }
            i += Character.charCount(point)
        }
        return name
    }

    /** A JSON number that is a number - not a boolean, not infinite. */
    private fun finite(raw: Any?): Double? = (raw as? Number)?.toDouble()?.takeIf { it.isFinite() }

    /** Whether a look of this identifier is on this phone: one of the app's, or one imported here. */
    private fun knownLook(context: Context): (String) -> Boolean {
        val bundled = LookCatalog.bundledIds(context)
        return { id -> LookCatalog.isSafeName(id) && (id in bundled || isImported(context, id)) }
    }

    private fun isImported(context: Context, name: String): Boolean =
        runCatching { LookCatalog.importedFile(context, name, "cube").exists() }.getOrDefault(false)

    // What this phone already took.

    /**
     * For each of Frame's identifiers, the version taken as a recipe and as a
     * look, and under which name: a preset is taken again only when Frame has
     * a newer one, so one deleted here stays deleted until Frame changes it.
     */
    private fun manifest(): JSONObject = runCatching { JSONObject(Prefs.store.getString(MANIFEST, "{}") ?: "{}") }.getOrDefault(JSONObject())

    private fun save(manifest: JSONObject) {
        Prefs.store.edit().putString(MANIFEST, manifest.toString()).apply()
    }

    fun forget() {
        Prefs.store.edit().remove(MANIFEST).apply()
    }

    // Recipes.

    /**
     * [recipes] with Frame's new or changed presets added, and how many. A
     * changed one replaces the recipe its earlier version became - only that
     * one, which this phone added or recognised as Frame's. A name the list
     * already has is not added twice: with the same look and settings it is
     * the same preset, brought by another phone through the account, and is
     * taken as Frame's; otherwise it is a recipe of this phone's own, which is
     * never overwritten, nor removed later. [fits] says whether a list still
     * goes to the account: past that, a preset waits for room rather than
     * pushing the person's own recipes off the account.
     */
    fun mergeRecipes(presets: List<Preset>, recipes: List<ShotRecipe>, fits: (List<ShotRecipe>) -> Boolean): Pair<List<ShotRecipe>, Int> {
        val manifest = manifest()
        var list = recipes
        var added = 0
        for (preset in presets) {
            if (preset.deleted) continue
            val entry = manifest.optJSONObject(preset.id) ?: JSONObject()
            if (entry.has("recipeAt") && entry.optLong("recipeAt") >= preset.updatedAt) continue
            val candidate = list.toMutableList()
            entry.optString("recipeName").takeIf { it.isNotEmpty() }?.let { earlier -> candidate.removeAll { it.name == earlier } }
            val existing = candidate.firstOrNull { it.name == preset.name }
            if (existing != null) {
                if (sameSettings(existing, preset.recipe)) {
                    entry.put("recipeName", preset.name)
                } else {
                    Diagnostics.log("frame: a recipe called so is already here, kept as it is")
                    entry.remove("recipeName")
                }
                list = candidate
            } else {
                candidate.add(preset.recipe)
                if (!fits(candidate)) {
                    Diagnostics.log("frame: no room left on the account for more recipes, later")
                    continue
                }
                list = candidate
                entry.put("recipeName", preset.name)
                added++
            }
            entry.put("recipeAt", preset.updatedAt)
            manifest.put(preset.id, entry)
        }
        save(manifest)
        return list to added
    }

    /** The same look and the same settings, as far as a trip through JSON keeps them. */
    private fun sameSettings(a: ShotRecipe, b: ShotRecipe): Boolean {
        val pairs = listOf(a.intensity to b.intensity, a.grain to b.grain, a.halation to b.halation,
            a.blackPoint to b.blackPoint, a.temperature to b.temperature, a.tint to b.tint,
            a.vignette to b.vignette, a.lens to b.lens)
        return LookCatalog.currentId(a.lookId) == LookCatalog.currentId(b.lookId) &&
            pairs.all { (x, y) -> kotlin.math.abs(x - y) < 0.0005f }
    }

    // Looks.

    /**
     * Makes a look of each new or changed preset that carries a Lightroom
     * preset, through the same door as one picked in a file manager. Pro's, as
     * importing is: the caller checks. Returns how many.
     */
    fun importLooks(context: Context, presets: List<Preset>): Int {
        val manifest = manifest()
        val bundled = LookCatalog.bundledIds(context)
        var made = 0
        try {
            for (preset in presets) {
                if (preset.deleted) continue
                val xmp = preset.xmp ?: continue
                val entry = manifest.optJSONObject(preset.id) ?: JSONObject()
                if (entry.has("lookAt") && entry.optLong("lookAt") >= preset.updatedAt) continue
                val earlier = entry.optString("lookName").takeIf { it.isNotEmpty() }
                entry.put("lookAt", preset.updatedAt)
                manifest.put(preset.id, entry)
                val name = preset.name
                // Never over one of the app's looks, nor over one that did not come from this preset.
                if (name in bundled || (earlier != name && isImported(context, name))) {
                    Diagnostics.log("frame: a look called so is already here, kept as it is")
                    continue
                }
                try {
                    // The name is checked to stay inside the looks' folder before anything is written.
                    val target: File = LookCatalog.importedFile(context, name, "cube")
                    if (target.parentFile?.canonicalFile != LookCatalog.importedDirectory(context).canonicalFile) continue
                    // A look its earlier version made under another name stays: it is this phone's now.
                    val (id, _) = LookCatalog.importPreset(context, name, xmp)
                    entry.put("lookName", id)
                    made++
                } catch (e: Exception) {
                    Diagnostics.log("frame: a preset could not become a look - ${e.message}")
                }
            }
        } finally {
            save(manifest)
        }
        return made
    }
}
