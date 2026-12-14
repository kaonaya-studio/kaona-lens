package com.lucasmoreau.kaona

import com.lucasmoreau.kaona.app.Haptics
import com.lucasmoreau.kaona.app.KaonaSounds
import com.lucasmoreau.kaona.app.Demo
import android.app.Application
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.net.Uri
import android.util.Size
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.core.content.edit
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.app.Prefs
import com.lucasmoreau.kaona.camera.CameraStatus
import com.lucasmoreau.kaona.camera.FocusMode
import com.lucasmoreau.kaona.camera.Histogram
import com.lucasmoreau.kaona.camera.KaonaCamera
import com.lucasmoreau.kaona.camera.LevelSensor
import com.lucasmoreau.kaona.camera.LocationProvider
import com.lucasmoreau.kaona.photos.Backup
import com.lucasmoreau.kaona.photos.PhotoSaver
import com.lucasmoreau.kaona.photos.SaveOptions
import com.lucasmoreau.kaona.photos.Starred
import com.lucasmoreau.kaona.photos.Shot
import com.lucasmoreau.kaona.photos.ShotRecipe
import com.lucasmoreau.kaona.photos.ShotStore
import com.lucasmoreau.kaona.photos.VideoNote
import com.lucasmoreau.kaona.render.AspectRatio
import com.lucasmoreau.kaona.render.Decorations
import com.lucasmoreau.kaona.render.Look
import com.lucasmoreau.kaona.render.LookCatalog
import com.lucasmoreau.kaona.render.LookRepository
import com.lucasmoreau.kaona.render.RenderSettings
import com.lucasmoreau.kaona.render.StillRenderer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import kotlin.math.exp
import kotlin.math.ln

/** The manual dial on show, as on the iPhone. */
enum class ManualDial { SHUTTER, ISO, FOCUS }

/**
 * The camera screen's state and everything it does: the look and its
 * settings, the controls, the shutter and the darkroom behind it, video,
 * recipes, and the session gallery.
 */
class CameraViewModel(application: Application) : AndroidViewModel(application) {
    val camera = KaonaCamera(application)
    val stills = StillRenderer()
    val location = LocationProvider(application)
    val level = LevelSensor(application)

    var looks by mutableStateOf<List<Look>>(emptyList())
        private set
    /** "" is Neutral. */
    var selectedLookId by mutableStateOf(Prefs.look)
        private set
    var intensity by mutableFloatStateOf(Prefs.intensity); private set
    var grain by mutableFloatStateOf(Prefs.grain); private set
    var halation by mutableFloatStateOf(Prefs.halation); private set
    var blackPoint by mutableFloatStateOf(Prefs.blackPoint); private set
    var temperature by mutableFloatStateOf(Prefs.temperature); private set
    var tint by mutableFloatStateOf(Prefs.tint); private set
    var vignette by mutableFloatStateOf(Prefs.vignette); private set
    var lens by mutableFloatStateOf(Prefs.lens); private set
    var aspect by mutableStateOf(AspectRatio.from(Prefs.aspect)); private set
    var timer by mutableIntStateOf(Prefs.timer); private set
    var grid by mutableStateOf(Prefs.grid); private set
    var zebras by mutableStateOf(Prefs.zebras); private set
    var peaking by mutableStateOf(Prefs.peaking); private set
    var showsHistogram by mutableStateOf(Prefs.histogram); private set
    var night by mutableStateOf(Prefs.night); private set
    /** A long exposure's length in seconds, 0 for none - not kept between launches, as on the iPhone. */
    var longExposure by mutableIntStateOf(0); private set
    /** How far a long exposure has got, 0 while none runs. */
    var stackProgress by mutableFloatStateOf(0f); private set
    /** The QR code in view, shown as a button until two seconds after it was last seen. */
    var detectedCode by mutableStateOf<String?>(null); private set
    private var codeExpiry: kotlinx.coroutines.Job? = null
    var flash by mutableIntStateOf(Prefs.flash); private set
    var exposureBias by mutableFloatStateOf(Prefs.exposureBias); private set
    var saveOptions by mutableStateOf(SaveOptions(Prefs.saveNeutral, Prefs.saveLooked, Prefs.saveFull, Prefs.saveCompressed))
        private set

    var manualExposure by mutableStateOf(false); private set
    var iso by mutableIntStateOf(100); private set
    /** 0...1, mapped exponentially onto the shutter range, as on the iPhone. */
    var shutterPosition by mutableFloatStateOf(0.5f); private set
    var manualDial by mutableStateOf(ManualDial.SHUTTER)
    var focusMode by mutableStateOf(FocusMode.AUTO); private set
    var focusPosition by mutableFloatStateOf(0.5f); private set

    var front by mutableStateOf(false); private set
    var videoMode by mutableStateOf(false); private set
    var videoQuality by mutableStateOf(Prefs.videoQuality); private set
    var videoFps by mutableIntStateOf(Prefs.videoFps); private set
    var stabilisation by mutableStateOf(Prefs.videoStabilisation); private set
    var lapse by mutableIntStateOf(Prefs.videoLapse); private set

    var recipes by mutableStateOf(loadRecipes()); private set
    var activeRecipe by mutableStateOf(Prefs.activeRecipe.takeIf { it.isNotEmpty() }); private set

    var lastShot by mutableStateOf<ImageBitmap?>(null); private set
    /**
     * Counts the photographs the shutter filed, for the flight of each to the
     * gallery button. Only the shutter: launch, imports and edits do not.
     */
    var landings by mutableStateOf(0); private set
    /** The last of [landings] that has flown, so coming back to the camera does not fly it again. */
    var flown = 0
    var toast by mutableStateOf<String?>(null); private set
    var capturing by mutableStateOf(false); private set
    var countdown by mutableIntStateOf(0); private set
    var histogram by mutableStateOf<Histogram?>(null); private set
    /** Bumped to ask the screen to rebind the camera. */
    var bindRequest by mutableIntStateOf(0); private set

    var shots by mutableStateOf<List<Shot>>(emptyList()); private set
    val thumbnails = mutableStateMapOf<String, ImageBitmap>()

    /**
     * The look in use. One of Pro's counts for nothing while Pro is locked -
     * the choice is kept, not cleared, because Google Play takes a moment to
     * say what is owned at each launch, and the look is back when it has.
     */
    val selectedLook: Look? get() = looks.firstOrNull { it.id == selectedLookId }?.takeUnless(LookCatalog::isLocked)
    val status get() = camera.status

