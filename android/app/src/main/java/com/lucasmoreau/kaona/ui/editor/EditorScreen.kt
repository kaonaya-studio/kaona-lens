package com.lucasmoreau.kaona.ui.editor

import androidx.compose.ui.input.pointer.AwaitPointerEventScope
import androidx.compose.ui.input.pointer.PointerEvent
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.runtime.rememberUpdatedState
import com.lucasmoreau.kaona.app.Demo
import android.app.Application
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.RectF
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Redo
import androidx.compose.material.icons.automirrored.filled.RotateLeft
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.AutoFixHigh
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material.icons.filled.CropRotate
import androidx.compose.material.icons.filled.Filter
import androidx.compose.material.icons.filled.Healing
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.lucasmoreau.kaona.CameraViewModel
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.photos.Originals
import com.lucasmoreau.kaona.photos.Shot
import com.lucasmoreau.kaona.photos.ShotStore
import com.lucasmoreau.kaona.render.preset.LightroomPreset
import com.lucasmoreau.kaona.store.Store
import com.lucasmoreau.kaona.ui.EditorRequest
import com.lucasmoreau.kaona.ui.Kaona
import com.lucasmoreau.kaona.ui.LabelledSlider
import com.lucasmoreau.kaona.ui.MonoText
import com.lucasmoreau.kaona.ui.ProLocked
import com.lucasmoreau.kaona.ui.ToolIcon
import com.lucasmoreau.kaona.ui.ToolText
import com.lucasmoreau.kaona.ui.percent
import com.lucasmoreau.kaona.ui.signed
import kotlinx.coroutines.launch
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.util.Locale
import kotlin.math.abs
import kotlin.math.min

/** What the editor opened, and how to say so. */
private class Opened(
    val source: Bitmap,
    val note: String?,
    val sourceUri: Uri?,
    val initial: EditState?,
    val replacing: Shot?,
)

/**
 * The photograph to grade, at full size, in the iPhone's order: an edit's own
 * original, reopened with every setting where it was left; else the neutral
 * kept in the library; else the small neutral kept beside the gallery, with a
 * plain statement that it is that.
 */
private fun open(context: Context, request: EditorRequest): Opened? {
    request.importUri?.let { uri ->
        val bitmap = Originals.decode(context, uri, MAX_SOURCE) ?: return null
        return Opened(bitmap, null, uri, null, null)
    }
    val shot = request.shot ?: return null
    val edit = shot.edit
    if (edit != null) {
        val state = edit.optJSONObject("state")?.let { json ->
            runCatching { EditState.fromJson(json) }.onFailure { Diagnostics.log("editor: edit unreadable - ${it.message}") }.getOrNull()
        }
        val sourceUri = edit.optString("source").takeIf { it.isNotEmpty() }?.let(Uri::parse)
        sourceUri?.let { Originals.decode(context, it, MAX_SOURCE) }?.let {
            return Opened(it, L.t("Your earlier edit, as you left it. Saving updates this photo."), sourceUri, state, shot)
        }
        // The original is gone: the edit's own neutral, already framed and
        // erased - so the framing and the erasing are not done twice.
        val copy = ShotStore.neutralFile(shot.id).takeIf { it.exists() }?.let { BitmapFactory.decodeFile(it.absolutePath) }
            ?: return null
        return Opened(copy, L.f("The original is no longer kept - editing the %lldx%lld copy of this edit.", copy.width, copy.height),
            null, state?.copy(crop = CropState(), erase = null), shot)
    }
    shot.neutralUri?.let { uri -> Originals.decode(context, uri, MAX_SOURCE)?.let { return Opened(it, null, uri, null, null) } }
    ShotStore.neutralFile(shot.id).takeIf { it.exists() }?.let { BitmapFactory.decodeFile(it.absolutePath) }?.let {
        return Opened(it, L.f("No original kept for this frame - editing the %lldx%lld preview. Keep Neutral on when shooting to edit at full size.",
            it.width, it.height), null, null, null)
    }
    // Nothing kept beside it: the photograph itself is all there is.
    return Originals.decode(context, shot.uri, MAX_SOURCE)?.let { Opened(it, null, shot.uri, null, null) }
}

/**
 * The longest side the editor works at: a 48-megapixel import would take
 * hundreds of megabytes in every copy, and the screen and the file gain
 * nothing visible past this.
 */
private const val MAX_SOURCE = 6144

