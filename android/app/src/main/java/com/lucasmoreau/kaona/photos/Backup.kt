package com.lucasmoreau.kaona.photos

import android.content.Context
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.render.CubeLut
import com.lucasmoreau.kaona.render.Look
import com.lucasmoreau.kaona.render.LookCatalog
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.time.Instant
import java.time.temporal.ChronoUnit
import java.util.UUID

/**
 * Everything a person has added to the app, in one file they keep themselves:
 * their presets, their LUTs and their recipes.
 *
 * The iPhone's format, key for key, so a backup made on one phone restores on
 * the other: presets travel as their XMP, from which the LUT is rebuilt on
 * restore; a LUT imported as a cube travels as its text. Restoring adds to
 * what is there, replacing only what has the same name.
 */
object Backup {
    class NotABackup : Exception()

    class Contents(val looks: List<Item>, val recipes: List<ShotRecipe>)

    class Item(val id: String, val name: String, val xmp: String?, val cube: String?)

    /** What is in the app now, as the file's text. */
    fun make(context: Context, looks: List<Look>, recipes: List<ShotRecipe>): String {
        val items = JSONArray()
        for (look in looks.filter { it.imported }) {
            val directory = LookCatalog.importedDirectory(context)
            val xmp = File(directory, "${look.id}.xmp")
            val cube = File(directory, "${look.id}.cube")
            val item = JSONObject().put("id", look.id).put("name", look.name)
            when {
                xmp.exists() -> item.put("xmp", xmp.readText())
                cube.exists() -> item.put("cube", cube.readText())
                else -> continue
            }
            items.put(item)
        }
        val list = JSONArray()
        recipes.forEach { list.put(toIos(it)) }
        Diagnostics.log("backup: ${items.length()} looks, ${list.length()} recipes")
        return JSONObject()
            .put("version", 1)
            // Whole seconds: the iPhone reads ISO 8601 without fractions.
            .put("created", Instant.now().truncatedTo(ChronoUnit.SECONDS).toString())
            .put("looks", items)
            .put("recipes", list)
            .toString(2)
    }

    fun read(text: String): Contents {
        val json = runCatching { JSONObject(text) }.getOrNull() ?: throw NotABackup()
        val looks = json.optJSONArray("looks") ?: throw NotABackup()
        val recipes = json.optJSONArray("recipes") ?: throw NotABackup()
        return Contents(
            looks = List(looks.length()) { index ->
                val item = looks.getJSONObject(index)
                Item(item.getString("id"), item.optString("name", item.getString("id")),
                    item.optString("xmp").takeIf { item.has("xmp") && !item.isNull("xmp") },
                    item.optString("cube").takeIf { item.has("cube") && !item.isNull("cube") })
            },
            recipes = List(recipes.length()) { fromIos(recipes.getJSONObject(it)) },
        )
    }

    /**
     * Writes the looks back into the catalogue, [importPreset] rebuilding a
     * preset's LUT from its XMP. Returns how many were restored.
     */
    fun restoreLooks(context: Context, contents: Contents, importPreset: (name: String, xmp: String) -> Unit): Int {
        var restored = 0
        for (item in contents.looks) {
            // A backup file can come from anyone: a look's name that would lead
            // out of the looks' folder is not restored.
            if (!LookCatalog.isSafeName(item.id)) {
                Diagnostics.log("backup: a look whose name is not a file's, skipped")
                continue
            }
            try {
                when {
                    item.xmp != null -> {
                        importPreset(item.id, item.xmp)
                        restored++
                    }
                    item.cube != null -> {
                        // Over a look of the same name, as presets are - but
                        // never in the place of one of the app's own.
                        CubeLut.parse(item.cube)
                        val id = if (item.id in LookCatalog.bundledIds(context)) "${item.id} 2" else item.id
                        LookCatalog.importedFile(context, id, "cube").writeText(item.cube)
                        restored++
                    }
                }
            } catch (e: Exception) {
                Diagnostics.log("backup: could not restore ${item.name} - ${e.message}")
            }
        }
        return restored
    }

    /** A recipe as the iPhone's `Recipe` encodes it. */
    fun toIos(recipe: ShotRecipe): JSONObject {
        val json = JSONObject()
            .put("id", UUID.randomUUID().toString().uppercase())
            .put("name", recipe.name)
            .put("intensity", recipe.intensity.toDouble())
            .put("grain", recipe.grain.toDouble())
            .put("halation", recipe.halation.toDouble())
            .put("blackPoint", recipe.blackPoint.toDouble())
            .put("temperature", recipe.temperature.toDouble())
            .put("tint", recipe.tint.toDouble())
            .put("vignette", recipe.vignette.toDouble())
            .put("bokeh", 0.0)
            .put("lensCharacter", recipe.lens.toDouble())
        if (recipe.lookId.isNotEmpty()) json.put("lookID", recipe.lookId)
        return json
    }

    /** An iPhone recipe - or one this app wrote in its own keys. */
    fun fromIos(json: JSONObject): ShotRecipe {
        val look = when {
            json.has("lookID") && !json.isNull("lookID") -> json.getString("lookID")
            else -> json.optString("look", "")
        }
        return ShotRecipe(
            lookId = if (look.isEmpty()) "" else LookCatalog.currentId(look),
            intensity = json.optDouble("intensity", 0.7).toFloat(),
            grain = json.optDouble("grain", 0.0).toFloat(),
            halation = json.optDouble("halation", 0.0).toFloat(),
            blackPoint = json.optDouble("blackPoint", 0.0).toFloat(),
            temperature = json.optDouble("temperature", 0.0).toFloat(),
            tint = json.optDouble("tint", 0.0).toFloat(),
            vignette = json.optDouble("vignette", 0.0).toFloat(),
            lens = json.optDouble("lensCharacter", json.optDouble("lens", 0.0)).toFloat(),
            name = json.optString("name", ""),
        )
    }
}