    // The demo's viewfinder, declared before init: the first pushSettings()
    // already renders it, from another thread.
    /** The viewfinder's stand-in photograph, through the look, as the camera's frames would be. */
    var demoPreview by mutableStateOf<ImageBitmap?>(null); private set
    private val demoFrame: Bitmap? by lazy { Demo.frame() }
    private var demoJob: kotlinx.coroutines.Job? = null
    private var demoAgain = false

    init {
        // No interface sound while the microphone may be held: video mode.
        KaonaSounds.isAllowed = { !videoMode }
        viewModelScope.launch {
            LookRepository.looks.collect { loaded ->
                looks = loaded
                pushSettings()
                if (loaded.isNotEmpty()) {
                    tidyImportedPresets(loaded)
                    renderLookPreviews(loaded)
                }
            }
        }
        viewModelScope.launch {
            com.lucasmoreau.kaona.account.KaonaAccount.notices.collect {
                show(it)
                com.lucasmoreau.kaona.account.KaonaAccount.noticeShown()
            }
        }
        // Something came from the account: the settings and the recipes are
        // taken up as they are after a relaunch.
        viewModelScope.launch {
            com.lucasmoreau.kaona.account.KaonaAccount.pulled.collect { pulled ->
                if (pulled.recipes) recipes = loadRecipes()
                if (pulled.camera) {
                    selectedLookId = Prefs.look
                    intensity = Prefs.intensity
                    grain = Prefs.grain
                    halation = Prefs.halation
                    blackPoint = Prefs.blackPoint
                    temperature = Prefs.temperature
                    tint = Prefs.tint
                    vignette = Prefs.vignette
                    lens = Prefs.lens
                    aspect = AspectRatio.from(Prefs.aspect)
                    grid = Prefs.grid
                    zebras = Prefs.zebras
                    peaking = Prefs.peaking
                    saveOptions = SaveOptions(Prefs.saveNeutral, Prefs.saveLooked, Prefs.saveFull, Prefs.saveCompressed)
                }
                pushSettings()
            }
        }
        camera.processor.onHistogram = null
        updateHistogramListener()
        pushSettings()
        refreshShots()
    }

    // MARK: - Settings pushed to the viewfinder

    val renderSettings: RenderSettings
        get() = RenderSettings(
            look = selectedLook,
            intensity = intensity,
            grain = grain,
            halation = halation,
            blackPoint = blackPoint,
            aspect = aspect,
            temperature = temperature,
            tint = tint,
            vignette = vignette,
            lensCharacter = lens,
            exposure = pictureExposure,
        ).takingDetail()

    private fun pushSettings() {
        camera.processor.settings = renderSettings
        camera.processor.decorations = Decorations(zebras = zebras, peaking = peaking)
        if (Demo.isOn) renderDemo()
    }

    // MARK: - Demo (debug builds only)

    private fun renderDemo() {
        demoAgain = true
        if (demoJob?.isActive == true) return
        demoJob = viewModelScope.launch {
            while (demoAgain) {
                demoAgain = false
                val frame = withContext(Dispatchers.IO) { demoFrame } ?: return@launch
                val base = renderSettings.copy(cropsToAspect = false)
                val settings = withContext(Dispatchers.Default) { base.adaptedTo(frame, Prefs.adaptivePresets) }
                val shown = runCatching { stills.render(frame, settings) }.getOrNull() ?: continue
                demoPreview = shown.asImageBitmap()
                histogram = if (showsHistogram) withContext(Dispatchers.Default) { histogramOf(shown) } else null
            }
        }
    }

    /** The viewfinder's histogram, counted from a picture rather than from the GPU. */
    private fun histogramOf(bitmap: Bitmap): Histogram {
        val small = Bitmap.createScaledBitmap(bitmap, 120, (120f * bitmap.height / bitmap.width).toInt().coerceAtLeast(1), true)
        val pixels = IntArray(small.width * small.height)
        small.getPixels(pixels, 0, small.width, 0, 0, small.width, small.height)
        val luma = FloatArray(64)
        val red = FloatArray(64)
        val green = FloatArray(64)
        val blue = FloatArray(64)
        for (p in pixels) {
            val r = (p shr 16) and 0xFF
            val g = (p shr 8) and 0xFF
            val b = p and 0xFF
            red[r shr 2] += 1f
            green[g shr 2] += 1f
            blue[b shr 2] += 1f
            luma[((0.2126f * r + 0.7152f * g + 0.0722f * b).toInt().coerceIn(0, 255)) shr 2] += 1f
        }
        val peak = maxOf(luma.max(), red.max(), green.max(), blue.max()).coerceAtLeast(1f)
        for (bins in listOf(luma, red, green, blue)) for (i in bins.indices) bins[i] /= peak
        return Histogram(luma, red, green, blue)
    }

    /**
     * Fills the gallery from seed.json, one photograph after another, each with
     * its own look - chosen as a person would, before the shutter - and the
     * place it is said to have been taken, through the same darkroom as a
     * long exposure. Neutral and Max both kept, so the editor opens each at
     * full size.
     */
    fun demoSeed() {
        val seeds = Demo.seeds()
        if (seeds.isEmpty()) {
            Diagnostics.log("demo: nothing to seed")
            return
        }
        Diagnostics.log("demo: seeding ${seeds.size} photographs")
        viewModelScope.launch {
            // The looks are parsed off the main thread at launch; a seed taken
            // before they arrive would be developed with none.
            while (looks.isEmpty()) delay(100)
            val chosenLook = selectedLookId
            val chosenIntensity = intensity
            for (seed in seeds) {
                val image = withContext(Dispatchers.IO) { Demo.image(seed.file, 3000) } ?: continue
                selectedLookId = seed.look?.let { LookCatalog.currentId(it) } ?: ""
                intensity = seed.intensity ?: chosenIntensity
                val place = android.location.Location("demo").apply {
                    latitude = seed.latitude
                    longitude = seed.longitude
                }
                develop(image, null, renderSettings, SaveOptions(neutral = true, looked = false, full = true, compressed = false),
                    Prefs.jpegQuality, place, currentRecipe(""))
            }
            selectedLookId = chosenLook
            intensity = chosenIntensity
            pushSettings()
            Diagnostics.log("demo: seeded")
        }
    }

    private fun updateHistogramListener() {
        camera.processor.onHistogram = if (showsHistogram) { data ->
            viewModelScope.launch { histogram = data }
        } else null
        if (!showsHistogram) histogram = null
    }

    fun select(id: String) {
        // A locked look cannot be chosen; the strip opens the Pro screen instead.
        if (looks.firstOrNull { it.id == id }?.let(LookCatalog::isLocked) == true) return
        selectedLookId = id
        Prefs.look = id
        clearRecipe()
        pushSettings()
    }