@Composable
fun EditorScreen(model: CameraViewModel, request: EditorRequest, onClose: () -> Unit, onPro: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var session by remember { mutableStateOf<EditorSession?>(null) }
    var failed by remember { mutableStateOf(false) }

    LaunchedEffect(request) {
        val opened = withContext(Dispatchers.IO) { open(context, request) }
        if (opened == null) {
            failed = true
            return@LaunchedEffect
        }
        Diagnostics.log("editor: original opened at ${opened.source.width}x${opened.source.height}" +
            if (opened.replacing != null) ", reopening an edit" else "")
        session = EditorSession(context.applicationContext as Application, model, opened.source, opened.note,
            request.shot, opened.sourceUri, opened.replacing, scope).also { it.start(opened.initial) }
    }
    DisposableEffect(Unit) {
        onDispose { session?.close() }
    }

    val current = session
    if (current == null) {
        Column(Modifier.fillMaxSize().background(Color.Black), verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally) {
            if (failed) {
                Text(L.t("This photo could not be opened."), color = Color.White.copy(alpha = 0.8f), fontSize = 15.sp)
                Text(L.t("Close"), color = Color.Black, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.padding(top = 20.dp).clip(RoundedCornerShape(50)).background(Color.White)
                        .clickable(onClick = onClose).padding(horizontal = 24.dp, vertical = 10.dp))
            } else {
                CircularProgressIndicator(color = Color.White)
                Text(if (request.shot?.edit != null) L.t("Reopening your edit…") else L.t("Opening the original…"),
                    color = Color.White.copy(alpha = 0.6f), fontSize = 12.sp, modifier = Modifier.padding(top = 12.dp))
            }
        }
        return
    }
    EditorContent(current, onClose, onPro)
}

@Composable
private fun EditorContent(session: EditorSession, onClose: () -> Unit, onPro: () -> Unit) {
    val pro by Store.isPro.collectAsState()
    var namingPreset by remember { mutableStateOf(false) }
    var presetName by remember { mutableStateOf("") }

    // A save under way finishes before the editor can be left.
    BackHandler(enabled = session.isSaving) {}
    LaunchedEffect(session.message) {
        if (session.message != null) {
            delay(3000)
            session.message = null
        }
    }
    // The editor as the demo's screenshots need it: a look, a tab, the wand.
    LaunchedEffect(session) {
        if (!Demo.isOn || !Demo.opensEditor) return@LaunchedEffect
        // Long enough for the first render to land: the wand reads it.
        delay(1500)
        Demo.editorLook?.let {
            session.chooseLook(it)
            delay(1500)
        }
        when (Demo.scene) {
            "editor-wand" -> if (!session.wandOn) session.toggleWand()
            "editor-curves" -> {
                // The wand's tone curve, so the graph shows a curve rather than the bare diagonal.
                if (!session.wandOn) session.toggleWand()
                delay(800)
                session.selectTab(EditorSession.Tab.CURVES)
            }
            "editor-colour" -> session.selectTab(EditorSession.Tab.COLOUR)
        }
    }

    Column(Modifier.fillMaxSize().background(Color.Black).statusBarsPadding().navigationBarsPadding()) {
        Header(session, pro, onClose, onPro, onSaveAsPreset = {
            presetName = session.suggestedPresetName()
            namingPreset = true
        })
        PhotoArea(session, Modifier.weight(1f).fillMaxWidth())
        AnimatedVisibility(
            visible = session.showsControls,
            enter = slideInVertically { it } + fadeIn(),
            exit = slideOutVertically { it } + fadeOut(),
        ) {
            Controls(session, pro, onPro)
        }
    }

    if (namingPreset) {
        AlertDialog(
            onDismissRequest = { namingPreset = false },
            title = { Text(L.t("Save as preset")) },
            text = {
                Column {
                    Text(if (session.baseCube == null)
                        L.t("Saved as a Lightroom preset (.xmp): your adjustments, curves, colour, grain and vignette.")
                    else L.t("This look is a LUT, so the preset is saved as a LUT with your adjustments baked in."),
                        fontSize = 13.sp, modifier = Modifier.padding(bottom = 10.dp))
                    OutlinedTextField(presetName, { presetName = it }, singleLine = true, label = { Text(L.t("Name")) })
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    namingPreset = false
                    session.savePreset(presetName)
                }) { Text(L.t("Save")) }
            },
            dismissButton = { TextButton(onClick = { namingPreset = false }) { Text(L.t("Cancel")) } },
        )
    }
}

