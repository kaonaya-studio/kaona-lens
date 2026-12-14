package com.lucasmoreau.kaona.render

import android.content.Context
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.render.preset.LightroomPreset
import com.lucasmoreau.kaona.store.Store
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import java.io.File
import java.text.Collator

/**
 * A look: a name, and the table that makes it. A look imported from a
 * Lightroom preset keeps the preset's XMP beside its table - it is what the
 * adaptive base and the editor's sliders are read from.
 */
class Look(
    val id: String,
    val name: String,
    val lut: CubeLut,
    val presetXmp: String? = null,
    val imported: Boolean = false,
    /** One of the looks that come with Kaona Pro: everyone sees it, choosing it takes Pro. */
    val pro: Boolean = false,
) {
    val isPreset: Boolean get() = presetXmp != null

    /** The preset behind this look, parsed on first use. */
    val preset: LightroomPreset? by lazy {
        presetXmp?.let { xmp ->
            runCatching { LightroomPreset.parse(xmp, name) }
                .onFailure { Diagnostics.log("look $id: preset unreadable - ${it.message}") }
                .getOrNull()
        }
    }
}

object LookCatalog {
    /**
     * The looks that come with Kaona Pro, by identifier - the same ten as on
     * the iPhone. They ship among the others and everyone sees them in the
     * strip; choosing one takes Pro.
     */
    val PRO_IDS = setOf(
        "glycine", "prune", "nocturne", "orage",    // dusk
        "lichen", "safran", "sable",                // scrubland
        "lin", "givre", "poudre",                   // studio and mineral
    )

    /** Whether a look is one of Pro's, with Pro not unlocked. */
    fun isLocked(look: Look): Boolean = look.pro && !Store.isPro.value

    /**
     * Every bundled look and every imported one, named by the TITLE inside its
     * file ("Mémoire", not "memoire") and sorted as a person reads them - the
     * looks still locked after the ones that can be used.
     *
     * A bundled look may come with the Lightroom preset it was made from
     * (`lilas.cube` and `lilas.xmp`, baked by `tools/bake_looks.swift`): it then
     * behaves as an imported preset does, in the editor and for the adaptive base.
     */
    fun load(context: Context): List<Look> {
        val shipped = context.assets.list("looks").orEmpty()
        // Side by side, on every core: a cube is a megabyte of text, and twenty-two
        // of them read one after the other left the strip empty for seconds.
        val bundled = shipped.filter { it.endsWith(".cube", ignoreCase = true) }.parallelStream()
            .map { file ->
                val id = file.substringBeforeLast('.')
                val xmp = "$id.xmp".takeIf { it in shipped }
                    ?.let { name -> context.assets.open("looks/$name").bufferedReader().use { it.readText() } }
                java.util.Optional.ofNullable(read(id, imported = false, xmp = xmp, pro = id in PRO_IDS) {
                    context.assets.open("looks/$file").bufferedReader().use { it.readText() }
                })
            }.collect(java.util.stream.Collectors.toList()).mapNotNull { it.orElse(null) }
        val imported = importedDirectory(context).listFiles { f -> f.extension.equals("cube", true) }.orEmpty()
            .toList().parallelStream()
            .map { file ->
                val id = file.nameWithoutExtension
                val xmp = File(file.parentFile, "$id.xmp").takeIf { it.exists() }?.readText()
                java.util.Optional.ofNullable(read(id, imported = true, xmp = xmp) { file.readText() })
            }.collect(java.util.stream.Collectors.toList()).mapNotNull { it.orElse(null) }
        return sorted(bundled + imported)
    }

    /** As a person reads them, the looks still locked after the ones that can be used. */
    fun sorted(looks: List<Look>): List<Look> {
        val collator = Collator.getInstance()
        return looks.sortedWith { a, b ->
            val first = isLocked(a)
            val second = isLocked(b)
            if (first != second) (if (first) 1 else -1) else collator.compare(a.name, b.name)
        }
    }

    fun importedDirectory(context: Context): File =
        File(context.filesDir, "looks/imported").apply { mkdirs() }

