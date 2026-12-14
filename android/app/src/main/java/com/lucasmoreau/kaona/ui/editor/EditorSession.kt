package com.lucasmoreau.kaona.ui.editor

import android.app.Application
import android.graphics.Bitmap
import android.graphics.RectF
import android.net.Uri
import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.core.content.edit
import com.lucasmoreau.kaona.CameraViewModel
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.app.Prefs
import com.lucasmoreau.kaona.photos.PhotoSaver
import com.lucasmoreau.kaona.photos.Shot
import com.lucasmoreau.kaona.photos.ShotRecipe
import com.lucasmoreau.kaona.render.AspectRatio
import com.lucasmoreau.kaona.render.CubeLut
import com.lucasmoreau.kaona.render.Look
import com.lucasmoreau.kaona.render.LookCatalog
import com.lucasmoreau.kaona.render.LookRepository
import com.lucasmoreau.kaona.render.RenderSettings
import com.lucasmoreau.kaona.render.RgbImage
import com.lucasmoreau.kaona.render.eraser.ErasePatch
import com.lucasmoreau.kaona.render.eraser.EraseStroke
import com.lucasmoreau.kaona.render.eraser.ObjectEraser
import com.lucasmoreau.kaona.render.preset.AdaptiveBase
import com.lucasmoreau.kaona.render.preset.AdaptiveCorrection
import com.lucasmoreau.kaona.render.preset.LightroomPreset
import com.lucasmoreau.kaona.render.preset.MagicWand
import com.lucasmoreau.kaona.render.preset.toCubeText
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Re-grades one photograph - the iPhone's PhotoEditor, without its views.
 *
 * Every adjustment - the Basic sliders, the point curves, the colour bands,
 * Auto - is expressed as settings on a Lightroom preset and baked into a LUT,
 * because that engine evaluates any combination of them in one pass. With a
 * preset selected, its own settings are the starting point; with one of the
 * app's looks, the adjustments are laid over that look; with none, they start
 * from nothing.
 *
 * The preview is rendered at screen size, from the full-size source kept on
 * the GPU; the full resolution is rendered once, at save.
 */