@Composable
private fun Header(session: EditorSession, pro: Boolean, onClose: () -> Unit, onPro: () -> Unit, onSaveAsPreset: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.alpha(if (session.isSaving) 0.4f else 1f)) {
            ToolText(L.t("Cancel")) {
                if (!session.isSaving) {
                    com.lucasmoreau.kaona.app.KaonaSounds.play(com.lucasmoreau.kaona.app.KaonaSounds.Sound.CANCEL)
                    onClose()
                }
            }
        }
        Spacer(Modifier.weight(1f))
        ToolIcon(Icons.AutoMirrored.Filled.Undo, L.t("Undo"), enabled = session.canUndo) { session.undo() }
        ToolIcon(Icons.AutoMirrored.Filled.Redo, L.t("Redo"), enabled = session.canRedo) { session.redo() }
        Box {
            ToolIcon(Icons.Filled.MoreHoriz, L.t("More")) { menu = true }
            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                DropdownMenuItem(
                    text = { Text(L.t("Copy settings")) },
                    leadingIcon = { Icon(Icons.Filled.ContentCopy, null) },
                    onClick = { menu = false; session.copySettings() },
                )
                DropdownMenuItem(
                    text = { Text(L.t("Paste settings")) },
                    leadingIcon = { Icon(Icons.Filled.ContentPaste, null) },
                    enabled = EditorSession.Clipboard.state != null,
                    onClick = { menu = false; session.paste() },
                )
                HorizontalDivider()
                DropdownMenuItem(
                    text = { Text(L.t("Save as preset…")) },
                    leadingIcon = { Icon(Icons.Filled.Filter, null) },
                    onClick = {
                        menu = false
                        if (pro) onSaveAsPreset() else onPro()
                    },
                )
            }
        }
        Spacer(Modifier.weight(1f))
        // The kit's confirm: at work while it saves, then the check, then closed.
        var saved by remember { mutableStateOf(false) }
        val reduced = com.lucasmoreau.kaona.ui.reducedMotion()
        val scope = rememberCoroutineScope()
        val enabled = !session.isSaving && !session.eraseBusy && !saved
        com.lucasmoreau.kaona.ui.KaonaConfirmLabel(
            phase = when {
                saved -> com.lucasmoreau.kaona.ui.ConfirmPhase.Done
                session.isSaving -> com.lucasmoreau.kaona.ui.ConfirmPhase.Working()
                else -> com.lucasmoreau.kaona.ui.ConfirmPhase.Idle
            },
            failures = session.saveFailures,
            modifier = Modifier.clickable(enabled = enabled) {
                session.save {
                    saved = true
                    // The check draws in 320 ms; the editor closes after it.
                    scope.launch {
                        kotlinx.coroutines.delay(if (reduced) 250 else 450)
                        onClose()
                    }
                }
            },
        ) {
            Text(if (session.isSaving) L.t("Saving…") else L.t("Save"), color = Color.White, fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.alpha(if (enabled || saved || session.isSaving) 1f else 0.4f))
        }
    }
}

/** Where a picture of [width] x [height] is drawn, fitted into [box]. */
private fun fitted(width: Int, height: Int, box: IntSize): RectF? {
    if (width <= 0 || height <= 0 || box.width <= 0 || box.height <= 0) return null
    val scale = min(box.width.toFloat() / width, box.height.toFloat() / height)
    val w = width * scale
    val h = height * scale
    val left = (box.width - w) / 2
    val top = (box.height - h) / 2
    return RectF(left, top, left + w, top + h)
}

/**
 * The photograph, as large as the screen allows. A tap hides the controls
 * and gives the picture the whole height; holding shows the original, as
 * Lightroom does; in the Crop tab a drag moves the picture under the frame;
 * with the eraser, a finger paints from the first touch.
 */
