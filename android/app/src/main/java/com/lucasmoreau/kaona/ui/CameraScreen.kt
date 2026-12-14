package com.lucasmoreau.kaona.ui

import androidx.compose.ui.layout.findRootCoordinates
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.material.icons.filled.WbSunny
import androidx.compose.material.icons.filled.FlashOff
import androidx.compose.material.icons.filled.FlashOn
import androidx.compose.material.icons.filled.FlashAuto
import androidx.compose.material.icons.filled.FilterCenterFocus
import androidx.compose.material.icons.filled.CenterFocusStrong
import androidx.compose.material.icons.filled.CenterFocusWeak
import com.lucasmoreau.kaona.app.Haptics
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.layout.displayCutoutPadding
import com.lucasmoreau.kaona.app.Demo
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.QrCode2
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.foundation.layout.widthIn
import androidx.compose.animation.scaleIn
import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.view.PreviewView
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
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Bedtime
import androidx.compose.material.icons.filled.FlipCameraAndroid
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.outlined.Bedtime
import androidx.compose.material.icons.outlined.Camera
import androidx.compose.material.icons.outlined.Timer
import androidx.compose.material.icons.outlined.WbSunny
import androidx.compose.material3.Icon
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.lucasmoreau.kaona.CameraViewModel
import com.lucasmoreau.kaona.ManualDial
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.app.Prefs
import com.lucasmoreau.kaona.camera.CameraStatus
import com.lucasmoreau.kaona.camera.FocusMode
import com.lucasmoreau.kaona.camera.Histogram
import kotlinx.coroutines.delay
import kotlin.math.abs
import kotlin.math.roundToInt