    /**
     * Whether [name] can name an imported look's files: no path in it (`/`,
     * `\`), no control character, not `.` or `..` - as kaona-api's checkName.
     * Names also come from the account's synchronisation and from backup
     * files, which anyone can write; one like `../../shared_prefs/x` must not
     * write or delete a file outside the looks' folder.
     */
    fun isSafeName(name: String): Boolean =
        name.isNotEmpty() && name != "." && name != ".." &&
            name.none { it == '/' || it == '\\' || Character.isISOControl(it) }

    class UnsafeNameException : IllegalArgumentException("not a look's name")

    /** An imported look's file, once its name is known to keep it inside the looks' folder. */
    fun importedFile(context: Context, name: String, extension: String): File {
        val directory = importedDirectory(context)
        val file = File(directory, "$name.$extension")
        if (!isSafeName(name) || file.canonicalFile.parentFile != directory.canonicalFile) throw UnsafeNameException()
        return file
    }

    /** The identifiers of the looks that come with the app, which an imported one must not take. */
    fun bundledIds(context: Context): Set<String> =
        context.assets.list("looks").orEmpty().filter { it.endsWith(".cube", ignoreCase = true) }
            .map { it.substringBeforeLast('.') }.toSet()

    /** [name], or "name 2", "name 3"... - the first that neither a bundled look nor [taken] already has. */
    private fun free(context: Context, name: String, taken: (String) -> Boolean): String {
        val bundled = bundledIds(context)
        var id = name
        var counter = 2
        while (id in bundled || taken(id)) {
            id = "$name $counter"
            counter++
        }
        return id
    }

    /**
     * The built-in looks' earlier identifiers, and what they are called now -
     * recipes and backups written on an iPhone before the renaming keep the old
     * ones, so everything that reads one passes it through [currentId].
     */
    private val renamed = mapOf(
        "blue" to "azur",
        "classic" to "argentique",
        "contemporary" to "clair",
        "eternal" to "memoire",
        "house_neutral" to "naturel",
        "monochrome" to "noir",
        "monochrome_hard" to "graphite",
        "sepia" to "ambre",
    )

    fun currentId(id: String): String = renamed[id] ?: id

    /**
     * Keeps a picked `.cube`, after checking it parses - a file that fails would
     * otherwise sit in the picker as a look that silently does nothing. A second
     * file of the same name becomes "Name 2". Returns the new identifier.
     */
    fun importCube(context: Context, name: String, text: String): String {
        CubeLut.parse(text)
        val directory = importedDirectory(context)
        val id = free(context, name) { File(directory, "$it.cube").exists() }
        importedFile(context, id, "cube").writeText(text)
        return id
    }

    /**
     * Turns a Lightroom preset into a look, and returns it for what does not
     * fit. Calibrated on the way in, so a preset is steady from its first use.
     *
     * Same name, same look: importing a preset again replaces it rather than
     * adding "Preset 1 2" beside "Preset 1". The XMP is kept next to the cube,
     * because the editor reopens the preset to adjust it, and a LUT alone
     * cannot be taken apart again.
     */
    fun importPreset(context: Context, requested: String, xmp: String): Pair<String, LightroomPreset> {
        // Over an imported look of the same name, but never over one of the app's own.
        val name = free(context, requested) { false }
        var text = xmp
        var preset = LightroomPreset.parse(text, name)
        if (!preset.isCurrent) {
            text = LightroomPreset.uncalibrated(text)
            preset = LightroomPreset.parse(text, name)
            text = LightroomPreset.calibrated(text, preset.calibration())
            preset = LightroomPreset.parse(text, name)
        }
        val cube = importedFile(context, name, "cube")
        val xmpFile = importedFile(context, name, "xmp")
        cube.writeText(preset.cube())
        xmpFile.writeText(text)
        // Parsed back before it is offered, as a picked cube is.
        CubeLut.parse(cube.readText())
        return name to preset
    }