@Composable
private fun PhotoArea(session: EditorSession, modifier: Modifier) {
    val density = LocalDensity.current
    var box by remember { mutableStateOf(IntSize.Zero) }
    val shown: ImageBitmap? = if (session.comparing) (session.original ?: session.preview) else session.preview
    val brush = with(density) { session.brushSize.dp.toPx() }
    val step = with(density) { 3.dp.toPx() }
    // The gesture below outlives this composition: it reads the brush as it is
    // when the finger moves, not as it was at the first touch.
    val brushNow by rememberUpdatedState(brush)

    // The demo's stroke: painted, or painted and filled.
    LaunchedEffect(session, session.preview != null, box) {
        if (!Demo.isOn || !Demo.scene.startsWith("editor-eras")) return@LaunchedEffect
        val image = session.preview ?: return@LaunchedEffect
        if (box == IntSize.Zero || session.erasing || session.erase.isNotEmpty()) return@LaunchedEffect
        delay(1500)
        val drawn = fitted(image.width, image.height, box) ?: return@LaunchedEffect
        session.toggleEraser()
        session.demoStroke(Demo.stroke.map { (x, y) -> Offset(drawn.left + x * drawn.width(), drawn.top + y * drawn.height()) })
        if (Demo.scene == "editor-erased") session.finishStroke(drawn, brush)
    }

    // Zoom, for erasing and judging up close: two fingers pinch and move the
    // photograph; the brush keeps its size on the screen, so zoomed in it
    // covers less of the photograph - finer work.
    var zoom by remember { mutableFloatStateOf(1f) }
    var pan by remember { mutableStateOf(Offset.Zero) }

    Box(
        modifier
            .clipToBounds()
            .onSizeChanged { box = it }
            .pointerInput(session) {
                val centre = { Offset(size.width / 2f, size.height / 2f) }
                // The photograph's own coordinates - unzoomed - under a point of the screen.
                fun toContent(point: Offset): Offset = centre() + (point - centre() - pan) / zoom
                fun clampPan(value: Offset, scale: Float): Offset {
                    val maxX = size.width * (scale - 1f) / 2f
                    val maxY = size.height * (scale - 1f) / 2f
                    return Offset(value.x.coerceIn(-maxX, maxX), value.y.coerceIn(-maxY, maxY))
                }
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    val slop = viewConfiguration.touchSlop

                    // Two fingers, whenever the second lands: pinch and move, nothing else.
                    suspend fun AwaitPointerEventScope.pinch(first: PointerEvent) {
                        session.cancelStroke()
                        session.comparing = false
                        var event = first
                        var previous: Pair<Offset, Float>? = null
                        while (true) {
                            val pressed = event.changes.filter { it.pressed }
                            if (pressed.size < 2) {
                                if (pressed.isEmpty()) break
                            } else {
                                val a = pressed[0].position
                                val b = pressed[1].position
                                val middle = (a + b) / 2f
                                val span = (a - b).getDistance().coerceAtLeast(1f)
                                previous?.let { (lastMiddle, lastSpan) ->
                                    val anchor = toContent(lastMiddle)
                                    val scale = (zoom * span / lastSpan).coerceIn(1f, 8f)
                                    zoom = scale
                                    pan = clampPan(middle - centre() - (anchor - centre()) * scale, scale)
                                    if (zoom < 1.02f) {
                                        zoom = 1f
                                        pan = Offset.Zero
                                    }
                                }
                                previous = middle to span
                            }
                            event.changes.forEach { it.consume() }
                            event = awaitPointerEvent()
                        }
                    }

                    if (session.erasing) {
                        session.extendStroke(toContent(down.position), step / zoom)
                        down.consume()
                        while (true) {
                            val event = awaitPointerEvent()
                            if (event.changes.count { it.pressed } >= 2) {
                                pinch(event)
                                return@awaitEachGesture
                            }
                            val change = event.changes.firstOrNull { it.id == down.id } ?: break
                            if (!change.pressed) break
                            session.extendStroke(toContent(change.position), step / zoom)
                            change.consume()
                        }
                        val image = session.preview
                        session.finishStroke(image?.let { fitted(it.width, it.height, box) }, brushNow / zoom)
                        return@awaitEachGesture
                    }
                    var lifted = false
                    var moved = false
                    var second: PointerEvent? = null
                    withTimeoutOrNull(150L) {
                        while (!lifted && !moved && second == null) {
                            val event = awaitPointerEvent()
                            if (event.changes.count { it.pressed } >= 2) {
                                second = event
                                break
                            }
                            val change = event.changes.firstOrNull { it.id == down.id }
                            if (change == null || !change.pressed) lifted = true
                            else if ((change.position - down.position).getDistance() > slop) moved = true
                        }
                    }
                    second?.let {
                        pinch(it)
                        return@awaitEachGesture
                    }
                    // Held without moving: the original, until the finger lifts -
                    // or moves, which ends the comparison and, in Crop, drags the
                    // frame, as the iPhone runs the two gestures together.
                    if (!lifted && !moved) {
                        session.comparing = true
                        while (true) {
                            val event = awaitPointerEvent()
                            if (event.changes.count { it.pressed } >= 2) {
                                pinch(event)
                                return@awaitEachGesture
                            }
                            val change = event.changes.firstOrNull { it.id == down.id }
                            if (change == null || !change.pressed) {
                                lifted = true
                                break
                            }
                            if ((change.position - down.position).getDistance() > slop) {
                                moved = true
                                break
                            }
                        }
                        session.comparing = false
                        if (lifted) return@awaitEachGesture
                    } else if (lifted) {
                        session.showsControls = !session.showsControls
                        return@awaitEachGesture
                    }
                    val image = session.preview
                    val drawn = image?.let { fitted(it.width, it.height, box) }
                    val framing = session.tab == EditorSession.Tab.CROP && drawn != null
                    val startPan = pan
                    while (true) {
                        val event = awaitPointerEvent()
                        if (event.changes.count { it.pressed } >= 2) {
                            session.endDrag()
                            pinch(event)
                            return@awaitEachGesture
                        }
                        val change = event.changes.firstOrNull { it.id == down.id } ?: break
                        if (!change.pressed) break
                        val t = change.position - down.position
                        if (framing) {
                            // In the photograph's units, whatever the zoom.
                            session.dragFrame(t.x / zoom, t.y / zoom, drawn.width())
                            change.consume()
                        } else if (zoom > 1f) {
                            // Zoomed in, one finger moves around the photograph.
                            pan = clampPan(startPan + t, zoom)
                            change.consume()
                        }
                    }
                    session.endDrag()
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier.fillMaxSize().graphicsLayer {
                scaleX = zoom
                scaleY = zoom
                translationX = pan.x
                translationY = pan.y
            },
            contentAlignment = Alignment.Center,
        ) {
            if (shown != null) {
                Image(shown, contentDescription = null, contentScale = ContentScale.Fit, modifier = Modifier.fillMaxSize())
            } else {
                CircularProgressIndicator(color = Color.White)
            }
            // Drawn in the photograph's units, so it scales with it: on the screen,
            // the brush keeps its size.
            if (!session.comparing) StrokeOverlay(session, brush / zoom)
        }
        if (!session.comparing) {
            Notes(session, Modifier.align(Alignment.BottomStart))
        } else {
            MonoText(L.t("ORIGINAL"), size = 10.sp, weight = FontWeight.Bold,
                modifier = Modifier.align(Alignment.TopCenter).padding(top = 8.dp)
                    .background(Color.Black.copy(alpha = 0.6f), RoundedCornerShape(50))
                    .padding(horizontal = 8.dp, vertical = 4.dp))
        }
        // How far in, and a tap back to the whole photograph.
        if (zoom > 1f) {
            MonoText(String.format(java.util.Locale.US, "%.1f×", zoom), size = 11.sp, weight = FontWeight.Bold,
                modifier = Modifier.align(Alignment.TopEnd).padding(8.dp)
                    .clip(RoundedCornerShape(50)).background(Color.Black.copy(alpha = 0.6f))
                    .clickable { zoom = 1f; pan = Offset.Zero }
                    .padding(horizontal = 10.dp, vertical = 5.dp))
        }
    }
}