@Composable
fun CameraScreen(
    model: CameraViewModel,
    away: Boolean,
    onGallery: () -> Unit,
    onSettings: () -> Unit,
    onPresets: () -> Unit,
    onPro: () -> Unit,
) {
    val context = LocalContext.current
    val owner = LocalLifecycleOwner.current
    var showsPanel by remember { mutableStateOf(false) }
    var flash by remember { mutableStateOf(false) }
    // A Kaona pairing code read in the viewfinder, waiting to be confirmed.
    var pairingRequest by remember { mutableStateOf<String?>(null) }
    var focusAt by remember { mutableStateOf<Offset?>(null) }
    var focusKey by remember { mutableStateOf(0) }
    // The exposure set by sliding on the viewfinder, shown beside the focus
    // bracket while it moves and for a moment after.
    var exposureNote by remember { mutableStateOf<Float?>(null) }
    var exposureFade by remember { mutableStateOf(0) }
    LaunchedEffect(exposureFade) {
        if (exposureFade > 0) {
            delay(1500)
            exposureNote = null
        }
    }
    val status by model.camera.status.collectAsState()
    val abilities by model.camera.abilities.collectAsState()
    val zoom by model.camera.zoom.collectAsState()
    val recorded by model.camera.recordedSeconds.collectAsState()
    // The screen stays on while a clip is rolling: a long static take is the
    // kind most likely to be left running, and locking would cut it off.
    val window = LocalView.current
    val rolling = recorded != null
    DisposableEffect(rolling) {
        window.keepScreenOn = rolling
        onDispose { window.keepScreenOn = false }
    }
    val roll by model.level.roll.collectAsState()
    // The controls turn in place to read the right way up when the phone is on
    // its side; in video, where the clip keeps its first orientation, they stay.
    val facing by model.level.facing.collectAsState()
    val turn by animateFloatAsState(if (model.videoMode) 0f else -facing.toFloat(),
        animationSpec = spring(dampingRatio = 0.8f, stiffness = 300f), label = "turn")
    val previewView = remember {
        PreviewView(context).apply {
            scaleType = PreviewView.ScaleType.FILL_CENTER
            implementationMode = PreviewView.ImplementationMode.COMPATIBLE
        }
    }
    val audioPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {}
    val locationPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        model.location.start()
    }

    LaunchedEffect(model.bindRequest, model.videoMode, model.front) {
        if (Demo.isOn) {
            model.camera.showDemo()
        } else {
            model.camera.bind(owner, previewView, front = model.front, video = model.videoMode, night = model.night,
                videoQuality = model.videoQuality, videoFps = model.videoFps, stabilisation = model.stabilisation)
        }
        model.afterBind()
    }
    // The look cards follow the scene while the panel is open.
    DisposableEffect(showsPanel, away) {
        model.lookCardsLive(showsPanel && !away)
        onDispose { model.lookCardsLive(false) }
    }
    LaunchedEffect(Unit) {
        if (Demo.isOn && Demo.scene == "looks") {
            delay(1200)
            showsPanel = true
        }
    }
    LaunchedEffect(flash) { if (flash) { delay(160); flash = false } }
    LaunchedEffect(model.videoMode) {
        if (model.videoMode && ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) !=
            PackageManager.PERMISSION_GRANTED) audioPermission.launch(Manifest.permission.RECORD_AUDIO)
    }
    DisposableEffect(away) {
        if (!away) {
            model.level.start()
            if (Prefs.location) {
                if (model.location.isAllowed) model.location.start()
                else locationPermission.launch(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION,
                    Manifest.permission.ACCESS_COARSE_LOCATION))
            }
        }
        onDispose {
            model.level.stop()
            model.location.stop()
        }
    }

    Box(Modifier.fillMaxSize().background(Color.Black)) {
        // Clear of the front camera's hole as well as of the bars: the status
        // bar is hidden here, so its inset no longer keeps the controls away.
        Column(Modifier.fillMaxSize().statusBarsPadding().displayCutoutPadding().navigationBarsPadding()) {
            TopBar(model, onSettings)
            val frameRatio = if (model.videoMode) 9f / 16f else model.aspect.widthOverHeight
            // The viewfinder takes what the controls leave: the full width on a
            // tall enough screen, narrower with bars either side on a shorter
            // one, so the controls below are never squeezed.
            Column(Modifier.weight(1f).fillMaxWidth()) {
            Box(
                Modifier.weight(1f, fill = false).align(Alignment.CenterHorizontally)
                    .aspectRatio(frameRatio).clipToBounds().background(Color.Black),
            ) {
                if (Demo.isOn) {
                    model.demoPreview?.let {
                        Image(it, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                    }
                } else {
                    AndroidView(factory = { previewView }, modifier = Modifier.fillMaxSize())
                }
                when (status) {
                    CameraStatus.UNAVAILABLE -> Text(L.t("The camera could not be opened."), color = Color.White.copy(0.8f),
                        modifier = Modifier.align(Alignment.Center).padding(30.dp))
                    else -> Unit
                }
                if (model.grid) ThirdsGrid()
                LevelIndicator(roll, facing, Modifier.align(Alignment.Center))
                model.histogram?.let { HistogramView(it, Modifier.align(Alignment.TopEnd).padding(10.dp)) }
                if (model.countdown > 0) {
                    Text("${model.countdown}", fontSize = 96.sp, fontWeight = FontWeight.Thin,
                        color = Color.White.copy(alpha = 0.9f), modifier = Modifier.align(Alignment.Center))
                }
                if (model.night && abilities.nightAvailable && !model.videoMode && !model.camera.lookLive) {
                    MonoText(L.t("NIGHT · look applied to the photograph"), size = 10.sp, color = Kaona.Yellow,
                        modifier = Modifier.align(Alignment.BottomCenter).padding(8.dp)
                            .background(Color.Black.copy(alpha = 0.5f), RoundedCornerShape(6.dp)).padding(6.dp, 3.dp))
                }
                if (recorded != null) {
                    RecordingTimer(recorded!!, Modifier.align(Alignment.TopCenter).padding(10.dp))
                }
                focusAt?.let { FocusBracket(it, focusKey, model.focusMode == FocusMode.LOCK, exposureNote) }
                // The kit's HUD, at the top of the viewfinder: the thumb on a dial
                // is at the bottom, and so are the panel and the shutter.
                if (!model.videoMode) KaonaHudView(Modifier.align(Alignment.TopCenter).padding(top = 14.dp))
                // Gestures: a tap focuses and meters there; touching and sliding
                // up or down - after a tap, or straight away - brightens or
                // darkens, as in the iPhone's camera; two fingers zoom.
                Box(
                    Modifier.fillMaxSize()
                        .pointerInput(Unit) {
                            fun focusOn(offset: Offset) {
                                val point = previewView.meteringPointFactory.createPoint(offset.x, offset.y)
                                val meters = model.camera.focus(point, lock = model.focusMode == FocusMode.LOCK)
                                // Where the camera cannot meter, the picture is metered at the tap.
                                model.meterAt(offset.x / size.width, offset.y / size.height, meters)
                                focusAt = offset
                                focusKey++
                            }
                            awaitEachGesture {
                                val down = awaitFirstDown(requireUnconsumed = false)
                                val slop = viewConfiguration.touchSlop
                                // A full stop for every sixty dp of travel: the whole
                                // range within one sweep of the thumb.
                                val perStop = 60.dp.toPx()
                                var mode = 0 // 0 undecided, 1 exposure, 2 zoom
                                var startBias = model.exposureBias
                                var startZoom = 1f
                                var startSpan = 1f
                                while (true) {
                                    val event = awaitPointerEvent()
                                    val pressed = event.changes.filter { it.pressed }
                                    if (pressed.isEmpty()) {
                                        if (mode == 0) focusOn(down.position)
                                        break
                                    }
                                    if (pressed.size >= 2) {
                                        val span = (pressed[0].position - pressed[1].position).getDistance()
                                        if (mode != 2) {
                                            mode = 2
                                            startZoom = model.camera.zoom.value
                                            startSpan = span.coerceAtLeast(1f)
                                        } else {
                                            model.camera.setZoom(startZoom * span / startSpan)
                                        }
                                        event.changes.forEach { it.consume() }
                                        continue
                                    }
                                    if (mode == 2) continue
                                    val change = pressed.first()
                                    val travel = change.position - down.position
                                    if (mode == 0 && abs(travel.y) > slop && abs(travel.y) > abs(travel.x) && !model.manualExposure) {
                                        mode = 1
                                        startBias = model.exposureBias
                                        // Focus goes where the slide began, unless a tap put it somewhere already.
                                        if (focusAt == null) focusOn(down.position) else focusKey++
                                    }
                                    if (mode == 1) {
                                        val range = model.camera.abilities.value.exposureRange
                                        val raw = startBias - travel.y / perStop
                                        val third = (raw * 3f).roundToInt() / 3f
                                        val next = (if (abs(third) < 0.17f) 0f else third)
                                            .coerceIn(range.start.coerceAtMost(0f), range.endInclusive.coerceAtLeast(0f))
                                        if (abs(next - model.exposureBias) > 0.001f) {
                                            if (abs(next) < 0.001f) Haptics.homeDetent() else Haptics.detent()
                                            model.changeExposureBias(next)
                                        }
                                        exposureNote = next
                                        change.consume()
                                    }
                                }
                                if (mode == 1) exposureFade++
                            }
                        },
                )
            }

            if (model.videoMode) {
                VideoControls(model)
            } else {
                InfoRow(model) { showsPanel = true }
                ExposureRow(model)
                LensRow(model, zoom, abilities.zooms, abilities.focal35, abilities.hasFlash, turn)
            }
            }
            BottomBar(
                model = model,
                recording = recorded != null,
                turn = turn,
                onGallery = onGallery,
                onShutter = {
                    if (model.videoMode) model.toggleRecording()
                    else {
                        flash = model.timer == 0
                        model.shutter()
                    }
                },
                onPanel = { showsPanel = !showsPanel },
            )
        }

        // A touch anywhere above the panel closes it, as on the iPhone.
        if (showsPanel) {
            Box(Modifier.fillMaxSize().clickableNoRipple { showsPanel = false })
        }
        AnimatedVisibility(
            visible = showsPanel,
            modifier = Modifier.align(Alignment.BottomCenter),
            enter = slideInVertically { it } + fadeIn(),
            exit = slideOutVertically { it } + fadeOut(),
        ) {
            LookPanel(model, onClose = { showsPanel = false }, onPresets = onPresets, onPro = onPro)
        }

        // The QR code in view, as a button: where it leads, and a tap to go there.
        val code = model.detectedCode
        AnimatedVisibility(
            visible = code != null && !model.videoMode,
            modifier = Modifier.align(Alignment.TopCenter).statusBarsPadding().padding(top = 70.dp),
            enter = fadeIn() + scaleIn(initialScale = 0.9f),
            exit = fadeOut(),
        ) {
            code?.let {
                // Another Kaona app asking to be signed in: a confirmation that
                // names the device - never a browser, and never without a tap.
                val pairing = com.lucasmoreau.kaona.account.KaonaAccount.pairingCode(it)
                QrButton(it, pairing != null) { if (pairing != null) pairingRequest = pairing else model.openCode(context, it) }
            }
        }
        pairingRequest?.let { PairingDialog(it) { pairingRequest = null } }

        if (flash) Box(Modifier.fillMaxSize().background(Color.White.copy(alpha = 0.85f)))
    }
}

