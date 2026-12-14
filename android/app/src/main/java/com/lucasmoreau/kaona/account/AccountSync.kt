package com.lucasmoreau.kaona.account

import android.content.Context
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.app.Prefs
import com.lucasmoreau.kaona.photos.Backup
import com.lucasmoreau.kaona.photos.ShotRecipe
import com.lucasmoreau.kaona.render.CubeLut
import com.lucasmoreau.kaona.render.LookCatalog
import com.lucasmoreau.kaona.render.LookRepository
import com.lucasmoreau.kaona.store.Store
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import kotlin.math.abs
import kotlin.math.max

/**
 * Brings this phone and its Kaona ID level: the camera's settings, the
 * recipes, and - with Pro - the looks that were imported or made here. The
 * same rules as the iPhone, on the same account, so one finds on either what
 * was set on the other.
 *
 * Only what is light. Never a photograph, never anything the camera took.
 *
 * The newest change wins, thing by thing. For every look this phone remembers
 * the time the account has for it and what its file looked like then, so a
 * file that has changed since is known to be newer, and one that is gone is
 * known to have been deleted here rather than never received.
 */
object AccountSync {
    sealed interface Outcome {
        class Done(val summary: String, val pulled: KaonaAccount.Pulled) : Outcome
        data object SignedOut : Outcome
        class Failed(val message: String) : Outcome
    }

    private const val CAMERA = "kaona.sync.camera"
    private const val CAMERA_AT = "kaona.sync.cameraAt"
    private const val RECIPES = "kaona.sync.recipes"
    private const val RECIPES_AT = "kaona.sync.recipesAt"
    private const val LOOKS = "kaona.sync.looks"

    private val prefs get() = Prefs.store

    /** What this phone remembers of the account, dropped on signing out. */
    fun forget() {
        prefs.edit().remove(CAMERA).remove(CAMERA_AT).remove(RECIPES).remove(RECIPES_AT).remove(LOOKS).apply()
        FramePresets.forget()
    }

    fun run(context: Context, token: String): Outcome = try {
        val settings = syncSettings(context, token)
        var sent = settings.sent
        var received = settings.received
        var looksChanged = false
        // The looks are Pro's, as importing them is.
        if (Store.isPro.value) {
            // Kaona Frame's Lightroom presets first, so they go to the account with the others.
            val fromFrame = FramePresets.importLooks(context, settings.frame)
            val looks = syncLooks(context, token)
            sent += looks.sent
            received += looks.received + looks.removed + fromFrame
            looksChanged = looks.received + looks.removed + fromFrame > 0
            if (looksChanged) LookRepository.reload()
        }
        Diagnostics.log("sync: sent $sent, received $received")
        Outcome.Done(
            if (sent + received == 0) L.t("Everything is up to date.") else L.f("Sent %lld, received %lld.", sent, received),
            KaonaAccount.Pulled(settings.cameraPulled, settings.recipesPulled, looksChanged))
    } catch (e: KaonaApi.Failure) {
        if (e.status == 401) Outcome.SignedOut else {
            Diagnostics.log("sync: failed - ${e.status}")
            Outcome.Failed(e.message)
        }
    } catch (e: Exception) {
        Diagnostics.log("sync: failed - ${e.message}")
        Outcome.Failed(e.message ?: "")
    }

    // Settings and recipes.

    /**
     * The settings that describe a photographer's setup. Not the ones of the
     * moment (exposure compensation, timer, night, flash), and nothing of the
     * store, the account, the recipes or this very bookkeeping.
     */
    private fun isCameraKey(key: String): Boolean {
        if (!key.startsWith("kaona.") || key.length > 80) return false
        if (key in setOf("kaona.exposureBias", "kaona.timer", "kaona.night", "kaona.longExposure", "kaona.flash",
                "kaona.recipes", "kaona.activeRecipe")) return false
        return listOf("kaona.store.", "kaona.sync.", "kaona.account.", "kaona.packs.", "kaona.debug.").none { key.startsWith(it) }
    }