/** The stroke being drawn, and the last one while it is filled: red, as wide as the brush. */
@Composable
private fun StrokeOverlay(session: EditorSession, brush: Float) {
    Canvas(Modifier.fillMaxSize()) {
        val paint = Color.Red.copy(alpha = 0.45f)
        for (points in listOf(session.pendingStroke.orEmpty(), session.liveStroke)) {
            if (points.isEmpty()) continue
            if (points.size == 1) {
                drawCircle(paint, brush, points[0])
            } else {
                val path = Path()
                path.moveTo(points[0].x, points[0].y)
                for (i in 1 until points.size) path.lineTo(points[i].x, points[i].y)
                drawPath(path, paint, style = Stroke(width = brush * 2, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }
        }
    }
}

/**
 * Notes and messages, laid over the photograph rather than above it: in the
 * header they would push the picture down each time one appeared.
 */
@Composable
private fun Notes(session: EditorSession, modifier: Modifier) {
    Column(modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        if (session.eraseBusy) {
            Row(Modifier.background(Color.Black.copy(alpha = 0.65f), RoundedCornerShape(50))
                .padding(horizontal = 10.dp, vertical = 5.dp), verticalAlignment = Alignment.CenterVertically) {
                CircularProgressIndicator(color = Color.White, strokeWidth = 2.dp, modifier = Modifier.size(12.dp))
                Text(L.t("Erasing…"), color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.padding(start = 6.dp))
            }
        }
        session.message?.let {
            Text(it, color = Kaona.Yellow, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.background(Color.Black.copy(alpha = 0.65f), RoundedCornerShape(50))
                    .padding(horizontal = 10.dp, vertical = 5.dp))
        }
        session.originNote?.let {
            Text(it, color = Color.White.copy(alpha = 0.75f), fontSize = 11.sp,
                modifier = Modifier.background(Color.Black.copy(alpha = 0.55f), RoundedCornerShape(8.dp))
                    .padding(horizontal = 10.dp, vertical = 5.dp))
        }
    }
}

@Composable
private fun Controls(session: EditorSession, pro: Boolean, onPro: () -> Unit) {
    Column(
        Modifier.fillMaxWidth().background(Color.Black.copy(alpha = 0.94f))
            .padding(horizontal = 16.dp).padding(top = 8.dp, bottom = 4.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(vertical = 2.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Chip(L.t("Neutral"), session.lookId == null) { session.chooseLook(null) }
            for (look in session.looks) {
                // One of Pro's looks, without Pro: the chip opens the Pro screen.
                val locked = look.pro && !pro
                Chip(look.name, session.lookId == look.id, locked) {
                    if (locked) onPro() else session.chooseLook(look.id)
                }
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            // The wand, beside the tabs - its strength opens above Exposure,
            // inside the panel, so the photograph never changes size.
            SquareButton(Icons.Filled.AutoFixHigh, L.t("Auto"), on = session.wandOn, enabled = session.preview != null) {
                session.toggleWand()
            }
            // The eraser: painting on the photograph instead of tapping it,
            // until it is switched off or a tab is chosen.
            SquareButton(Icons.Filled.Healing, L.t("Erase"), on = session.erasing, enabled = session.preview != null) {
                if (pro) session.toggleEraser() else onPro()
            }
            Segmented(session.tab, Modifier.weight(1f)) { session.selectTab(it) }
        }
        // A fixed height, scrolled inside, so the photograph keeps its size
        // whichever tab is open.
        Box(Modifier.fillMaxWidth().height(206.dp)) {
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(vertical = 4.dp)) {
                if (session.erasing) {
                    EraseControls(session)
                } else when (session.tab) {
                    EditorSession.Tab.ADJUST -> AdjustControls(session)
                    EditorSession.Tab.CURVES -> if (pro) CurveControls(session) else
                        ProLocked(L.t("Curves"), L.t("Shape the tones point by point, in each colour channel."), onPro)
                    EditorSession.Tab.COLOUR -> if (pro) ColourControls(session) else
                        ProLocked(L.t("Colour"), L.t("The hue, saturation and brightness of each colour, one by one."), onPro)
                    EditorSession.Tab.CROP -> CropControls(session)
                    EditorSession.Tab.FINISH -> FinishControls(session)
                }
            }
        }
    }
}

// MARK: - Tabs

@Composable
private fun AdjustControls(session: EditorSession) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (session.wandOn) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Row(Modifier.width(72.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Filled.AutoFixHigh, null, tint = Kaona.Yellow, modifier = Modifier.size(12.dp))
                    MonoText(" " + L.t("Auto"), size = 11.sp, color = Kaona.Yellow)
                }
                Slider(session.wandStrength.toFloat(), { session.changeWandStrength(it.toDouble()) }, valueRange = 0f..1f,
                    modifier = Modifier.weight(1f).height(32.dp),
                    colors = SliderDefaults.colors(thumbColor = Kaona.Yellow, activeTrackColor = Kaona.Yellow,
                        inactiveTrackColor = Color.White.copy(alpha = 0.2f)))
                MonoText("${(session.wandStrength * 100).toInt()}%", size = 11.sp, weight = FontWeight.Normal,
                    modifier = Modifier.width(44.dp).padding(start = 8.dp))
            }
            session.wandSuggestion?.summary?.let {
                Text(it, color = Color.White.copy(alpha = 0.5f), fontSize = 11.sp, maxLines = 2,
                    modifier = Modifier.padding(start = 76.dp))
            }
            HorizontalDivider(color = Color.White.copy(alpha = 0.15f), modifier = Modifier.padding(vertical = 4.dp))
        }
        for (control in LightroomPreset.EDITABLE) ValueSlider(session, control.key, L.t(control.label), control.range)
        Text(if (session.selectedLook?.isPreset == true) L.t("Back to the preset as imported") else L.t("Reset adjustments"),
            color = Color.White.copy(alpha = 0.6f), fontSize = 12.sp,
            modifier = Modifier.align(Alignment.CenterHorizontally).clip(RoundedCornerShape(50))
                .clickable { session.resetAdjustments() }.padding(horizontal = 10.dp, vertical = 6.dp))
    }
}