@Composable
private fun QrButton(code: String, pairing: Boolean, onClick: () -> Unit) {
    val link = if (pairing) null else CameraViewModel.link(code)
    Row(
        Modifier.widthIn(max = 320.dp).clip(RoundedCornerShape(50)).background(Kaona.Yellow)
            .clickable(onClick = onClick).padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(if (link == null) Icons.Filled.ContentCopy else Icons.Filled.QrCode2, null, tint = Color.Black,
            modifier = Modifier.size(18.dp))
        Text(if (pairing) L.t("Sign in with Kaona ID") else link?.host ?: code, color = Color.Black, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1,
            overflow = androidx.compose.ui.text.style.TextOverflow.MiddleEllipsis,
            modifier = Modifier.padding(horizontal = 8.dp).weight(1f, fill = false))
        if (link != null) Icon(Icons.AutoMirrored.Filled.OpenInNew, null, tint = Color.Black, modifier = Modifier.size(16.dp))
    }
}

@Composable
private fun TopBar(model: CameraViewModel, onSettings: () -> Unit) {
    Box(Modifier.fillMaxWidth().height(48.dp).padding(horizontal = 18.dp)) {
        // The lit side slides across (the kit's pill); the screen changes at once.
        KaonaPillRow(listOf(L.t("PHOTO"), L.t("VIDEO")), if (model.videoMode) 1 else 0,
            onSelect = { model.setVideo(it == 1) }, modifier = Modifier.align(Alignment.Center))
        Box(
            Modifier.align(Alignment.CenterEnd).size(32.dp).clip(CircleShape).background(Kaona.ChipOff)
                .clickable(onClick = onSettings),
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.Filled.Settings, contentDescription = L.t("Settings"), tint = Color.White.copy(alpha = 0.85f),
                modifier = Modifier.size(17.dp))
        }
    }
}