    private fun cameraSnapshot(): JSONObject {
        val out = JSONObject()
        for ((key, value) in prefs.all.toSortedMap()) {
            if (!isCameraKey(key)) continue
            when (value) {
                is Boolean, is String, is Int, is Long -> out.put(key, value)
                is Float -> out.put(key, value.toDouble())
            }
        }
        return out
    }

    /** Written only under keys this app knows, each in the type it reads them back in. */
    private fun adoptCamera(fields: JSONObject) {
        val editor = prefs.edit()
        for (key in fields.keys()) {
            if (!isCameraKey(key)) continue
            val value = fields.opt(key) ?: continue
            when (Prefs.types[key]) {
                's' -> if (value is String) editor.putString(key, value)
                'b' -> if (value is Boolean) editor.putBoolean(key, value)
                'f' -> if (value is Number) editor.putFloat(key, value.toFloat())
                'i' -> if (value is Number) editor.putInt(key, value.toInt())
            }
        }
        editor.apply()
    }

    private fun recipesArray(recipes: List<ShotRecipe>): JSONArray = JSONArray().also { array -> recipes.forEach { array.put(Backup.toIos(it)) } }

    private fun localRecipes(): List<ShotRecipe> = runCatching {
        val array = JSONArray(prefs.getString("kaona.recipes", "[]"))
        List(array.length()) { ShotRecipe.fromJson(array.getJSONObject(it)) }
    }.getOrDefault(emptyList())

    private fun storeRecipes(recipes: List<ShotRecipe>) {
        prefs.edit().putString("kaona.recipes", ownText(recipes)).apply()
    }

    /**
     * The list as this app keeps it, which is what "changed since" is judged
     * on. Not the iPhone's shape: that one gives every recipe a new identifier
     * each time it is written, so two writings of the same list never match,
     * and the list would be sent again at every synchronisation.
     */
    private fun ownText(recipes: List<ShotRecipe>): String =
        JSONArray().also { array -> recipes.forEach { array.put(it.toJson()) } }.toString()

    private class SettingsResult(var sent: Int = 0, var received: Int = 0, var cameraPulled: Boolean = false, var recipesPulled: Boolean = false) {
        /** Kaona Frame's presets, as the account has them. */
        var frame: List<FramePresets.Preset> = emptyList()
    }