@Composable
private fun EraseControls(session: EditorSession) {
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.width(72.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Filled.Healing, null, tint = Kaona.Yellow, modifier = Modifier.size(12.dp))
                MonoText(" " + L.t("Erase"), size = 11.sp, color = Kaona.Yellow)
            }
            Slider(session.brushSize, { session.changeBrush(it) }, valueRange = 8f..60f,
                modifier = Modifier.weight(1f).height(32.dp),
                colors = SliderDefaults.colors(thumbColor = Kaona.Yellow, activeTrackColor = Kaona.Yellow,
                    inactiveTrackColor = Color.White.copy(alpha = 0.2f)))
            Box(Modifier.width(44.dp), contentAlignment = Alignment.Center) {
                Box(Modifier.size((session.brushSize * 0.7f).dp).clip(CircleShape).background(Color.Red.copy(alpha = 0.6f)))
            }
        }
        Text(L.t("Paint over what you want gone, or draw a loop around it. Each stroke is filled from what surrounds it."),
            color = Color.White.copy(alpha = 0.5f), fontSize = 11.sp)
        Row(verticalAlignment = Alignment.CenterVertically) {
            Action(Icons.AutoMirrored.Filled.Undo, L.t("Undo stroke"), enabled = session.erase.isNotEmpty()) { session.undoStroke() }
            Spacer(Modifier.weight(1f))
            Action(null, L.t("Clear all"), enabled = session.erase.isNotEmpty()) { session.clearStrokes() }
            Spacer(Modifier.weight(1f))
            Action(null, L.t("Done"), bold = true) { session.stopErasing() }
        }
    }
}