@Composable
private fun InfoRow(model: CameraViewModel, onLook: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 18.dp).padding(top = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        val manual = model.manualExposure
        MonoText(if (manual) "M" else "A", size = 11.sp, color = if (manual) Color.Black else Color.White,
            weight = FontWeight.Bold,
            modifier = Modifier.clip(RoundedCornerShape(7.dp))
                .background(if (manual) Kaona.ChipOn else Kaona.ChipOff)
                .clickable {
                    if (model.camera.abilities.value.manualSensor) model.toggleManualExposure()
                    else model.show(L.t("This camera has no manual exposure."))
                }
                .padding(horizontal = 10.dp, vertical = 5.dp))
        MonoText(model.aspect.label, size = 11.sp,
            modifier = Modifier.clip(RoundedCornerShape(7.dp))
                .border(1.dp, Color.White.copy(alpha = 0.7f), RoundedCornerShape(7.dp))
                .clickable { model.cycleAspect() }
                .padding(horizontal = 9.dp, vertical = 5.dp))
        Spacer(Modifier.weight(1f))
        Row(
            Modifier.clip(RoundedCornerShape(50)).background(Color.White.copy(alpha = 0.10f))
                .clickable(onClick = onLook).padding(horizontal = 12.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            val name = model.activeRecipe ?: model.selectedLook?.name ?: L.t("Neutral")
            // The look's name changes through a blur (the kit's swap): the eye
            // catches that it changed without having to read it.
            val nameColor = if (model.activeRecipe != null) Kaona.Yellow else Color.White
            SwapText(name.uppercase(), 11.dp) { shown -> MonoText(shown, size = 11.sp, color = nameColor) }
            if (model.selectedLook != null) {
                MonoText("  ${(model.intensity * 100).roundToInt()}%", size = 11.sp,
                    color = Color.White.copy(alpha = 0.6f), weight = FontWeight.Normal)
            }
        }
    }
}