    /**
     * Calibrates imported presets that predate calibration - or the engine as
     * it is now - rewriting each one's XMP and cube. Returns how many were done.
     */
    fun calibrateImported(context: Context): Int {
        val files = importedDirectory(context).listFiles { f -> f.extension.equals("xmp", true) }.orEmpty()
        var done = 0
        for (xmp in files) {
            val id = xmp.nameWithoutExtension
            try {
                var text = xmp.readText()
                if (runCatching { LightroomPreset.parse(text, id).isCurrent }.getOrDefault(false)) continue
                text = LightroomPreset.uncalibrated(text)
                val calibration = LightroomPreset.parse(text, id).calibration()
                text = LightroomPreset.calibrated(text, calibration)
                val calibrated = LightroomPreset.parse(text, id)
                xmp.writeText(text)
                File(xmp.parentFile, "$id.cube").writeText(calibrated.cube())
                done++
                Diagnostics.log(String.format(java.util.Locale.US, "calibration: %s balance %.3f/%.3f/%.3f exposure %+.2f",
                    id, calibration["LumiereCalibR"] ?: 1.0, calibration["LumiereCalibG"] ?: 1.0,
                    calibration["LumiereCalibB"] ?: 1.0, calibration["LumiereCalibExposure"] ?: 0.0))
            } catch (e: Exception) {
                Diagnostics.log("calibration: $id failed - ${e.message}")
            }
        }
        return done
    }

    class RenameException(message: String) : Exception(message)

    /**
     * Renames an imported look - its files, its title, and the name inside its
     * preset, so that exporting it to Lightroom shows the new name there too.
     * Returns the new identifier.
     */
    fun rename(context: Context, id: String, requested: String): String {
        val name = requested.trim().replace("/", "-")
        if (name.isEmpty()) throw RenameException(L.t("A name cannot be empty."))
        if (name == id) return id
        val directory = importedDirectory(context)
        val oldCube = File(directory, "$id.cube")
        val newCube = File(directory, "$name.cube")
        if (newCube.exists() || name in bundledIds(context)) {
            throw RenameException(L.f("There is already a look called \"%@\".", name))
        }

        // The title line is what the picker shows, so it is rewritten rather
        // than left naming the old file.
        val lines = oldCube.readText().split("\n").toMutableList()
        val index = lines.indexOfFirst { it.trim().uppercase().startsWith("TITLE") }
        if (index >= 0) lines[index] = "TITLE \"$name\"" else lines.add(0, "TITLE \"$name\"")
        newCube.writeText(lines.joinToString("\n"))
        oldCube.delete()

        val oldXmp = File(directory, "$id.xmp")
        if (oldXmp.exists()) {
            // Lightroom lists a preset by the name stored inside it, not by the file's.
            val xmp = oldXmp.readText().replace(Regex("""(<crs:Name>\s*<rdf:Alt>\s*<rdf:li[^>]*>)([^<]*)""")) {
                it.groupValues[1] + name
            }
            File(directory, "$name.xmp").writeText(xmp)
            oldXmp.delete()
        }
        return name
    }

    fun removeImported(context: Context, id: String) {
        if (!isSafeName(id)) return
        runCatching { importedFile(context, id, "cube").delete() }
        runCatching { importedFile(context, id, "xmp").delete() }
    }

    /**
     * The file to hand over when a look is exported: the preset's XMP when it
     * came from one - which Lightroom can read back - and the cube otherwise.
     */
    fun exportFile(context: Context, id: String): File {
        val xmp = File(importedDirectory(context), "$id.xmp")
        return if (xmp.exists()) xmp else File(importedDirectory(context), "$id.cube")
    }

    private fun read(id: String, imported: Boolean, xmp: String? = null, pro: Boolean = false,
                     text: () -> String): Look? = try {
        val lut = CubeLut.parse(text())
        Look(id, lut.title ?: id, lut, xmp, imported, pro)
    } catch (e: Exception) {
        Diagnostics.log("look $id: ${e.message}")
        null
    }
}

/** The looks, loaded once and reloaded when one is imported, renamed or removed. */
object LookRepository {
    private lateinit var context: Context
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val state = MutableStateFlow<List<Look>>(emptyList())
    val looks: StateFlow<List<Look>> get() = state

    fun init(context: Context) {
        this.context = context.applicationContext
        reload()
        // Pro unlocked, or no longer: the same looks, sorted again - the locked
        // ones go after the others. Nothing is read from disk a second time.
        scope.launch { Store.isPro.collect { state.value = LookCatalog.sorted(state.value) } }
    }

    fun reload() {
        scope.launch {
            val started = System.currentTimeMillis()
            state.value = LookCatalog.load(context)
            Diagnostics.log("looks: read in ${System.currentTimeMillis() - started} ms")
            Diagnostics.log("looks: ${state.value.size} loaded")
        }
    }

    fun find(id: String?): Look? = if (id.isNullOrEmpty()) null else state.value.firstOrNull { it.id == id }
}