    private fun syncSettings(context: Context, token: String): SettingsResult {
        val result = SettingsResult()
        val values = JSONObject(KaonaApi.call("GET", "/v1/me/settings", token)).optJSONObject("values") ?: JSONObject()
        val push = JSONObject()
        val now = System.currentTimeMillis()

        // The camera's settings.
        val camera = cameraSnapshot()
        val cameraText = camera.toString()
        val cameraSeen = prefs.getString(CAMERA, null)
        val cameraRemote = values.optJSONObject("lens:camera")?.takeIf { it.optJSONObject("v") != null }
        fun takeCamera(entry: JSONObject) {
            adoptCamera(entry.getJSONObject("v"))
            prefs.edit().putString(CAMERA, cameraSnapshot().toString()).putLong(CAMERA_AT, entry.optLong("at")).apply()
            result.cameraPulled = true
            result.received++
        }
        when {
            // The first time on this phone: what the account has is the setup to find again.
            cameraSeen == null && cameraRemote != null -> takeCamera(cameraRemote)
            cameraSeen == null || cameraText != cameraSeen -> {
                push.put("lens:camera", JSONObject().put("v", camera).put("at", now))
                prefs.edit().putString(CAMERA, cameraText).putLong(CAMERA_AT, now).apply()
            }
            cameraRemote != null && cameraRemote.optLong("at") > prefs.getLong(CAMERA_AT, 0) -> takeCamera(cameraRemote)
        }

        // The recipes, as one list, in the iPhone's shape.
        val local = localRecipes()
        val recipesText = ownText(local)
        val recipesSeen = prefs.getString(RECIPES, null)
        val recipesRemote = values.optJSONObject("lens:recipes")?.takeIf { it.optJSONArray("v") != null }
        fun theirs(entry: JSONObject): List<ShotRecipe> {
            val array = entry.getJSONArray("v")
            return List(array.length()) { Backup.fromIos(array.getJSONObject(it)) }
        }
        fun keep(list: List<ShotRecipe>, at: Long) {
            storeRecipes(list)
            prefs.edit().putString(RECIPES, ownText(list)).putLong(RECIPES_AT, at).apply()
            result.recipesPulled = true
            result.received++
        }
        fun send(list: List<ShotRecipe>) {
            val array = recipesArray(list)
            // The account takes sixteen kilobytes a setting: a longer list stays on the phone rather than being cut.
            if (array.toString().toByteArray().size >= 15000) {
                Diagnostics.log("sync: too many recipes for the account, kept here only")
                return
            }
            push.put("lens:recipes", JSONObject().put("v", array).put("at", now))
            prefs.edit().putString(RECIPES, ownText(list)).putLong(RECIPES_AT, now).apply()
        }
        when {
            recipesSeen == null && recipesRemote != null -> {
                // The first time on this phone: both lists, the account's version of a name winning.
                val remote = theirs(recipesRemote)
                val names = remote.map { it.name }.toSet()
                val extra = local.filter { it.name !in names }
                keep(remote + extra, recipesRemote.optLong("at"))
                if (extra.isNotEmpty()) send(remote + extra)
            }
            recipesSeen == null || recipesText != recipesSeen -> if (!(recipesSeen == null && local.isEmpty())) send(local)
            recipesRemote != null && recipesRemote.optLong("at") > prefs.getLong(RECIPES_AT, 0) ->
                keep(theirs(recipesRemote), recipesRemote.optLong("at"))
        }

        // Kaona Frame's presets, as recipes: added to the list as it now is,
        // which then goes to the account as any change to it does.
        result.frame = FramePresets.fetch(context, token, values)
        val (withFrame, fromFrame) = FramePresets.mergeRecipes(result.frame, localRecipes()) {
            recipesArray(it).toString().toByteArray().size < 15000
        }
        if (fromFrame > 0) {
            storeRecipes(withFrame)
            send(withFrame)
            result.recipesPulled = true
            result.received += fromFrame
        }

        if (push.length() > 0) {
            KaonaApi.call("PUT", "/v1/me/settings", token, JSONObject().put("values", push))
            result.sent += push.length()
        }
        return result
    }

    // Looks.

    private class LooksResult(var sent: Int = 0, var received: Int = 0, var removed: Int = 0)

    private class LocalLook(val cube: File, val xmp: File?) {
        /** When the file that defines the look last changed. */
        val modified: Long get() = (xmp ?: cube).lastModified()
    }

    private fun localLooks(context: Context): MutableMap<String, LocalLook> {
        val out = HashMap<String, LocalLook>()
        for (cube in LookCatalog.importedDirectory(context).listFiles { f -> f.extension.equals("cube", true) }.orEmpty()) {
            val name = cube.nameWithoutExtension
            out[name] = LocalLook(cube, File(cube.parentFile, "$name.xmp").takeIf { it.exists() })
        }
        return out
    }