@Composable
private fun ExposureRow(model: CameraViewModel) {
    Box(Modifier.fillMaxWidth().padding(horizontal = 18.dp).padding(top = 6.dp).height(44.dp)) {
        if (model.manualExposure || model.focusMode == FocusMode.MANUAL && model.manualDial == ManualDial.FOCUS) {
            ManualRow(model)
        } else {
            Row(verticalAlignment = Alignment.CenterVertically) {
                val range = model.camera.abilities.value.exposureRange
                ExposureScale(
                    value = model.exposureBias,
                    range = range,
                    onChange = { bias ->
                        model.changeExposureBias(bias)
                        KaonaHud.show(Icons.Outlined.WbSunny, hudFraction(bias, range),
                            if (abs(bias) < 0.05f) "0 EV" else String.format(java.util.Locale.US, "%+.1f EV", bias))
                    },
                    modifier = Modifier.weight(1f).height(36.dp),
                )
                val neutral = abs(model.exposureBias) < 0.05f
                MonoText(if (neutral) "0" else String.format(java.util.Locale.US, "%+.1f", model.exposureBias),
                    size = 10.sp, color = if (neutral) Kaona.Faint else Kaona.Yellow,
                    modifier = Modifier.width(40.dp).padding(start = 6.dp).clickable { model.changeExposureBias(0f) })
            }
        }
    }
}

@Composable
private fun ManualRow(model: CameraViewModel) {
    val abilities by model.camera.abilities.collectAsState()
    Column {
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
            DialChip(model.shutterLabel(), model.manualDial == ManualDial.SHUTTER) { model.manualDial = ManualDial.SHUTTER }
            DialChip("ISO ${model.iso}", model.manualDial == ManualDial.ISO) { model.manualDial = ManualDial.ISO }
            DialChip(if (model.focusMode == FocusMode.MANUAL) String.format(java.util.Locale.US, "F%.2f", model.focusPosition) else "AF",
                model.manualDial == ManualDial.FOCUS) {
                if (model.manualDial == ManualDial.FOCUS && model.focusMode == FocusMode.MANUAL) model.cycleFocusMode()
                model.manualDial = ManualDial.FOCUS
            }
        }
        val colors = SliderDefaults.colors(thumbColor = Kaona.Yellow, activeTrackColor = Kaona.Yellow,
            inactiveTrackColor = Color.White.copy(alpha = 0.2f))
        when (model.manualDial) {
            ManualDial.SHUTTER -> Slider(model.shutterPosition, {
                    model.changeShutter(it)
                    KaonaHud.show(Icons.Outlined.Timer, it, model.shutterLabel())
                }, Modifier.height(24.dp),
                enabled = model.manualExposure, colors = colors)
            ManualDial.ISO -> Slider(model.iso.toFloat(), {
                    model.changeIso(it.roundToInt())
                    // ISO on its own scale: each doubling one step.
                    val low = abilities.isoRange.first.coerceAtLeast(1).toFloat()
                    val high = abilities.isoRange.last.toFloat()
                    KaonaHud.show(Icons.Outlined.Camera, (kotlin.math.ln(it / low) / kotlin.math.ln(high / low)),
                        "ISO ${it.roundToInt()}")
                }, Modifier.height(24.dp),
                valueRange = abilities.isoRange.first.toFloat()..abilities.isoRange.last.toFloat(),
                enabled = model.manualExposure, colors = colors)
            ManualDial.FOCUS -> Slider(model.focusPosition, model::changeFocusPosition, Modifier.height(24.dp),
                enabled = abilities.minFocusDistance > 0f, colors = colors)
        }
    }
}

@Composable
private fun DialChip(text: String, selected: Boolean, onClick: () -> Unit) {
    MonoText(text, size = 11.sp, color = if (selected) Color.Black else Color.White,
        modifier = Modifier.clip(RoundedCornerShape(50))
            .background(if (selected) Kaona.ChipOn else Kaona.ChipOff)
            .clickable(onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 4.dp))
}