@Composable
private fun CurveControls(session: EditorSession) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            for (channel in LightroomPreset.CURVE_CHANNELS) {
                Dot(curveColour(channel), 22.dp, session.curveChannel == channel) { session.curveChannel = channel }
            }
            Spacer(Modifier.weight(1f))
            Action(null, L.t("Reset curve"), faint = true) { session.resetCurve() }
        }
        val channel = session.curveChannel
        CurveEditor(session.curves[channel] ?: LightroomPreset.STRAIGHT, curveColour(channel)) {
            session.changeCurve(channel, it)
        }
        Text(L.t("Drag a point. Touch the line to add one; pull a point off the top or bottom to remove it."),
            color = Color.White.copy(alpha = 0.4f), fontSize = 11.sp)
    }
}

@Composable
private fun ColourControls(session: EditorSession) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(bottom = 6.dp)) {
            for (band in LightroomPreset.COLOUR_BANDS) {
                Dot(bandColour(band), 24.dp, session.colourBand == band) { session.colourBand = band }
            }
        }
        val band = session.colourBand
        ValueSlider(session, "HueAdjustment$band", L.t("Hue"), -100.0..100.0)
        ValueSlider(session, "SaturationAdjustment$band", L.t("Saturation"), -100.0..100.0)
        ValueSlider(session, "LuminanceAdjustment$band", L.t("Luminance"), -100.0..100.0)
    }
}

@Composable
private fun CropControls(session: EditorSession) {
    val crop = session.crop
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(vertical = 2.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            for (ratio in CropRatio.entries) Chip(L.t(ratio.label), crop.ratio == ratio) { session.ratioChosen(ratio) }
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            Action(Icons.AutoMirrored.Filled.RotateLeft, L.t("Rotate")) { session.rotate() }
            Action(Icons.Filled.CropRotate, L.t("Flip frame"),
                enabled = crop.ratio != CropRatio.ORIGINAL && crop.ratio != CropRatio.SQUARE) { session.flipFrame() }
            Spacer(Modifier.weight(1f))
            Action(null, L.t("Reset"), faint = true) { session.resetCrop() }
        }
        LabelledSlider(L.t("Straighten"), crop.straighten.toFloat(), -45f..45f,
            if (abs(crop.straighten) < 0.05) "0°" else String.format(Locale.US, "%+.1f°", crop.straighten)) {
            session.changeCrop(session.crop.copy(straighten = it.toDouble()))
        }
        LabelledSlider(L.t("Zoom"), crop.scale.toFloat(), 1f..4f, String.format(Locale.US, "%.1fx", crop.scale)) {
            session.changeCrop(session.crop.copy(scale = it.toDouble()))
        }
        Text(L.t("Drag the photo to move it inside the frame."), color = Color.White.copy(alpha = 0.4f), fontSize = 11.sp)
    }
}

@Composable
private fun FinishControls(session: EditorSession) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        LabelledSlider(L.t("Intensity"), session.intensity, 0f..1f, "${(session.intensity * 100).toInt()}%") { session.changeIntensity(it) }
        LabelledSlider(L.t("Temp"), session.temperature, -1f..1f, signed(session.temperature)) { session.changeTemperature(it) }
        LabelledSlider(L.t("Tint"), session.tint, -1f..1f, signed(session.tint)) { session.changeTint(it) }
        LabelledSlider(L.t("Halation"), session.halation, 0f..1f, percent(session.halation)) { session.changeHalation(it) }
        LabelledSlider(L.t("Grain"), session.grain, 0f..1f, percent(session.grain)) { session.changeGrain(it) }
        LabelledSlider(L.t("Lens"), session.lensCharacter, 0f..1f, percent(session.lensCharacter)) { session.changeLens(it) }
        LabelledSlider(L.t("Vignette"), session.vignette, 0f..1f, percent(session.vignette)) { session.changeVignette(it) }
        LabelledSlider(L.t("Black"), session.blackPoint, -0.4f..0.4f, signed(session.blackPoint)) { session.changeBlackPoint(it) }
    }
}

// MARK: - Pieces