    fun changeIntensity(v: Float) { intensity = v; Prefs.intensity = v; clearRecipe(); pushSettings() }
    fun changeGrain(v: Float) { grain = v; Prefs.grain = v; clearRecipe(); pushSettings() }
    fun changeHalation(v: Float) { halation = v; Prefs.halation = v; clearRecipe(); pushSettings() }
    fun changeBlackPoint(v: Float) { blackPoint = v; Prefs.blackPoint = v; clearRecipe(); pushSettings() }
    fun changeTemperature(v: Float) { temperature = v; Prefs.temperature = v; clearRecipe(); pushSettings() }
    fun changeTint(v: Float) { tint = v; Prefs.tint = v; clearRecipe(); pushSettings() }
    fun changeVignette(v: Float) { vignette = v; Prefs.vignette = v; pushSettings() }
    fun changeLens(v: Float) { lens = v; Prefs.lens = v; pushSettings() }

    fun selectAspect(value: AspectRatio) { aspect = value; Prefs.aspect = value.label; pushSettings() }
    fun cycleAspect() = selectAspect(AspectRatio.entries[(aspect.ordinal + 1) % AspectRatio.entries.size])
    fun selectTimer(seconds: Int) { timer = seconds; Prefs.timer = seconds }
    fun toggleGrid() { grid = !grid; Prefs.grid = grid }
    fun toggleZebras() { zebras = !zebras; Prefs.zebras = zebras; pushSettings() }
    fun togglePeaking() { peaking = !peaking; Prefs.peaking = peaking; pushSettings() }
    fun toggleHistogram() { showsHistogram = !showsHistogram; Prefs.histogram = showsHistogram; updateHistogramListener() }

    fun changeSaveOptions(options: SaveOptions) {
        saveOptions = options
        Prefs.saveNeutral = options.neutral
        Prefs.saveLooked = options.looked
        Prefs.saveFull = options.full
        Prefs.saveCompressed = options.compressed
    }

    // MARK: - Camera controls

    fun cycleFlash() {
        Haptics.selection()
        flash = (flash + 1) % 3
        Prefs.flash = flash
        camera.setFlash(flash)
    }

    fun changeExposureBias(stops: Float) {
        exposureBias = stops
        Prefs.exposureBias = stops
        if (camera.abilities.value.compensation) camera.setExposureBias(stops) else pushSettings()
    }

    /**
     * Stops added in the picture by a tap where the camera cannot meter: the
     * tapped place brought to a middle brightness, as a camera's spot metering
     * would. Cleared by a tap the camera can meter, and by leaving night mode.
     */
    private var meteredStops = 0f

    /** The exposure the pipeline applies itself - none while the camera takes the compensation. */
    private val pictureExposure: Float
        get() = if (camera.abilities.value.compensation) 0f else exposureBias + meteredStops

    /**
     * A tap at [u], [v] - fractions of the viewfinder - after the camera was
     * asked to meter there: when it cannot, the picture is metered instead.
     */
    fun meterAt(u: Float, v: Float, cameraMeters: Boolean) {
        if (cameraMeters || Demo.isOn) {
            if (meteredStops != 0f) {
                meteredStops = 0f
                pushSettings()
            }
            return
        }
        camera.processor.onNextNeutralFrame = { frame ->
            viewModelScope.launch {
                val standing = upright(frame)
                val luminance = withContext(Dispatchers.Default) { spotLuminance(standing, u, v) }
                if (luminance != null) {
                    // A middle grey for the spot, two stops at most either way.
                    meteredStops = (ln(0.42 / luminance.coerceAtLeast(0.004)) / ln(2.0)).toFloat().coerceIn(-2f, 2f)
                    Diagnostics.log(String.format(java.util.Locale.US,
                        "camera: metered in the picture, spot %.3f -> %+.2f stops", luminance, meteredStops))
                    pushSettings()
                }
            }
        }
    }

    /** The mean luminance of a tenth of the frame around [u], [v]. */
    private fun spotLuminance(frame: Bitmap, u: Float, v: Float): Double? {
        val w = frame.width
        val h = frame.height
        if (w < 4 || h < 4) return null
        val half = (maxOf(w, h) / 20).coerceAtLeast(2)
        val cx = (u * w).toInt().coerceIn(0, w - 1)
        val cy = (v * h).toInt().coerceIn(0, h - 1)
        val x0 = (cx - half).coerceAtLeast(0)
        val y0 = (cy - half).coerceAtLeast(0)
        val x1 = (cx + half).coerceAtMost(w - 1)
        val y1 = (cy + half).coerceAtMost(h - 1)
        val pixels = IntArray((x1 - x0 + 1) * (y1 - y0 + 1))
        frame.getPixels(pixels, 0, x1 - x0 + 1, x0, y0, x1 - x0 + 1, y1 - y0 + 1)
        var sum = 0.0
        for (p in pixels) {
            sum += (0.2126 * ((p shr 16) and 0xFF) + 0.7152 * ((p shr 8) and 0xFF) + 0.0722 * (p and 0xFF)) / 255.0
        }
        return sum / pixels.size
    }

    fun toggleManualExposure() {
        Haptics.selection()
        val abilities = camera.abilities.value
        if (!manualExposure) {
            iso = camera.lastIso.coerceIn(abilities.isoRange)
            shutterPosition = positionFor(camera.lastShutterNs)
        }
        manualExposure = !manualExposure
        applyExposure()
    }

    fun changeIso(value: Int) { iso = value; applyExposure() }
    fun changeShutter(position: Float) { shutterPosition = position; applyExposure() }

    private fun applyExposure() {
        camera.setManualExposure(manualExposure, iso, shutterNanos())
        if (!manualExposure) camera.setExposureBias(exposureBias)
    }

    fun shutterNanos(): Long {
        val range = camera.abilities.value.shutterRange
        val low = ln(range.first.toDouble())
        val high = ln(range.last.toDouble())
        return exp(low + (high - low) * shutterPosition).toLong()
    }

    private fun positionFor(nanos: Long): Float {
        val range = camera.abilities.value.shutterRange
        val low = ln(range.first.toDouble())
        val high = ln(range.last.toDouble())
        if (high <= low) return 0.5f
        return ((ln(nanos.toDouble().coerceAtLeast(1.0)) - low) / (high - low)).toFloat().coerceIn(0f, 1f)
    }