@Composable
private fun LensRow(model: CameraViewModel, zoom: Float, zooms: List<Float>, focal35: Float, hasFlash: Boolean, turn: Float) {
    Column(Modifier.fillMaxWidth().padding(top = 6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        MonoText("${zoomLabel(zoom)}  ·  ${(focal35 * zoom).roundToInt()}mm", size = 11.sp,
            color = Color.White.copy(alpha = 0.6f), weight = FontWeight.Normal)
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            val (focusIcon, focusLabel) = when (model.focusMode) {
                FocusMode.AUTO -> Icons.Filled.CenterFocusWeak to L.t("AUTO")
                FocusMode.LOCK -> Icons.Filled.CenterFocusStrong to L.t("LOCK")
                FocusMode.MANUAL -> Icons.Filled.FilterCenterFocus to L.t("MANUAL")
            }
            Box(Modifier.graphicsLayer { rotationZ = turn }) {
                IconChip(focusIcon, focusLabel, on = model.focusMode != FocusMode.AUTO) { model.cycleFocusMode() }
            }
            Spacer(Modifier.weight(1f))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                for (option in zooms) {
                    val current = abs(zoom - option) < 0.05f || (option == zooms.last() && zoom > option) ||
                        (option == zooms.first() && zoom < option)
                    Box(Modifier.graphicsLayer { rotationZ = turn }) {
                        RoundButton(zoomLabel(option), on = current) {
                            Haptics.selection()
                            model.camera.setZoom(option)
                        }
                    }
                }
            }
            Spacer(Modifier.weight(1f))
            if (hasFlash) {
                val (flashIcon, flashLabel) = when (model.flash) {
                    1 -> Icons.Filled.FlashAuto to L.t("AUTO")
                    2 -> Icons.Filled.FlashOn to L.t("ON")
                    else -> Icons.Filled.FlashOff to L.t("OFF")
                }
                Box(Modifier.graphicsLayer { rotationZ = turn }) {
                    IconChip(flashIcon, flashLabel, on = model.flash != 0) { model.cycleFlash() }
                }
            } else {
                Spacer(Modifier.width(52.dp))
            }
        }
    }
}

fun zoomLabel(zoom: Float): String = if (zoom < 0.95f) String.format(java.util.Locale.US, "%.1fx", zoom)
else if (abs(zoom - zoom.roundToInt()) < 0.05f) "${zoom.roundToInt()}x" else String.format(java.util.Locale.US, "%.1fx", zoom)

@Composable
private fun BottomBar(
    model: CameraViewModel,
    recording: Boolean,
    turn: Float,
    onGallery: () -> Unit,
    onShutter: () -> Unit,
    onPanel: () -> Unit,
) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(Modifier.width(116.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            // The photograph that leaves the viewfinder, makes an arc and lands
            // here (the kit's flyTo, after Uppwind s2·m1, s11·b7): 600 ms, then
            // the button jumps (bump, 420 ms). You see where it went.
            val reduced = reducedMotion()
            val flight = remember { Animatable(1f) }
            val bump = remember { Animatable(1f) }
            var fromCentre by remember { mutableStateOf(Offset.Zero) }
            LaunchedEffect(model.landings) {
                if (model.landings > model.flown) {
                    model.flown = model.landings
                    // A landing during the last one's bump starts from rest.
                    bump.snapTo(1f)
                    if (reduced) return@LaunchedEffect
                    flight.snapTo(0f)
                    flight.animateTo(1f, tween(600, easing = LinearEasing))
                    bump.snapTo(0f)
                    bump.animateTo(1f, tween(420, easing = LinearEasing))
                }
            }
            Box(
                Modifier
                    .onGloballyPositioned { box ->
                        val root = box.findRootCoordinates().size
                        val here = box.boundsInRoot().center
                        fromCentre = Offset(root.width / 2f - here.x, root.height * 0.42f - here.y)
                    }
                    .graphicsLayer {
                        val t = flight.value
                        var s = 1f
                        if (t < 1f) {
                            // A parabola, 30 dp plus a quarter of the distance
                            // high (120 dp at most), shrinking to the button.
                            val u = flyProgress(t)
                            val lift = flightLift(fromCentre.getDistance(), density)
                            translationX = fromCentre.x * (1 - u)
                            translationY = fromCentre.y * (1 - u) - lift * 4 * u * (1 - u)
                            s = 3f - 2f * u
                            alpha = (t / 0.23f).coerceAtMost(1f)
                        } else {
                            translationX = 0f; translationY = 0f; alpha = 1f
                        }
                        val b = bumpScale(bump.value)
                        scaleX = s * b; scaleY = s * b
                    }
                    .size(52.dp).clip(RoundedCornerShape(8.dp)).background(Color.White.copy(alpha = 0.08f))
                    .clickable(onClick = onGallery),
            ) {
                model.lastShot?.let {
                    Image(it, contentDescription = L.t("Gallery"), contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize().graphicsLayer { rotationZ = turn })
                }
            }
            if (!model.videoMode) {
                Box(
                    Modifier.size(width = 52.dp, height = 40.dp).clip(RoundedCornerShape(10.dp))
                        .background(if (model.night) Kaona.ChipOn else Kaona.ChipOff)
                        .clickable { model.toggleNight() },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(if (model.night) Icons.Filled.Bedtime else Icons.Outlined.Bedtime, contentDescription = L.t("Night"),
                        tint = if (model.night) Color.Black else Color.White,
                        modifier = Modifier.size(18.dp).graphicsLayer { rotationZ = turn })
                }
            }
        }
        Spacer(Modifier.weight(1f))
        if (model.videoMode) RecordButton(recording, onShutter)
        else ShutterButton(!model.capturing, model.longExposure.takeIf { it > 0 }, model.stackProgress, onShutter)
        Spacer(Modifier.weight(1f))
        Row(Modifier.width(116.dp), horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.End),
            verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier.size(width = 52.dp, height = 40.dp).clip(RoundedCornerShape(10.dp)).background(Kaona.ChipOff)
                    .clickable(enabled = !recording) { model.flip() },
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.Filled.FlipCameraAndroid, contentDescription = L.t("Flip"), tint = Color.White,
                    modifier = Modifier.size(20.dp).graphicsLayer { rotationZ = turn })
            }
            MonoText(if (model.videoMode) L.t("LOOK") else L.t("MODE"), size = 11.sp, color = Color.White, weight = FontWeight.Bold,
                modifier = Modifier.clip(RoundedCornerShape(10.dp)).background(Kaona.ChipOff)
                    .clickable(onClick = onPanel).padding(horizontal = 9.dp, vertical = 12.dp))
        }
    }
}