    private fun syncLooks(context: Context, token: String): LooksResult {
        val result = LooksResult()
        val manifest = runCatching { JSONObject(prefs.getString(LOOKS, "{}") ?: "{}") }.getOrDefault(JSONObject())
        try {
            val listed = try {
                JSONArray(KaonaApi.call("GET", "/v1/me/lens/looks", token))
            } catch (e: KaonaApi.Failure) {
                if (e.status != 404) throw e
                // A server that does not keep looks yet: nothing is sent, nothing is lost.
                Diagnostics.log("sync: this server does not keep looks yet")
                return result
            }
            val remote = HashMap<String, Pair<Long, Boolean>>()
            for (i in 0 until listed.length()) {
                val entry = listed.getJSONObject(i)
                val name = entry.getString("name")
                // A name that would lead out of the looks' folder: never written, deleted or sent back.
                if (!LookCatalog.isSafeName(name)) {
                    Diagnostics.log("sync: a look whose name is not a file's, ignored")
                    continue
                }
                remote[name] = entry.optLong("updatedAt") to entry.optBoolean("deleted")
            }
            val local = localLooks(context)
            val bundled = LookCatalog.bundledIds(context)

            fun remember(name: String, at: Long, look: LocalLook) {
                manifest.put(name, JSONObject().put("at", at).put("mtime", look.modified))
            }

            fun upload(name: String, look: LocalLook, at: Long) {
                val body = JSONObject().put("updatedAt", at)
                if (look.xmp != null) body.put("kind", "xmp").put("body", look.xmp.readText())
                else body.put("kind", "cube").put("encoding", "gzip-base64").put("body", KaonaApi.gzip(look.cube.readText()))
                try {
                    KaonaApi.call("PUT", "/v1/me/lens/looks/" + KaonaApi.segment(name), token, body)
                    remember(name, at, look)
                    result.sent++
                } catch (e: KaonaApi.Failure) {
                    // Refused - newer elsewhere, or too heavy for the account: this one look is left as it is.
                    if (e.status !in setOf(400, 409, 413)) throw e
                    Diagnostics.log("sync: $name not sent (${e.status})")
                }
            }

            fun download(name: String, at: Long) {
                // Never in the place of one of the app's own looks.
                if (name in bundled) return
                val fields = JSONObject(KaonaApi.call("GET", "/v1/me/lens/looks/" + KaonaApi.segment(name), token))
                val body = fields.optString("body")
                try {
                    if (fields.optString("kind") == "xmp") {
                        // Through the same door as a preset picked in a file manager: calibrated, its cube baked here.
                        LookCatalog.importPreset(context, name, body)
                    } else {
                        val text = if (fields.optString("encoding") == "gzip-base64") KaonaApi.gunzip(body) else body
                        if (text == null) {
                            Diagnostics.log("sync: $name could not be unpacked")
                            return
                        }
                        CubeLut.parse(text)
                        LookCatalog.importedFile(context, name, "cube").writeText(text)
                        LookCatalog.importedFile(context, name, "xmp").delete()
                    }
                } catch (e: KaonaApi.Failure) {
                    throw e
                } catch (e: Exception) {
                    Diagnostics.log("sync: $name not kept - ${e.message}")
                    return
                }
                localLooks(context)[name]?.let { fresh ->
                    remember(name, at, fresh)
                    local[name] = fresh
                    result.received++
                }
            }

            val names = (local.keys + remote.keys + manifest.keys().asSequence().toList()).filter { LookCatalog.isSafeName(it) }.toSortedSet()
            for (name in names) {
                val here = local[name]
                val known = manifest.optJSONObject(name)
                val there = remote[name]
                if (here != null) {
                    // Unchanged since the account last had it: the account's time for it. Otherwise its own.
                    val unchanged = known != null && abs(known.optLong("mtime") - here.modified) < 1000
                    val at = if (unchanged) known!!.optLong("at") else max(here.modified, (known?.optLong("at") ?: 0) + 1)
                    when {
                        there == null -> upload(name, here, at)
                        there.second -> if (there.first >= at) {
                            LookCatalog.removeImported(context, name)
                            manifest.remove(name)
                            local.remove(name)
                            result.removed++
                        } else upload(name, here, at)
                        there.first > at -> download(name, there.first)
                        there.first < at -> upload(name, here, at)
                        known == null -> remember(name, at, here)
                    }
                } else if (known != null) {
                    // Was here, is not any more: deleted on this phone since.
                    if (there != null && !there.second) {
                        if (there.first > known.optLong("at")) {
                            download(name, there.first)   // changed elsewhere after our copy
                            continue
                        }
                        try {
                            KaonaApi.call("DELETE", "/v1/me/lens/looks/" + KaonaApi.segment(name) + "?at=" + System.currentTimeMillis(), token)
                            result.sent++
                        } catch (e: KaonaApi.Failure) {
                            if (e.status != 409) throw e
                            Diagnostics.log("sync: $name changed elsewhere, not deleted")
                        }
                    }
                    manifest.remove(name)
                } else if (there != null && !there.second) {
                    download(name, there.first)
                }
            }
            return result
        } finally {
            prefs.edit().putString(LOOKS, manifest.toString()).apply()
        }
    }
}