    /** As the iPhone writes it: 1/250, 1/8, 0.5", 1". */
    fun shutterLabel(): String {
        val seconds = shutterNanos() / 1e9
        return if (seconds >= 0.4) String.format(java.util.Locale.US, "%.1f\"", seconds).replace(".0\"", "\"")
        else "1/${(1.0 / seconds).toInt()}"
    }

    fun changeFocusPosition(position: Float) {
        focusPosition = position
        focusMode = FocusMode.MANUAL
        camera.setManualFocus(position)
    }

    /** The AF chip: manual goes back to auto, otherwise auto and lock alternate. */
    fun cycleFocusMode() {
        Haptics.selection()
        focusMode = when (focusMode) {
            FocusMode.MANUAL -> { camera.setManualFocus(null); FocusMode.AUTO }
            FocusMode.AUTO -> FocusMode.LOCK
            FocusMode.LOCK -> { camera.resetFocus(); FocusMode.AUTO }
        }
    }

    fun flip() {
        Haptics.selection()
        front = !front
        bindRequest++
    }

    fun setVideo(video: Boolean) {
        if (videoMode == video || camera.isRecording) return
        videoMode = video
        manualExposure = false
        detectedCode = null
        updateCodeListener()
        bindRequest++
    }

    // MARK: - QR codes

    /** Codes are looked for while Settings allows it, and never while filming. */
    private fun updateCodeListener() {
        camera.processor.onCode = if (Prefs.scanQR && !videoMode) { code ->
            viewModelScope.launch { noteCode(code) }
        } else null
        if (!Prefs.scanQR) detectedCode = null
    }

    private fun noteCode(code: String) {
        if (detectedCode != code) {
            detectedCode = code
            // Where it leads, not the whole link: the log is shared for
            // debugging, and a link can carry a token.
            Diagnostics.log("qr: code in view (" + (link(code)?.host ?: "text, ${code.length} characters") + ")")
        }
        codeExpiry?.cancel()
        codeExpiry = viewModelScope.launch {
            delay(2000)
            detectedCode = null
        }
    }