@Composable
private fun ShutterButton(enabled: Boolean, longSeconds: Int?, progress: Float, onClick: () -> Unit) {
    Box(Modifier.size(80.dp), contentAlignment = Alignment.Center) {
        Box(
            Modifier.size(80.dp).border(3.dp, Color.White.copy(alpha = 0.5f), CircleShape).padding(6.dp)
                .clip(CircleShape).background(if (enabled) Color.White else Color.White.copy(alpha = 0.4f))
                .clickable(enabled = enabled, onClick = onClick),
        )
        // What this press is about to do, written on the thing being pressed:
        // a long exposure armed a minute ago is otherwise invisible.
        if (longSeconds != null && progress == 0f) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                MonoText(L.t("REST"), size = 8.sp, color = Color.Black, weight = FontWeight.Bold)
                MonoText("${longSeconds}s", size = 13.sp, color = Color.Black, weight = FontWeight.Black)
            }
        }
        // The ring - the only feedback during an exposure that can run half a minute.
        if (progress > 0f) {
            androidx.compose.foundation.Canvas(Modifier.size(80.dp)) {
                drawArc(Color.White, startAngle = -90f, sweepAngle = 360f * progress, useCenter = false,
                    style = androidx.compose.ui.graphics.drawscope.Stroke(width = 4.dp.toPx(),
                        cap = androidx.compose.ui.graphics.StrokeCap.Round))
            }
        }
    }
}

@Composable
private fun RecordButton(recording: Boolean, onClick: () -> Unit) {
    Box(
        Modifier.size(80.dp).border(3.dp, Color.White, CircleShape).clickable(onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier.size(if (recording) 30.dp else 62.dp)
                .clip(if (recording) RoundedCornerShape(6.dp) else CircleShape)
                .background(Kaona.Red),
        )
    }
}

@Composable
private fun RecordingTimer(seconds: Double, modifier: Modifier) {
    val total = seconds.toInt()
    Row(modifier.background(Color.Black.copy(alpha = 0.5f), RoundedCornerShape(6.dp)).padding(8.dp, 3.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(8.dp).clip(CircleShape).background(Kaona.Red))
        MonoText(String.format(java.util.Locale.US, "  %02d:%02d", total / 60, total % 60), size = 13.sp)
    }
}

@Composable
private fun ThirdsGrid() {
    Canvas(Modifier.fillMaxSize()) {
        val color = Color.White.copy(alpha = 0.22f)
        for (i in 1..2) {
            drawLine(color, Offset(size.width * i / 3, 0f), Offset(size.width * i / 3, size.height), 1f)
            drawLine(color, Offset(0f, size.height * i / 3), Offset(size.width, size.height * i / 3), 1f)
        }
    }
}