class EditorSession(
    private val app: Application,
    private val model: CameraViewModel,
    /** The upright, full-size photograph being graded. */
    val source: Bitmap,
    /** Set when the source is not the full-size original, so the limit is stated instead of discovered. */
    val originNote: String?,
    /** The gallery's photograph this came from, or null for one picked from the library. */
    private val from: Shot?,
    /** Where [source] was read from - recorded with the edit, so it can be reopened from there. */
    private val sourceUri: Uri?,
    /** An earlier edit being changed: saving updates that photograph instead of adding another. */
    private val replacing: Shot?,
    private val scope: CoroutineScope,
) {
    enum class Tab(val label: String) { ADJUST("Adjust"), CURVES("Curves"), COLOUR("Colour"), CROP("Crop"), FINISH("Finish") }

    /** Settings copied from one photograph, for pasting onto the next - for as long as the app runs. */
    object Clipboard {
        var state: EditState? = null
    }

    // MARK: - State

    var lookId by mutableStateOf<String?>(null); private set
    var intensity by mutableFloatStateOf(1f); private set
    var grain by mutableFloatStateOf(0f); private set
    var halation by mutableFloatStateOf(0f); private set
    var blackPoint by mutableFloatStateOf(0f); private set
    var temperature by mutableFloatStateOf(0f); private set
    var tint by mutableFloatStateOf(0f); private set
    var vignette by mutableFloatStateOf(0f); private set
    var lensCharacter by mutableFloatStateOf(0f); private set

    /** Lightroom settings as currently adjusted - Basic panel and HSL. */
    var values by mutableStateOf<Map<String, Double>>(emptyMap()); private set
    /** Point curves as currently shaped, Master / Red / Green / Blue. */
    var curves by mutableStateOf<Map<String, List<LightroomPreset.Point>>>(emptyMap()); private set
    var curveChannel by mutableStateOf("Master")
    var colourBand by mutableStateOf("Orange")

    /**
     * The wand: on or off, how strongly, what it suggested, and what it has
     * added to each slider so far - so turning it down or off takes back
     * exactly that, and leaves whatever was moved by hand.
     */
    var wandOn by mutableStateOf(false); private set
    var wandStrength by mutableDoubleStateOf(1.0); private set
    var wandSuggestion by mutableStateOf<MagicWand.Suggestion?>(null); private set
    private var wandApplied: Map<String, Double> = emptyMap()
    /** The Master curve before the wand set its own, and the one it set. */
    private var wandCurveBase: List<LightroomPreset.Point>? = null
    private var wandCurveSet: List<LightroomPreset.Point>? = null

    var tab by mutableStateOf(Tab.ADJUST); private set

    var preview by mutableStateOf<ImageBitmap?>(null); private set
    var original by mutableStateOf<ImageBitmap?>(null); private set
    private var previewBitmap: Bitmap? = null
    /** The adaptive base for this photograph, measured once from its neutral. */
    private var adaptive: AdaptiveCorrection? = null
    var comparing by mutableStateOf(false)
    var showsControls by mutableStateOf(true)
    var isSaving by mutableStateOf(false); private set
    /** Counts failed saves, so the Save button shakes once for each (the kit's confirm). */
    var saveFailures by mutableIntStateOf(0); private set
    var message by mutableStateOf<String?>(null)

    /** Framing: turns, straightening, aspect, zoom and position. */
    var crop by mutableStateOf(CropState()); private set
    private var dragStart: Pair<Double, Double>? = null

    /**
     * Edit history. A state is recorded once the controls have been still for
     * a moment, so a slider drag is one step rather than a hundred.
     */
    private val undoStack = mutableStateListOf<EditState>()
    private val redoStack = mutableStateListOf<EditState>()
    private var committed by mutableStateOf<EditState?>(null)
    private var commitJob: Job? = null

    /**
     * The eraser: the strokes as drawn, in order, and what each one left -
     * worked out one after another, each over the photograph as the ones
     * before it left it.
     */
    var erase by mutableStateOf<List<EraseStroke>>(emptyList()); private set
    private val erasePatches = ArrayList<Pair<EraseStroke, List<ErasePatch>>>()
    private var patchCount by mutableIntStateOf(0)
    private var eraseWorking by mutableStateOf(false)
    private var rebuilding by mutableStateOf(false)
    /** Painting instead of tapping and holding. */
    var erasing by mutableStateOf(false); private set
    /** The stroke under the finger, and the last one until it is filled, in the photo area's pixels. */
    var liveStroke by mutableStateOf<List<Offset>>(emptyList()); private set
    var pendingStroke by mutableStateOf<List<Offset>?>(null); private set
    /** The brush's radius, in dp on the screen. */
    var brushSize by mutableFloatStateOf(Prefs.store.getFloat("kaona.erase.brush", 22f)); private set
    /** The source with every stroke's patches laid over it, in order. */
    private var edited: Bitmap = source

    val eraseBusy: Boolean get() = eraseWorking || rebuilding || patchCount < erase.size

    // MARK: - Derived

    val looks: List<Look> get() = model.looks
    val selectedLook: Look? get() = lookId?.let { id -> looks.firstOrNull { it.id == id } }

    /** What the adjustments start from: the selected preset, or nothing. */
    private val basePreset: LightroomPreset get() = selectedLook?.preset ?: LightroomPreset.IDENTITY

    /** One of the app's own looks, which the adjustments are laid over; null for a preset and for no look. */
    val baseCube: CubeLut? get() = selectedLook?.takeIf { !it.isPreset }?.lut

    val currentState: EditState
        get() = EditState(lookId, intensity, grain, halation, blackPoint, temperature, tint, vignette, lensCharacter,
            values, curves, crop, erase.ifEmpty { null })

    val canUndo: Boolean get() = undoStack.isNotEmpty() || (committed != null && committed != currentState)
    val canRedo: Boolean get() = redoStack.isNotEmpty()

    /** The adjustments baked into a small LUT for the preview, and the name the GPU caches it under. */
    private var adjustedLut: CubeLut? = null
    private var adjustedKey: String? = null
    private var bakeJob: Job? = null
    private var bakes = 0

    private fun settings(lut: CubeLut? = adjustedLut, lutKey: String? = adjustedKey): RenderSettings {
        val look = selectedLook
        return RenderSettings(
            look = look,
            intensity = intensity,
            grain = grain,
            halation = halation,
            blackPoint = blackPoint,
            aspect = AspectRatio.FOUR_THREE,
            cropsToAspect = false,
            temperature = temperature,
            tint = tint,
            vignette = vignette,
            lensCharacter = lensCharacter,
            clarity = (values["Clarity2012"] ?: 0.0).toFloat(),
            texture = (values["Texture"] ?: 0.0).toFloat(),
            dehaze = (values["Dehaze"] ?: 0.0).toFloat(),
            // A preset gets the photograph's adaptive base, as at the shutter.
            adaptive = if (look?.isPreset == true && Prefs.adaptivePresets) adaptive?.scale() else null,
            lut = lut,
            lutKey = lutKey,
        )
    }

    // MARK: - Opening

    /**
     * Every setting where the look starts it - or where an earlier edit was
     * left - then the original for comparing, its adaptive base, and the
     * first render.
     */
    fun start(initial: EditState?) {
        loadValues()
        if (initial != null) {
            apply(initial)
            Diagnostics.log("editor: reopened an edit with its settings")
        } else {
            scheduleBake()
            committed = currentState
        }
        scope.launch {
            val neutral = renderOriginalNow() ?: return@launch
            // Measured on the neutral just rendered: the photograph at preview
            // size, the full frame would only be slower to read the same tones from.
            adaptive = withContext(Dispatchers.Default) { AdaptiveBase.correction(RgbImage.from(neutral, 512)) }
            render()
        }
        render()
    }

    // MARK: - Changes

    fun chooseLook(id: String?) {
        if (id == lookId) return
        lookId = id
        loadValues()
        scheduleBake()
        render()
        scheduleCommit()
    }

    fun changeValue(key: String, value: Double) {
        values = values + (key to value)
        // The spatial three are not in the LUT; they only need a new render.
        if (key in SPATIAL) render() else scheduleBake()
        scheduleCommit()
    }

    fun changeCurve(channel: String, points: List<LightroomPreset.Point>) {
        curves = curves + (channel to points)
        scheduleBake()
        scheduleCommit()
    }

    fun resetCurve() = changeCurve(curveChannel, basePreset.curvePoints(curveChannel))

    /** Back to the preset as imported - or every adjustment undone on a look or on none. */
    fun resetAdjustments() {
        loadValues()
        scheduleBake()
        render()
        scheduleCommit()
    }

    fun changeIntensity(v: Float) { intensity = v; finishChanged() }
    fun changeGrain(v: Float) { grain = v; finishChanged() }
    fun changeHalation(v: Float) { halation = v; finishChanged() }
    fun changeBlackPoint(v: Float) { blackPoint = v; finishChanged() }
    fun changeTemperature(v: Float) { temperature = v; finishChanged() }
    fun changeTint(v: Float) { tint = v; finishChanged() }
    fun changeVignette(v: Float) { vignette = v; finishChanged() }
    fun changeLens(v: Float) { lensCharacter = v; finishChanged() }

    private fun finishChanged() {
        render()
        scheduleCommit()
    }

    fun changeCrop(value: CropState) {
        if (value == crop) return
        crop = value
        render()
        renderOriginal()
        scheduleCommit()
    }

    fun selectTab(value: Tab) {
        tab = value
        erasing = false
    }

    // MARK: - Framing

    fun ratioChosen(ratio: CropRatio) = changeCrop(crop.copy(ratio = ratio, shiftX = 0.0, shiftY = 0.0))

    fun rotate() = changeCrop(crop.copy(turns = crop.turns - 1, shiftX = 0.0, shiftY = 0.0))

    fun flipFrame() = changeCrop(crop.copy(
        landscape = !(crop.landscape ?: Framing.isLandscapeAfterTurns(crop, source.width, source.height)),
        shiftX = 0.0, shiftY = 0.0))

    fun resetCrop() = changeCrop(CropState())

    /** Moves the frame by a drag on the photograph, [drawnWidth] being the width the picture is drawn at. */
    fun dragFrame(tx: Float, ty: Float, drawnWidth: Float) {
        val start = dragStart ?: (crop.shiftX to crop.shiftY).also { dragStart = it }
        changeCrop(Framing.dragged(crop, start.first, start.second, tx.toDouble(), ty.toDouble(),
            drawnWidth.toDouble(), source.width, source.height))
    }

    fun endDrag() {
        dragStart = null
    }

    // MARK: - History

    private fun scheduleCommit() {
        commitJob?.cancel()
        commitJob = scope.launch {
            delay(600)
            commitState()
        }
    }

    private fun commitState() {
        val now = currentState
        val last = committed
        if (last == null) {
            committed = now
            return
        }
        if (last == now) return
        undoStack.add(last)
        if (undoStack.size > 60) undoStack.removeAt(0)
        redoStack.clear()
        committed = now
    }

    fun undo() {
        commitJob?.cancel()
        commitState()
        val previous = undoStack.removeLastOrNull() ?: return
        redoStack.add(currentState)
        apply(previous)
    }

    fun redo() {
        commitJob?.cancel()
        val next = redoStack.removeLastOrNull() ?: return
        undoStack.add(currentState)
        apply(next)
    }

    fun copySettings() {
        Clipboard.state = currentState
        message = L.t("Settings copied")
    }

    /** Settings from another photograph; this one keeps its own framing and erasing. */
    fun paste() {
        val copied = Clipboard.state ?: return
        commitJob?.cancel()
        commitState()
        val state = copied.copy(crop = crop, erase = erase.ifEmpty { null })
        undoStack.add(currentState)
        redoStack.clear()
        apply(state)
        message = L.t("Settings pasted")
    }

    private fun apply(state: EditState) {
        // The restored sliders already include whatever the wand had added.
        resetWand()
        committed = state
        lookId = state.lookId
        intensity = state.intensity
        grain = state.grain
        halation = state.halation
        blackPoint = state.blackPoint
        temperature = state.temperature
        tint = state.tint
        vignette = state.vignette
        lensCharacter = state.lensCharacter
        values = state.values
        curves = state.curves
        val reframed = crop != state.crop
        crop = state.crop
        erase = state.erase ?: emptyList()
        syncErase()
        scheduleBake()
        render()
        if (reframed) renderOriginal()
    }

    // MARK: - Values

    /** Puts every setting and curve back where the look starts them. */
    private fun loadValues() {
        adjustedLut = null
        adjustedKey = null
        resetWand()
        val base = basePreset
        val fresh = HashMap<String, Double>()
        for (control in LightroomPreset.EDITABLE) fresh[control.key] = base.current(control.key)
        for (band in LightroomPreset.COLOUR_BANDS) {
            for (kind in BAND_KINDS) fresh[kind + band] = base.current(kind + band)
        }
        values = fresh
        curves = LightroomPreset.CURVE_CHANNELS.associateWith { base.curvePoints(it) }
        // A preset's grain and vignette live on the Finish side, because they
        // are this app's own effects - but they belong to the preset.
        selectedLook?.preset?.let {
            grain = it.grain.toFloat()
            vignette = it.vignette.toFloat()
        }
    }

    /** True when nothing has been changed from where the look starts. */
    private val isUnedited: Boolean
        get() {
            val base = basePreset
            for ((key, value) in values) if (abs(value - base.current(key)) > 1e-6) return false
            for ((channel, points) in curves) if (points != base.curvePoints(channel)) return false
            return true
        }

    /**
     * Re-bakes the adjustments, small, for the preview: seventeen points a side
     * rather than thirty-three, seven times fewer colours, which is what keeps
     * a slider live. Each movement cancels the bake before it.
     */
    private fun scheduleBake() {
        bakeJob?.cancel()
        // Nothing changed on one of the app's looks, or on none: the look as it is.
        if (isUnedited && selectedLook?.isPreset != true) {
            if (adjustedLut != null) {
                adjustedLut = null
                adjustedKey = null
                render()
            }
            return
        }
        val preset = basePreset.adjusted(values, curves)
        val cube = baseCube
        bakeJob = scope.launch {
            delay(40)
            val started = SystemClock.elapsedRealtime()
            val lut = withContext(Dispatchers.Default) { preset.lut(17, cube) }
            Diagnostics.log("editor: preset re-baked in ${SystemClock.elapsedRealtime() - started} ms")
            adjustedLut = lut
            adjustedKey = "edit-${++bakes}"
            render()
        }
    }

    // MARK: - Wand

    /**
     * On: analyses the picture as it stands and adds its suggestions to the
     * sliders at full strength. Off: takes back exactly what it added.
     */
    fun toggleWand() {
        if (wandOn) {
            applyWand(0.0)
            resetWand()
            return
        }
        val shown = previewBitmap ?: return
        val faded = (curves["Master"]?.firstOrNull()?.y ?: 0.0) > 10
        scope.launch {
            var suggestion = withContext(Dispatchers.Default) { MagicWand.suggest(RgbImage.from(shown, 512), faded) }
            // The curve goes into Master when Master is still straight - visible
            // and editable in the Curves tab. Over a preset's own curve it would
            // erase the preset, so then its effect is carried by the sliders.
            val master = curves["Master"] ?: LightroomPreset.STRAIGHT
            if (suggestion.curve != null && master == LightroomPreset.STRAIGHT) {
                wandCurveBase = master
            } else {
                suggestion = suggestion.copy(curve = null, deltas = suggestion.deltas + suggestion.curveAsSliders)
            }
            wandSuggestion = suggestion
            wandOn = true
            wandStrength = 1.0
            selectTab(Tab.ADJUST)
            applyWand(1.0)
        }
    }

    fun changeWandStrength(value: Double) {
        wandStrength = value
        if (wandOn) applyWand(value)
    }

    /** Sets the wand's contribution to [strength] of its suggestion, moving each slider by the difference. */
    private fun applyWand(strength: Double) {
        val suggestion = wandSuggestion ?: return
        val updated = values.toMutableMap()
        val applied = wandApplied.toMutableMap()
        for ((key, delta) in suggestion.deltas) {
            val target = delta * strength
            val range = LightroomPreset.EDITABLE.firstOrNull { it.key == key }?.range ?: -100.0..100.0
            updated[key] = ((updated[key] ?: 0.0) + target - (applied[key] ?: 0.0)).coerceIn(range)
            applied[key] = target
        }
        val warmth = suggestion.temperature * strength
        temperature = (temperature + warmth - (applied["temperature"] ?: 0.0)).coerceIn(-1.0, 1.0).toFloat()
        applied["temperature"] = warmth
        wandApplied = applied
        values = updated

        // The curve, blended from straight towards the suggestion by the
        // strength - but only while it is still the one the wand set: a curve
        // shaped by hand since belongs to the photographer.
        val target = suggestion.curve
        val base = wandCurveBase
        if (target != null && base != null && (curves["Master"] ?: LightroomPreset.STRAIGHT) == (wandCurveSet ?: base)) {
            val blended = if (strength <= 0) base else target.map {
                LightroomPreset.Point(it.x, it.x + (it.y - it.x) * strength)
            }
            curves = curves + ("Master" to blended)
            wandCurveSet = blended
        }
        scheduleBake()
        render()
        scheduleCommit()
    }

    private fun resetWand() {
        wandOn = false
        wandSuggestion = null
        wandApplied = emptyMap()
        wandStrength = 1.0
        wandCurveBase = null
        wandCurveSet = null
    }

    // MARK: - Eraser

    fun toggleEraser() {
        erasing = !erasing
        liveStroke = emptyList()
    }

    fun changeBrush(value: Float) {
        brushSize = value
        Prefs.store.edit { putFloat("kaona.erase.brush", value) }
    }

    fun extendStroke(point: Offset, minStep: Float) {
        if (!erasing) return
        val last = liveStroke.lastOrNull()
        if (last != null && (point - last).getDistance() < minStep) return
        liveStroke = liveStroke + point
    }

    /** The finger lifted: the stroke, in the source's terms, joins the edit. [brush] is the radius in pixels. */
    fun finishStroke(drawn: RectF?, brush: Float) {
        val points = liveStroke
        liveStroke = emptyList()
        if (!erasing || points.isEmpty() || drawn == null || drawn.width() <= 0f) return
        val framedWidth = Framing.geometry(crop, source.width, source.height)?.width ?: source.width.toDouble()
        val radius = brush * framedWidth / drawn.width() / max(source.width, source.height)
        // A loop: back near where it began, around something bigger than the brush.
        var closed = false
        if (points.size > 8) {
            val span = max(points.maxOf { it.x } - points.minOf { it.x }, points.maxOf { it.y } - points.minOf { it.y })
            val gap = (points.first() - points.last()).getDistance()
            closed = span > brush * 5 && gap < max(brush * 2.5f, span * 0.2f)
        }
        pendingStroke = points
        val stroke = EraseStroke(points.map {
            Framing.sourcePoint(crop, source.width, source.height,
                ((it.x - drawn.left) / drawn.width()).toDouble(), ((it.y - drawn.top) / drawn.height()).toDouble())
        }, radius, closed)
        erase = erase + stroke
        syncErase()
        scheduleCommit()
    }

    /** A stroke given up - a second finger came down to zoom - leaves nothing. */
    fun cancelStroke() {
        liveStroke = emptyList()
    }

    /** The demo's stroke, as if a finger were on the photograph. */
    fun demoStroke(points: List<Offset>) {
        liveStroke = points
    }

    fun undoStroke() {
        if (erase.isEmpty()) return
        erase = erase.dropLast(1)
        syncErase()
        scheduleCommit()
    }

    fun clearStrokes() {
        if (erase.isEmpty()) return
        erase = emptyList()
        syncErase()
        scheduleCommit()
    }

    fun stopErasing() {
        erasing = false
    }

    /**
     * Brings the patches in line with the strokes: drops those of strokes that
     * are gone - undone, cleared - and fills the next one still missing.
     */
    private fun syncErase() {
        var kept = 0
        while (kept < erasePatches.size && kept < erase.size && erasePatches[kept].first == erase[kept]) kept++
        if (kept < erasePatches.size) {
            while (erasePatches.size > kept) erasePatches.removeAt(erasePatches.lastIndex)
            patchCount = erasePatches.size
            rebuildEdited()
        }
        if (eraseWorking) return
        if (erasePatches.size >= erase.size) {
            pendingStroke = null
            return
        }
        val index = erasePatches.size
        val stroke = erase[index]
        val earlier = erasePatches.flatMap { it.second }
        val fresh = pendingStroke != null
        eraseWorking = true
        scope.launch {
            val started = SystemClock.elapsedRealtime()
            val outcome = withContext(Dispatchers.Default) {
                runCatching { ObjectEraser.patch(stroke, source, earlier) }
                    .getOrElse {
                        Diagnostics.log("editor: eraser failed - ${it.message}")
                        ObjectEraser.Result.Failed(ObjectEraser.Failure.EMPTY)
                    }
            }
            val elapsed = SystemClock.elapsedRealtime() - started
            eraseWorking = false
            // Kept only if the strokes before it are still the ones it was filled over.
            if (index == erasePatches.size && index < erase.size && erase[index] == stroke) {
                when (outcome) {
                    is ObjectEraser.Result.Success -> {
                        erasePatches.add(stroke to outcome.patches)
                        Diagnostics.log("editor: erased stroke ${index + 1} (${stroke.points.size} points" +
                            (if (stroke.closed) ", loop" else "") + ") in $elapsed ms, ${outcome.patches.size} patches")
                    }
                    is ObjectEraser.Result.Failed -> {
                        erasePatches.add(stroke to emptyList())
                        Diagnostics.log("editor: stroke ${index + 1} not erased - ${outcome.failure}")
                        if (fresh) {
                            message = if (outcome.failure == ObjectEraser.Failure.TOO_LARGE)
                                L.t("Too large to erase - try a smaller area.") else L.t("Nothing to erase there.")
                        }
                    }
                }
                patchCount = erasePatches.size
                rebuildEdited()
            }
            syncErase()
        }
    }

    private var rebuildJob: Job? = null

    /** The source with the patches laid over it - a full copy, made off the main thread. */
    private fun rebuildEdited() {
        val patches = erasePatches.flatMap { it.second }
        rebuildJob?.cancel()
        rebuilding = true
        rebuildJob = scope.launch {
            val laid = if (patches.isEmpty()) source
            else withContext(Dispatchers.Default) { ObjectEraser.laidOver(source, patches) }
            edited = laid
            rebuilding = false
            render()
        }
    }

    // MARK: - Rendering

    private var renderJob: Job? = null
    private var renderAgain = false

    /**
     * The preview, at most [PREVIEW_EDGE] on its long side. One at a time: a
     * change made while one is drawn asks for another once it is done, so a
     * drag ends on what it ends on without queueing every step it passed.
     */
    fun render() {
        renderAgain = true
        if (renderJob?.isActive == true) return
        renderJob = scope.launch {
            while (renderAgain) {
                renderAgain = false
                val base = edited
                val frame = Framing.frame(crop, base.width, base.height, PREVIEW_EDGE)
                val out = try {
                    model.stills.render(base, settings(), frame, keep = true)
                } catch (e: Exception) {
                    Diagnostics.log("editor: preview failed - ${e.message}")
                    null
                } ?: continue
                previewBitmap = out
                preview = out.asImageBitmap()
            }
        }
    }

    private var originalJob: Job? = null
    private var originalAgain = false

    /**
     * The photograph with nothing applied, framed like the edit, for holding
     * to compare - one at a time, as the preview is.
     */
    private fun renderOriginal() {
        originalAgain = true
        if (originalJob?.isActive == true) return
        originalJob = scope.launch {
            while (originalAgain) {
                originalAgain = false
                renderOriginalNow()
            }
        }
    }

    private suspend fun renderOriginalNow(): Bitmap? {
        val frame = Framing.frame(crop, source.width, source.height, PREVIEW_EDGE)
        return try {
            model.stills.render(source, RenderSettings.NEUTRAL.copy(cropsToAspect = false), frame, keep = true)
                .also { original = it.asImageBitmap() }
        } catch (e: Exception) {
            Diagnostics.log("editor: original failed - ${e.message}")
            null
        }
    }

    // MARK: - Saving

    /**
     * Renders the edit at full size and files it: over the earlier edit when
     * one is being changed, as a new photograph otherwise. [onSaved] closes
     * the editor.
     */
    fun save(onSaved: () -> Unit) {
        if (isSaving || eraseBusy) return
        isSaving = true
        message = null
        val wasEdited = !isUnedited || selectedLook?.isPreset == true
        val preset = basePreset.adjusted(values, curves)
        val cube = baseCube
        val state = currentState
        val base = edited
        val frameCrop = crop
        val look = selectedLook
        val recipe = ShotRecipe(lookId = look?.id ?: "", intensity = intensity, grain = grain, halation = halation,
            blackPoint = blackPoint, temperature = temperature, tint = tint, vignette = vignette, lens = lensCharacter,
            aspect = from?.recipe?.aspect ?: "4:3", name = "")
        scope.launch {
            try {
                // The preview's seventeen-point cube becomes a full one for the file.
                val lut = if (wasEdited) withContext(Dispatchers.Default) { preset.lut(33, cube) } else null
                val finalSettings = settings(lut = lut, lutKey = lut?.let { "save-${SystemClock.elapsedRealtimeNanos()}" })
                val graded = model.stills.render(base, finalSettings, Framing.frame(frameCrop, base.width, base.height, 0))
                Diagnostics.log("editor save: source ${base.width}x${base.height} out ${graded.width}x${graded.height}")
                if (graded.width < 1 || graded.height < 1) {
                    isSaving = false
                    message = L.t("Nothing to save - the image has no usable extent.")
                    return@launch
                }
                // What is filed as this edit's neutral: the framed source, as the
                // rest of the gallery keeps it, small.
                val neutral = model.stills.render(base, RenderSettings.NEUTRAL.copy(cropsToAspect = false),
                    Framing.frame(frameCrop, base.width, base.height, Prefs.previewEdge))
                val quality = (Prefs.jpegQuality * 100).roundToInt()
                val record = JSONObject().put("state", state.toJson())
                sourceUri?.let { record.put("source", it.toString()) }
                val neutralJpeg = withContext(Dispatchers.IO) { PhotoSaver.jpeg(neutral, 90) }
                // Once the file is being written, it is finished and filed even if
                // the editor goes away meanwhile: a photograph without its record,
                // or a record that no longer matches its pixels, is worse than a wait.
                val (uri, replaced) = withContext(Dispatchers.IO + kotlinx.coroutines.NonCancellable) {
                    val target = replacing?.let { old ->
                        // An earlier edit is updated where it is - one photograph,
                        // not a new copy each time it is touched.
                        runCatching { PhotoSaver.replace(app, old.uri, graded, quality, sourceUri); old.uri }
                            .onFailure { Diagnostics.log("editor save: cannot update in place - ${it.message}") }
                            .getOrNull()
                    }
                    (target ?: PhotoSaver.saveEdit(app, graded, quality, sourceUri)) to (target != null)
                }
                withContext(kotlinx.coroutines.NonCancellable) {
                    model.recordEdit(uri, recipe, record, neutralJpeg, from, replaces = if (replaced) replacing else null)
                }
                Diagnostics.log("editor save: " + if (replaced) "edit updated in place" else "written to the library ($uri)")
                isSaving = false
                com.lucasmoreau.kaona.app.KaonaSounds.play(com.lucasmoreau.kaona.app.KaonaSounds.Sound.DONE)
                onSaved()
            } catch (e: Exception) {
                Diagnostics.log("editor save failed: ${e.message}")
                com.lucasmoreau.kaona.app.KaonaSounds.play(com.lucasmoreau.kaona.app.KaonaSounds.Sound.ERROR)
                isSaving = false
                saveFailures++
                message = e.message ?: L.t("Something went wrong")
            }
        }
    }

    /** The name offered when the edit is kept as a preset. */
    fun suggestedPresetName(): String = selectedLook?.name?.let { L.f("%@ edit", it) } ?: L.t("My preset")

    /**
     * Keeps the current adjustments as a look of their own: a Lightroom XMP when
     * they are built on a preset or on nothing, which round-trips to Lightroom;
     * on one of the app's LUT looks, a LUT with the adjustments baked in - the
     * look underneath is not made of Lightroom settings.
     */
    fun savePreset(requested: String) {
        // No path in a look's name (LookCatalog.isSafeName).
        val name = requested.trim().replace("/", "-").replace("\\", "-")
        if (name.isEmpty()) return
        val preset = basePreset.adjusted(values, curves)
        val cube = baseCube
        val grain = grain.toDouble()
        val vignette = vignette.toDouble()
        scope.launch {
            try {
                withContext(Dispatchers.Default) {
                    if (cube != null) LookCatalog.importCube(app, name, preset.lut(33, cube).toCubeText(name))
                    else LookCatalog.importPreset(app, name, preset.xmp(name, grain, vignette))
                }
                Diagnostics.log("editor: saved preset $name as " + if (cube == null) "xmp" else "cube")
                message = L.f("Saved \"%@\" to your presets", name)
                LookRepository.reload()
            } catch (e: Exception) {
                message = e.message ?: L.t("Something went wrong")
            }
        }
    }

    /** Gives back what the GPU keeps for this photograph. */
    fun close() {
        model.stills.forget()
    }

    companion object {
        const val PREVIEW_EDGE = 1400
        private val SPATIAL = setOf("Clarity2012", "Texture", "Dehaze")
        private val BAND_KINDS = listOf("HueAdjustment", "SaturationAdjustment", "LuminanceAdjustment")
    }
}