@Composable
private fun ValueSlider(session: EditorSession, key: String, label: String, range: ClosedFloatingPointRange<Double>) {
    val value = session.values[key] ?: 0.0
    val display = if (key == "LumiereExposure") {
        if (abs(value) < 0.05) "0" else String.format(Locale.US, "%+.1f", value)
    } else {
        if (abs(value) < 0.5) "0" else String.format(Locale.US, "%+.0f", value)
    }
    LabelledSlider(label, value.toFloat(), range.start.toFloat()..range.endInclusive.toFloat(), display) {
        session.changeValue(key, it.toDouble())
    }
}

@Composable
private fun Chip(title: String, selected: Boolean, locked: Boolean = false, onClick: () -> Unit) {
    Row(
        Modifier.clip(RoundedCornerShape(50))
            .background(if (selected) Color.White.copy(alpha = 0.92f) else Color.White.copy(alpha = 0.14f))
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        if (locked) Icon(Icons.Filled.Lock, contentDescription = "Kaona Pro", tint = Kaona.Yellow, modifier = Modifier.size(10.dp))
        Text(title, fontSize = 12.sp, fontWeight = FontWeight.Medium, maxLines = 1,
            color = if (selected) Color.Black else Color.White)
    }
}

@Composable
private fun SquareButton(icon: ImageVector, description: String, on: Boolean, enabled: Boolean, onClick: () -> Unit) {
    Box(
        Modifier.size(width = 38.dp, height = 30.dp).alpha(if (enabled) 1f else 0.4f)
            .clip(RoundedCornerShape(8.dp))
            .background(if (on) Kaona.Yellow else Color.White.copy(alpha = 0.14f))
            .clickable(enabled = enabled, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, description, tint = if (on) Color.Black else Color.White, modifier = Modifier.size(17.dp))
    }
}

/** The tabs, as the iPhone's segmented picker. */
@Composable
private fun Segmented(selected: EditorSession.Tab, modifier: Modifier, onSelect: (EditorSession.Tab) -> Unit) {
    Row(modifier.height(30.dp).clip(RoundedCornerShape(8.dp)).background(Color.White.copy(alpha = 0.1f)).padding(2.dp)) {
        for (tab in EditorSession.Tab.entries) {
            val on = tab == selected
            Box(
                Modifier.weight(1f).fillMaxSize().clip(RoundedCornerShape(7.dp))
                    .background(if (on) Color.White.copy(alpha = 0.28f) else Color.Transparent)
                    .clickable { onSelect(tab) },
                contentAlignment = Alignment.Center,
            ) {
                Text(L.t(tab.label), color = Color.White, fontSize = 11.sp, maxLines = 1,
                    fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal)
            }
        }
    }
}

@Composable
private fun Dot(colour: Color, size: Dp, selected: Boolean, onClick: () -> Unit) {
    Box(
        Modifier.size(size + 6.dp).clip(CircleShape)
            .border(if (selected) 2.dp else 0.dp, if (selected) Color.White else Color.Transparent, CircleShape)
            .clickable(onClick = onClick)
            .padding(3.dp)
            .clip(CircleShape)
            .background(colour),
    )
}

@Composable
private fun Action(icon: ImageVector?, label: String, enabled: Boolean = true, bold: Boolean = false, faint: Boolean = false,
                   onClick: () -> Unit) {
    Row(
        Modifier.alpha(if (enabled) 1f else 0.4f).clip(RoundedCornerShape(50)).clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 6.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val colour = if (faint) Color.White.copy(alpha = 0.6f) else Color.White
        if (icon != null) Icon(icon, null, tint = colour, modifier = Modifier.size(15.dp).padding(end = 2.dp))
        Text(label, color = colour, fontSize = 12.sp, fontWeight = if (bold) FontWeight.SemiBold else FontWeight.Normal)
    }
}

private fun curveColour(channel: String): Color = when (channel) {
    "Red" -> Color(0xFFFF453A)
    "Green" -> Color(0xFF32D74B)
    "Blue" -> Color(0xFF0A84FF)
    else -> Color.White
}

private fun bandColour(band: String): Color = when (band) {
    "Red" -> Color.hsv(0f, 0.8f, 0.9f)
    "Orange" -> Color.hsv(30f, 0.8f, 0.95f)
    "Yellow" -> Color.hsv(55f, 0.8f, 0.95f)
    "Green" -> Color.hsv(120f, 0.7f, 0.8f)
    "Aqua" -> Color.hsv(180f, 0.7f, 0.85f)
    "Blue" -> Color.hsv(225f, 0.8f, 0.9f)
    "Purple" -> Color.hsv(270f, 0.7f, 0.85f)
    else -> Color.hsv(310f, 0.7f, 0.9f)
}