/** Two arms that turn with the horizon, yellow when level - the iPhone's level. */
@Composable
private fun LevelIndicator(roll: Float?, facing: Int, modifier: Modifier) {
    roll ?: return
    // Level against whichever edge is down, so the line goes yellow in
    // landscape too rather than reading ninety degrees off.
    val level = abs(roll - facing) < 1f
    Box(modifier.size(170.dp, 20.dp), contentAlignment = Alignment.Center) {
        Canvas(Modifier.fillMaxSize().rotate(-facing.toFloat())) {
            val y = size.height / 2
            drawLine(Color.White.copy(alpha = 0.28f), Offset(0f, y), Offset(58.dp.toPx(), y), 1.dp.toPx())
            drawLine(Color.White.copy(alpha = 0.28f), Offset(size.width - 58.dp.toPx(), y), Offset(size.width, y), 1.dp.toPx())
        }
        Canvas(Modifier.fillMaxSize().rotate(-roll)) {
            val y = size.height / 2
            val color = if (level) Kaona.Yellow else Color.White.copy(alpha = 0.85f)
            val stroke = if (level) 2.dp.toPx() else 1.dp.toPx()
            drawLine(color, Offset(23.dp.toPx(), y), Offset(size.width / 2 - 23.dp.toPx(), y), stroke)
            drawLine(color, Offset(size.width / 2 + 23.dp.toPx(), y), Offset(size.width - 23.dp.toPx(), y), stroke)
        }
    }
}

@Composable
private fun HistogramView(histogram: Histogram, modifier: Modifier) {
    Canvas(
        modifier.size(96.dp, 40.dp).clip(RoundedCornerShape(6.dp)).background(Color.Black.copy(alpha = 0.45f))
            .border(1.dp, Color.White.copy(alpha = 0.15f), RoundedCornerShape(6.dp)),
    ) {
        fun channel(bins: FloatArray, color: Color) {
            val path = Path().apply {
                moveTo(0f, size.height)
                bins.forEachIndexed { i, v -> lineTo(size.width * i / (bins.size - 1), size.height * (1f - v)) }
                lineTo(size.width, size.height)
                close()
            }
            drawPath(path, color.copy(alpha = 0.55f))
        }
        channel(histogram.red, Color.Red)
        channel(histogram.green, Color.Green)
        channel(histogram.blue, Color.Blue)
    }
}

/** Four corner arms that snap in where the frame was touched, then fade. */
@Composable
private fun FocusBracket(at: Offset, key: Int, locked: Boolean, exposure: Float?) {
    var visible by remember(key) { mutableStateOf(true) }
    LaunchedEffect(key, exposure) {
        delay(1500)
        if (!locked && exposure == null) visible = false
    }
    if (exposure != null) visible = true
    if (!visible) return
    if (exposure != null) {
        val half = with(LocalDensity.current) { 39.dp.toPx() }
        Row(
            Modifier.offset { IntOffset((at.x + half + 6.dp.toPx()).roundToInt(), (at.y - 11.dp.toPx()).roundToInt()) },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(Icons.Filled.WbSunny, contentDescription = null, tint = Kaona.Yellow, modifier = Modifier.size(16.dp))
            MonoText(if (abs(exposure) < 0.05f) "0" else String.format(java.util.Locale.US, "%+.1f", exposure),
                size = 11.sp, color = Kaona.Yellow, modifier = Modifier.padding(start = 3.dp))
        }
    }
    val density = LocalDensity.current
    val half = with(density) { 39.dp.toPx() }
    Canvas(
        Modifier.offset { IntOffset((at.x - half).roundToInt(), (at.y - half).roundToInt()) }.size(78.dp),
    ) {
        val arm = 15.dp.toPx()
        val color = if (locked) Kaona.Yellow else Kaona.Green
        val stroke = Stroke(2.dp.toPx())
        val w = size.width
        val h = size.height
        for ((corner, dx, dy) in listOf(Triple(Offset(0f, 0f), 1f, 1f), Triple(Offset(w, 0f), -1f, 1f),
            Triple(Offset(0f, h), 1f, -1f), Triple(Offset(w, h), -1f, -1f))) {
            val path = Path().apply {
                moveTo(corner.x + dx * arm, corner.y)
                lineTo(corner.x, corner.y)
                lineTo(corner.x, corner.y + dy * arm)
            }
            drawPath(path, color, style = stroke)
        }
    }
}