    /**
     * What a tap on the code does: a link opens in the default browser -
     * nothing opens by itself, a code is a link someone else chose - and any
     * other text is copied.
     */
    fun openCode(context: android.content.Context, code: String) {
        val link = link(code)
        if (link != null) {
            Diagnostics.log("qr: opening ${link.host} in the browser")
            runCatching {
                context.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, link)
                    .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK))
            }.onFailure { Diagnostics.log("qr: no browser - ${it.message}") }
        } else {
            val clipboard = context.getSystemService(android.content.ClipboardManager::class.java)
            clipboard?.setPrimaryClip(android.content.ClipData.newPlainText("Kaona", code))
            show(L.t("Copied"))
        }
    }

    fun toggleNight() {
        night = !night
        Prefs.night = night
        if (night && !camera.abilities.value.nightAvailable) {
            show(L.t("This camera has no night mode."))
        }
        // The night extension takes the camera's frames away from the darkroom
        // that a long exposure is built in.
        if (night) longExposure = 0
        meteredStops = 0f
        bindRequest++
    }

    fun selectLongExposure(seconds: Int) {
        longExposure = seconds
        Diagnostics.log("mode: rest exposure -> ${seconds}s")
        if (seconds > 0 && night) toggleNight()
    }

    fun changeVideoQuality(value: String) { videoQuality = value; Prefs.videoQuality = value; bindRequest++ }
    fun changeVideoFps(value: Int) { videoFps = value; Prefs.videoFps = value; bindRequest++ }
    fun toggleStabilisation() { stabilisation = !stabilisation; Prefs.videoStabilisation = stabilisation; bindRequest++ }
    fun changeLapse(value: Int) { lapse = value; Prefs.videoLapse = value; camera.processor.recordingStride = value }

    /** Settings that must follow each (re)bind of the camera. */
    fun afterBind() {
        updateCodeListener()
        camera.setFlash(flash)
        camera.processor.recordingStride = lapse
        if (!manualExposure) camera.setExposureBias(exposureBias)
        if (focusMode == FocusMode.MANUAL) camera.setManualFocus(focusPosition)
        // Whether the exposure is the camera's or the picture's is known only now.
        pushSettings()
    }

    // MARK: - Recipes

    fun applyRecipe(recipe: ShotRecipe) {
        Haptics.selection()
        selectedLookId = recipe.lookId; Prefs.look = recipe.lookId
        intensity = recipe.intensity; Prefs.intensity = recipe.intensity
        grain = recipe.grain; Prefs.grain = recipe.grain
        halation = recipe.halation; Prefs.halation = recipe.halation
        blackPoint = recipe.blackPoint; Prefs.blackPoint = recipe.blackPoint
        temperature = recipe.temperature; Prefs.temperature = recipe.temperature
        tint = recipe.tint; Prefs.tint = recipe.tint
        activeRecipe = recipe.name
        Prefs.activeRecipe = recipe.name
        pushSettings()
    }

    private fun clearRecipe() {
        if (activeRecipe == null) return
        activeRecipe = null
        Prefs.activeRecipe = ""
    }

    private fun currentRecipe(name: String) = ShotRecipe(selectedLookId, intensity, grain, halation, blackPoint,
        temperature, tint, vignette, lens, aspect.label, name)

    fun saveRecipe(name: String) {
        Haptics.selection()
        val clean = name.trim().ifEmpty { return }
        recipes = recipes.filter { it.name != clean } + currentRecipe(clean)
        storeRecipes()
        activeRecipe = clean
        Prefs.activeRecipe = clean
    }

    fun updateRecipe(recipe: ShotRecipe) {
        Haptics.selection()
        recipes = recipes.map { if (it.name == recipe.name) currentRecipe(recipe.name) else it }
        storeRecipes()
    }

    fun deleteRecipe(recipe: ShotRecipe) {
        recipes = recipes.filter { it.name != recipe.name }
        storeRecipes()
        if (activeRecipe == recipe.name) clearRecipe()
    }

    /** A photograph's own settings, kept as a recipe under [name]. */
    fun adoptRecipe(recipe: ShotRecipe, name: String) {
        recipes = recipes.filter { it.name != name } + recipe.copy(name = name)
        storeRecipes()
        show(L.f("%@ saved", name))
    }

    private fun loadRecipes(): List<ShotRecipe> = runCatching {
        val array = JSONArray(Prefs.store.getString("kaona.recipes", "[]"))
        List(array.length()) { ShotRecipe.fromJson(array.getJSONObject(it)) }.uniqueByName()
    }.getOrDefault(emptyList())

    /** One recipe per name, the last one kept - as saving under a name replaces what had it. */
    private fun List<ShotRecipe>.uniqueByName(): List<ShotRecipe> = reversed().distinctBy { it.name }.reversed()

    private fun storeRecipes() {
        val array = JSONArray()
        recipes.forEach { array.put(it.toJson()) }
        Prefs.store.edit { putString("kaona.recipes", array.toString()) }
    }

    // MARK: - Presets and LUTs

    /**
     * Imports picked files: a Lightroom preset becomes a look and a recipe of
     * the same name, carrying its grain and vignette; a cube becomes a look.
     * What came in is shown as a toast, what failed is handed to [failed].
     */
    fun importLooks(uris: List<Uri>, failed: (String) -> Unit) {
        val app = getApplication<Application>()
        viewModelScope.launch {
            var cubes = 0
            val made = mutableListOf<ShotRecipe>()
            val leftBehind = sortedSetOf<String>()
            val errors = mutableListOf<String>()
            withContext(Dispatchers.IO) {
                for (uri in uris) {
                    val file = displayName(uri)
                    try {
                        val text = app.contentResolver.openInputStream(uri)?.use { it.bufferedReader().readText() }
                            ?: throw java.io.IOException(L.f("Could not read %@.", file))
                        val name = file.substringBeforeLast('.').ifBlank { file }
                        val isPreset = file.endsWith(".xmp", ignoreCase = true) ||
                            (!file.endsWith(".cube", ignoreCase = true) && "crs:" in text)
                        if (isPreset) {
                            val (id, preset) = LookCatalog.importPreset(app, name, text)
                            made += ShotRecipe(lookId = id, intensity = 1f, grain = preset.grain.toFloat(),
                                vignette = preset.vignette.toFloat(), name = preset.name)
                            leftBehind += preset.unsupported
                        } else {
                            LookCatalog.importCube(app, name, text)
                            cubes++
                        }
                    } catch (e: Exception) {
                        errors += "$file: ${e.message}"
                    }
                }
            }
            Diagnostics.log("import: ${made.size} presets, $cubes LUTs, ${errors.size} failed; not carried $leftBehind")
            LookRepository.reload()
            if (made.isNotEmpty()) {
                // Replaced by name, as the look is: importing again refreshes a
                // preset instead of listing it twice.
                val names = made.map { it.name }.toSet()
                recipes = (recipes.filter { it.name !in names } + made).uniqueByName()
                storeRecipes()
            }
            val summary = buildList {
                if (made.isNotEmpty()) add(if (made.size == 1) L.f("%lld preset", made.size) else L.f("%lld presets", made.size))
                if (cubes > 0) add(if (cubes == 1) L.f("%lld LUT", cubes) else L.f("%lld LUTs", cubes))
            }
            if (summary.isNotEmpty()) {
                val imported = if (summary.size > 1) L.f("%@ and %@", summary[0], summary[1]) else summary[0]
                show(if (leftBehind.isEmpty()) L.f("Imported %@", imported)
                    else L.f("Imported %@ - %@ not carried", imported, leftBehind.joinToString(", ")))
            }
            if (errors.isNotEmpty()) failed(errors.joinToString("\n"))
        }
    }

    /** A picked document's file name, as the app that holds it calls it. */
    private fun displayName(uri: Uri): String {
        val resolver = getApplication<Application>().contentResolver
        val name = runCatching {
            resolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0) else null
            }
        }.getOrNull()
        return name ?: uri.lastPathSegment?.substringAfterLast('/') ?: "Look"
    }

    /**
     * Removes an imported look, and the recipes built on it - a recipe pointing
     * at a look that no longer exists would quietly render as none.
     */
    fun deleteLook(id: String) {
        LookCatalog.removeImported(getApplication(), id)
        recipes = recipes.filter { it.lookId != id }
        storeRecipes()
        if (selectedLookId == id) select("")
        if (activeRecipe != null && recipes.none { it.name == activeRecipe }) clearRecipe()
        LookRepository.reload()
    }

    /** Removes several imported looks at once, with their recipes; the list is read again once. */
    fun deleteLooks(ids: Set<String>) {
        if (ids.isEmpty()) return
        for (id in ids) LookCatalog.removeImported(getApplication(), id)
        recipes = recipes.filter { it.lookId !in ids }
        storeRecipes()
        if (selectedLookId in ids) select("")
        if (activeRecipe != null && recipes.none { it.name == activeRecipe }) clearRecipe()
        Diagnostics.log("presets: ${ids.size} imported looks deleted")
        LookRepository.reload()
    }

    /** Renames an imported look, carrying its recipes with it. Returns an error to show, or null. */
    fun renameLook(id: String, name: String): String? {
        val oldName = looks.firstOrNull { it.id == id }?.name
        return try {
            val newId = LookCatalog.rename(getApplication(), id, name)
            // The look's own recipe follows its new name - unless another recipe has it already.
            val nameTaken = recipes.any { it.name == newId }
            recipes = recipes.map { recipe ->
                if (recipe.lookId != id) recipe
                else recipe.copy(lookId = newId, name = if (recipe.name == oldName && !nameTaken) newId else recipe.name)
            }
            storeRecipes()
            if (activeRecipe != null && activeRecipe == oldName) {
                activeRecipe = newId
                Prefs.activeRecipe = newId
            }
            if (selectedLookId == id) {
                selectedLookId = newId
                Prefs.look = newId
            }
            LookRepository.reload()
            null
        } catch (e: Exception) {
            e.message ?: L.t("Something went wrong")
        }
    }

    /** Presets, LUTs and recipes as one file's text, for wherever the person keeps it. */
    suspend fun makeBackup(): String = withContext(Dispatchers.IO) {
        Backup.make(getApplication(), looks, recipes)
    }

    /**
     * Restores a backup: its looks rebuilt, its recipes added - each replacing
     * one of the same name. Hands [completion] what to tell the person.
     */
    fun restoreBackup(uri: Uri, completion: (String) -> Unit) {
        val app = getApplication<Application>()
        viewModelScope.launch {
            val restored = withContext(Dispatchers.IO) {
                runCatching {
                    val text = app.contentResolver.openInputStream(uri)?.use { it.bufferedReader().readText() }
                        ?: throw Backup.NotABackup()
                    val contents = Backup.read(text)
                    contents to Backup.restoreLooks(app, contents) { name, xmp -> LookCatalog.importPreset(app, name, xmp) }
                }.getOrNull()
            }
            if (restored == null) {
                completion(L.t("That file is not a Kaona backup."))
                return@launch
            }
            val (contents, lookCount) = restored
            val names = contents.recipes.map { it.name }.toSet()
            recipes = (recipes.filter { it.name !in names } + contents.recipes).uniqueByName()
            storeRecipes()
            LookRepository.reload()
            Diagnostics.log("backup: restored $lookCount looks, ${contents.recipes.size} recipes")
            val recipeCount = contents.recipes.size
            val lookPart = if (lookCount == 1) L.f("%lld look", lookCount) else L.f("%lld looks", lookCount)
            val recipePart = if (recipeCount == 1) L.f("%lld recipe", recipeCount) else L.f("%lld recipes", recipeCount)
            completion(L.f("Restored %@ and %@.", lookPart, recipePart))
        }
    }

    private var tidied = false

    /**
     * Once per launch, and cheap when there is nothing to do: presets imported
     * before calibration existed are calibrated, and numbered presets are given
     * two-digit numbers - "Preset 01" ... "Preset 15" - so they stay in order
     * everywhere, Lightroom included.
     */
    private fun tidyImportedPresets(loaded: List<Look>) {
        if (tidied) return
        tidied = true
        val app = getApplication<Application>()
        viewModelScope.launch {
            val calibrated = withContext(Dispatchers.IO) { LookCatalog.calibrateImported(app) }
            if (calibrated > 0) Diagnostics.log("calibration: $calibrated presets calibrated")
            val pattern = Regex("""^Preset (\d)(\.\d+)?$""")
            var renamed = false
            for (look in loaded.filter { it.imported }) {
                val match = pattern.matchEntire(look.name) ?: continue
                val name = "Preset 0" + match.groupValues[1] + match.groupValues[2]
                val problem = renameLook(look.id, name)
                Diagnostics.log(if (problem == null) "presets: ${look.name} -> $name"
                    else "presets: could not rename ${look.name} - $problem")
                renamed = true
            }
            if (calibrated > 0 && !renamed) LookRepository.reload()
        }
    }

    // MARK: - The shutter

    /**
     * The shutter. The timer first when one is set, then the camera's JPEG,
     * turned upright and mirrored when asked, graded at full size through the
     * settings of the moment, filed by the save options - all off the main
     * thread. The camera is ready again as soon as the sensor is.
     */
    fun shutter() {
        if (capturing || countdown > 0) return
        if (saveOptions.isEmpty) {
            show(L.t("Nothing will be saved."))
            return
        }
        val settings = renderSettings
        val options = saveOptions
        val quality = Prefs.jpegQuality
        val place = if (Prefs.location) location.current else null
        val recipe = currentRecipe(activeRecipe ?: "")
        Haptics.shutter()
        viewModelScope.launch {
            if (timer > 0) {
                for (second in timer downTo 1) {
                    countdown = second
                    delay(1000)
                    if (second > 1) Haptics.tick()
                }
                countdown = 0
                Haptics.shutter()
            }
            if (longExposure > 0 && !videoMode) {
                stackExposure(longExposure, settings, options, quality, place, recipe)
                return@launch
            }
            capturing = true
            try {
                // The suite's shutter, as the frame is taken: after the timer, not at the press.
                KaonaSounds.shutter()
                val capture = camera.capture()
                capturing = false
                val upright = withContext(Dispatchers.Default) {
                    decodeUpright(capture.jpeg, capture.rotationDegrees, capture.front && Prefs.mirrorSelfies)
                }
                if (develop(upright, capture.jpeg, settings, options, quality, place, recipe)) landings++
            } catch (e: Exception) {
                Diagnostics.log("capture: ${e.message}")
                capturing = false
                show(e.message ?: L.t("Could not save the photo"))
            }
        }
    }

    /**
     * A long exposure, on something steady: each frame opened as wide as the
     * sensor allows, the viewfinder's frames averaged for [seconds] - light
     * trails, smoothed water - then lifted if the scene was dark, and
     * developed and filed as any photograph is.
     */
    private suspend fun stackExposure(seconds: Int, settings: RenderSettings, options: SaveOptions, quality: Float,
                                      place: android.location.Location?, recipe: ShotRecipe) {
        capturing = true
        KaonaSounds.shutter()
        val frame = if (manualExposure) shutterNanos() else camera.openShutterWide()
        // Long enough for the frames arriving to be the ones made under the
        // exposure just set, which is not a constant.
        delay((frame * 3 / 1_000_000).coerceIn(350, 3500))
        val averaged: Bitmap? = kotlinx.coroutines.suspendCancellableCoroutine { continuation ->
            camera.processor.beginStack(seconds.toDouble(),
                onProgress = { progress -> viewModelScope.launch { if (capturing) stackProgress = progress.coerceAtLeast(0.01f) } },
                onDone = { bitmap -> continuation.resumeWith(Result.success(bitmap)) })
            continuation.invokeOnCancellation { camera.processor.cancelStack() }
        }
        if (!manualExposure) camera.setManualExposure(false, 0, 0) else camera.setManualExposure(true, iso, shutterNanos())
        stackProgress = 0f
        capturing = false
        if (averaged == null) {
            show(L.t("Could not save the photo"))
            return
        }
        try {
            // The viewfinder mirrors the front camera; the file does only when Mirror selfies says so.
            val standing = upright(averaged)
            val facingCorrect = if (front && !Prefs.mirrorSelfies) mirrored(standing) else standing
            val upright = withContext(Dispatchers.Default) { liftStacked(turned(facingCorrect, camera.deviceRotationDegrees)) }
            if (develop(upright, null, settings, options, quality, place, recipe)) landings++
        } catch (e: Exception) {
            Diagnostics.log("stack: ${e.message}")
            show(e.message ?: L.t("Could not save the photo"))
        }
    }

    private fun mirrored(bitmap: Bitmap): Bitmap {
        val flipped = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height,
            Matrix().apply { postScale(-1f, 1f) }, false)
        bitmap.recycle()
        return flipped
    }

    private fun turned(bitmap: Bitmap, degrees: Int): Bitmap {
        if (degrees == 0) return bitmap
        val turned = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height,
            Matrix().apply { postRotate(degrees.toFloat()) }, true)
        bitmap.recycle()
        return turned
    }

    /**
     * Brightens a stacked frame towards Settings' night brightness - before the
     * look, which expects a frame at a sensible level. A scene already there
     * passes through untouched. Six times at most.
     */
    private fun liftStacked(bitmap: Bitmap): Bitmap {
        val sample = com.lucasmoreau.kaona.render.RgbImage.from(bitmap, 256)
        var luma = 0.0
        val count = sample.width * sample.height
        for (i in 0 until count) {
            luma += 0.2126 * sample.data[i * 3] + 0.7152 * sample.data[i * 3 + 1] + 0.0722 * sample.data[i * 3 + 2]
        }
        luma /= count.coerceAtLeast(1)
        if (luma <= 0.001) return bitmap
        val gain = (Prefs.nightTarget / luma).coerceIn(1.0, 6.0)
        if (gain <= 1.02) {
            Diagnostics.log(String.format(java.util.Locale.US, "night lift: mean %.3f already at target", luma))
            return bitmap
        }
        Diagnostics.log(String.format(java.util.Locale.US, "night lift: mean %.3f -> gain %.2fx", luma, gain))
        // Exposure as the iPhone's CIExposureAdjust applies it: a gain on the
        // values as they are, its pipeline working in plain sRGB - so the mean
        // lands on the target, as the setting says.
        val table = IntArray(256) { v -> (v * gain + 0.5).toInt().coerceIn(0, 255) }
        val pixels = IntArray(bitmap.width * bitmap.height)
        bitmap.getPixels(pixels, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
        for (i in pixels.indices) {
            val p = pixels[i]
            pixels[i] = (0xFF shl 24) or (table[(p shr 16) and 0xFF] shl 16) or (table[(p shr 8) and 0xFF] shl 8) or table[p and 0xFF]
        }
        val lifted = Bitmap.createBitmap(pixels, bitmap.width, bitmap.height, Bitmap.Config.ARGB_8888)
        bitmap.recycle()
        return lifted
    }

    /**
     * The darkroom behind the shutter: [upright] graded at full size through
     * [settings], the neutral cut to the framing, both filed by the save
     * options, and the gallery told. [cameraJpeg] carries the camera's EXIF
     * when there is one.
     */
    /** True once the photograph is filed. */
    private suspend fun develop(upright: Bitmap, cameraJpeg: ByteArray?, settings: RenderSettings, options: SaveOptions,
                                quality: Float, place: android.location.Location?, recipe: ShotRecipe): Boolean {
        val app = getApplication<Application>()
        try {
            run {
                // The preset's adaptive base, from this photograph rather than
                // from the viewfinder's last estimate.
                val adapted = withContext(Dispatchers.Default) { settings.adaptedTo(upright, Prefs.adaptivePresets) }
                val graded = stills.render(upright, adapted)
                val crop = StillRenderer.cropRect(upright.width, upright.height, settings.aspect)
                val neutral = Bitmap.createBitmap(upright, crop.left, crop.top, crop.width(), crop.height())
                if (neutral !== upright) upright.recycle()
                val shot = withContext(Dispatchers.IO) {
                    val saved = PhotoSaver.saveStill(app, neutral, graded, cameraJpeg, options, quality, place)
                    val sidecar = PhotoSaver.scaled(neutral, Prefs.previewEdge)
                    val sidecarJpeg = PhotoSaver.jpeg(sidecar, 90)
                    if (sidecar !== neutral) sidecar.recycle()
                    ShotStore.write(Shot(
                        id = ShotStore.newId(), date = System.currentTimeMillis(), uri = saved.photograph,
                        neutralUri = saved.neutral, recipe = recipe,
                        latitude = place?.latitude, longitude = place?.longitude,
                    ), sidecarJpeg)
                }
                lastShot = withContext(Dispatchers.Default) { PhotoSaver.scaled(graded, 240).asImageBitmap() }
                thumbnails[shot.id] = lastShot!!
                neutral.recycle()
                graded.recycle()
                refreshShots()
                show(L.t("Saved"))
            }
            return true
        } catch (e: Exception) {
            Diagnostics.log("capture: ${e.message}")
            KaonaSounds.play(KaonaSounds.Sound.ERROR)
            show(e.message ?: L.t("Could not save the photo"))
            return false
        }
    }

    fun toggleRecording() {
        Haptics.tick()
        if (camera.isRecording) {
            camera.stopRecording()
            return
        }
        val app = getApplication<Application>()
        val audio = androidx.core.content.ContextCompat.checkSelfPermission(app, android.Manifest.permission.RECORD_AUDIO) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED
        val kind = if (lapse > 1) "Time-lapse" else "Video"
        camera.startRecording(audio) { uri, seconds ->
            if (uri == null) {
                show(L.t("Could not save the video"))
                return@startRecording
            }
            viewModelScope.launch(Dispatchers.IO) {
                ShotStore.write(Shot(
                    id = ShotStore.newId(), date = System.currentTimeMillis(), uri = uri,
                    video = VideoNote(kind, if (lapse > 1) seconds / lapse else seconds),
                ), null)
                withContext(Dispatchers.Main) {
                    refreshShots()
                    show(L.t("Saved"))
                }
            }
        }
    }

    private fun decodeUpright(jpeg: ByteArray, rotation: Int, mirror: Boolean): Bitmap {
        val decoded = BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size)
        if (rotation == 0 && !mirror) return decoded
        val matrix = Matrix().apply {
            postRotate(rotation.toFloat())
            if (mirror) postScale(-1f, 1f)
        }
        val turned = Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
        decoded.recycle()
        return turned
    }

    // MARK: - Look cards and the gallery

    /** One small rendering of the sample photograph per look, for the strip. */
    var lookPreviews by mutableStateOf<Map<String, ImageBitmap>>(emptyMap())
        private set

    private suspend fun renderLookPreviews(looks: List<Look>, scene: Bitmap? = null) {
        val app = getApplication<Application>()
        // Each look on the scene in front of the camera when there is one - in
        // the demo, its photograph - as the iPhone's cards are; else the sample.
        val sample = scene ?: withContext(Dispatchers.IO) {
            (if (Demo.isOn) demoFrame else null) ?: app.assets.open("look-sample.jpg").use { BitmapFactory.decodeStream(it) }
        } ?: return
        val small = if (sample.width == 174) sample
            else Bitmap.createScaledBitmap(sample, 174, (174f * sample.height / sample.width).toInt(), true)
        val rendered = HashMap<String, ImageBitmap>()
        rendered[""] = small.asImageBitmap()
        for (look in looks) {
            val card = withContext(Dispatchers.Default) {
                RenderSettings(look = look, intensity = 1f, cropsToAspect = false).takingDetail()
                    .adaptedTo(small, Prefs.adaptivePresets)
            }
            rendered[look.id] = stills.render(small, card).asImageBitmap()
        }
        lookPreviews = rendered
    }

    private var cardsBusy = false

    /**
     * While the look panel is open, its cards show each look on the live scene,
     * refreshed about once a second; closed, nothing is read back for them.
     */
    fun lookCardsLive(on: Boolean) {
        camera.processor.onNeutralFrame = if (on && !Demo.isOn) { frame ->
            viewModelScope.launch {
                if (cardsBusy || looks.isEmpty()) return@launch
                cardsBusy = true
                try {
                    renderLookPreviews(looks, upright(frame))
                } finally {
                    cardsBusy = false
                }
            }
        } else null
    }

    /**
     * A frame read back from the camera, stood upright: when it arrives in the
     * sensor's own orientation - landscape, under a portrait screen - it is
     * turned as the viewfinder turns it.
     */
    private fun upright(frame: Bitmap): Bitmap =
        if (frame.width > frame.height && !videoMode) turned(frame, camera.sensorRotationDegrees) else frame

    fun refreshShots() {
        viewModelScope.launch {
            val loaded = withContext(Dispatchers.IO) { ShotStore.load() }
            shots = loaded
            if (lastShot == null) loaded.firstOrNull()?.let { first ->
                loadThumbnail(first)?.let { lastShot = it }
            }
        }
    }

    suspend fun loadThumbnail(shot: Shot): ImageBitmap? {
        thumbnails[shot.id]?.let { return it }
        val app = getApplication<Application>()
        val image = withContext(Dispatchers.IO) {
            runCatching { app.contentResolver.loadThumbnail(shot.uri, Size(320, 320), null).asImageBitmap() }
                .getOrNull()
        }
        if (image != null) thumbnails[shot.id] = image
        return image
    }

    /** done/total while a look is being applied to several photographs. */
    var batchProgress by mutableStateOf<Pair<Int, Int>?>(null)
        private set

    /** How many the batch that just ended saved, for the check shown for a moment in its place. */
    var batchFinished by mutableStateOf<Int?>(null)
        private set

    /**
     * [lookId] for each of [targets], re-developed from its original with its
     * own grain, white balance and the rest - saved as new photographs, the
     * originals untouched.
     */
    fun applyLook(lookId: String, strength: Float, targets: List<Shot>) {
        val app = getApplication<Application>()
        viewModelScope.launch {
            var done = 0
            var saved = 0
            batchProgress = 0 to targets.size
            for (shot in targets) {
                try {
                    val original = withContext(Dispatchers.IO) {
                        com.lucasmoreau.kaona.photos.Originals.open(app, shot)
                    } ?: continue
                    val recipe = (shot.recipe ?: ShotRecipe()).copy(lookId = lookId, intensity = strength, name = "")
                    val settings = withContext(Dispatchers.Default) {
                        com.lucasmoreau.kaona.photos.Originals.settingsFor(recipe).adaptedTo(original.bitmap, Prefs.adaptivePresets)
                    }
                    val graded = stills.render(original.bitmap, settings)
                    withContext(Dispatchers.IO) {
                        val uri = PhotoSaver.saveBitmap(app, graded,
                            "KAONA_" + java.text.SimpleDateFormat("yyyyMMdd_HHmmss_SSS", java.util.Locale.US).format(java.util.Date()),
                            (Prefs.jpegQuality * 100).toInt(), null, null)
                        val sidecar = PhotoSaver.jpeg(PhotoSaver.scaled(original.bitmap, Prefs.previewEdge), 90)
                        ShotStore.write(Shot(id = ShotStore.newId(), date = System.currentTimeMillis(), uri = uri,
                            neutralUri = shot.neutralUri, recipe = recipe,
                            latitude = shot.latitude, longitude = shot.longitude), sidecar)
                    }
                    graded.recycle()
                    original.bitmap.recycle()
                    saved++
                } catch (e: Exception) {
                    Diagnostics.log("batch: ${shot.id} - ${e.message}")
                }
                done++
                batchProgress = done to targets.size
            }
            batchProgress = null
            batchFinished = saved
            KaonaSounds.play(if (saved > 0) KaonaSounds.Sound.DONE else KaonaSounds.Sound.ERROR)
            refreshShots()
            launch {
                delay(1800)
                if (batchFinished == saved) batchFinished = null
            }
            show(if (done == 1) L.f("%lld photo saved", done) else L.f("%lld photos saved", done))
        }
    }

    /** Forgets [shot] here; the library copy is the gallery screen's to delete. */
    fun forget(shot: Shot) {
        ShotStore.remove(shot.id)
        Starred.set(getApplication(), shot.id, false)
        thumbnails.remove(shot.id)
        shots = shots.filter { it.id != shot.id }
    }

    /** Files an edit the editor saved, so the gallery shows it next to its original. */
    fun recordEdit(uri: Uri, recipe: ShotRecipe?, edit: org.json.JSONObject, neutralJpeg: ByteArray?, from: Shot?,
                   replaces: Shot? = null) {
        // An edit updated in place keeps its place in the gallery, under a new picture.
        replaces?.let { thumbnails.remove(it.id) }
        viewModelScope.launch(Dispatchers.IO) {
            ShotStore.write(Shot(
                id = replaces?.id ?: ShotStore.newId(), date = replaces?.date ?: System.currentTimeMillis(), uri = uri,
                neutralUri = replaces?.neutralUri ?: from?.neutralUri, recipe = recipe, edit = edit,
                latitude = from?.latitude ?: replaces?.latitude, longitude = from?.longitude ?: replaces?.longitude,
            ), neutralJpeg)
            withContext(Dispatchers.Main) { refreshShots() }
        }
    }

    /** The camera rests while something covers it, as on the iPhone. */
    var away by mutableStateOf(false)
        private set

    fun changeAway(value: Boolean) {
        if (away == value) return
        away = value
        // A long exposure needs the camera's frames to the end; covered, it is given up.
        if (value) camera.processor.cancelStack()
        if (value) camera.pause() else bindRequest++
    }

    fun show(message: String) {
        toast = message
        viewModelScope.launch {
            delay(2000)
            if (toast == message) toast = null
        }
    }

    override fun onCleared() {
        camera.release()
        stills.release()
        location.stop()
        level.stop()
    }

    val isRunning get() = camera.status.value == CameraStatus.RUNNING

    companion object {
        /** The link a code holds, if it holds one: with its scheme, or a bare "www.example.com" given https. */
        fun link(code: String): Uri? {
            val text = code.trim()
            val parsed = runCatching { Uri.parse(text) }.getOrNull()
            if (parsed != null && parsed.scheme?.lowercase() in setOf("http", "https") && !parsed.host.isNullOrEmpty()) {
                return parsed
            }
            if (!text.contains(" ") && text.contains(".") && !text.contains("@")) {
                val bare = Uri.parse("https://$text")
                if (!bare.host.isNullOrEmpty()) return bare
            }
            return null
        }
    }
}
