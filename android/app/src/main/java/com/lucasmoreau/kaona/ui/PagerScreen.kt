package com.lucasmoreau.kaona.ui

import androidx.compose.ui.text.font.FontWeight
import androidx.compose.material3.Icon
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Slider
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.runtime.rememberUpdatedState
import android.app.Activity
import android.content.Intent
import android.provider.MediaStore
import android.widget.Toast
import android.widget.VideoView
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.outlined.BookmarkBorder
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.tween
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import com.lucasmoreau.kaona.BuildConfig
import com.lucasmoreau.kaona.CameraViewModel
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.app.Haptics
import com.lucasmoreau.kaona.app.KaonaSounds
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.photos.Favorites
import com.lucasmoreau.kaona.photos.Starred
import com.lucasmoreau.kaona.photos.Originals
import com.lucasmoreau.kaona.photos.Shot
import com.lucasmoreau.kaona.photos.ShotRecipe
import com.lucasmoreau.kaona.photos.ShotStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * One photograph at a time, swiped between: hold to compare with the neutral,
 * pinch to look closer, its information, sharing, editing and deleting.
 */
@Composable
fun PagerScreen(
    model: CameraViewModel,
    startId: String,
    onClose: () -> Unit,
    onEdit: (Shot) -> Unit,
    onMap: (Shot) -> Unit,
) {
    val shots = model.shots
    val start = shots.indexOfFirst { it.id == startId }.coerceAtLeast(0)
    val pager = rememberPagerState(initialPage = start) { shots.size }
    val current = shots.getOrNull(pager.currentPage)
    var showsInfo by remember { mutableStateOf(false) }
    var sharing by remember { mutableStateOf<Shot?>(null) }
    var naming by remember { mutableStateOf<Shot?>(null) }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var pendingDelete by remember { mutableStateOf<Shot?>(null) }
    val deleteRequest = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
        val shot = pendingDelete
        pendingDelete = null
        if (result.resultCode == Activity.RESULT_OK && shot != null) {
            model.forget(shot)
            if (model.shots.isEmpty()) onClose()
        }
    }

    // The current photograph's favourite, from the library (the kit's like):
    // set at once, given back if the library - or the person - refuses.
    var favorite by remember { mutableStateOf<Boolean?>(null) }
    var pendingFavorite by remember { mutableStateOf<Boolean?>(null) }
    val favoriteRequest = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
        val wanted = pendingFavorite
        pendingFavorite = null
        if (result.resultCode != Activity.RESULT_OK && wanted != null) favorite = !wanted
    }
    LaunchedEffect(current?.uri) {
        val uri = current?.uri
        favorite = if (uri == null) null else withContext(Dispatchers.IO) { Favorites.isFavorite(context, uri) }
    }
    // Whether the heart may write to the library: asked on its first tap.
    var heartConsent by remember { mutableStateOf(Starred.heartConsent(context)) }
    var askingHeart by remember { mutableStateOf(false) }
    fun setHeart(shot: Shot, wanted: Boolean) {
        favorite = wanted
        scope.launch {
            val set = withContext(Dispatchers.IO) { Favorites.set(context, shot.uri, wanted) }
            if (set) return@launch
            val ask = Favorites.request(context, shot.uri, wanted)
            if (ask == null) {
                favorite = !wanted
            } else {
                pendingFavorite = wanted
                favoriteRequest.launch(IntentSenderRequest.Builder(ask.intentSender).build())
            }
        }
    }
    // Lens's own favourite, kept in the app (Starred): no library, no permission.
    var starred by remember { mutableStateOf(false) }
    LaunchedEffect(current?.id) { starred = current?.let { Starred.contains(context, it.id) } ?: false }
    var starCheck by remember { mutableStateOf(Starred.checkGesture(context)) }
    var debugMenu by remember { mutableStateOf(false) }
    var zoomed by remember { mutableStateOf(false) }
    LaunchedEffect(pager.currentPage) { zoomed = false }

    if (shots.isEmpty()) {
        LaunchedEffect(Unit) { onClose() }
        return
    }

    Column(Modifier.fillMaxSize().background(Color.Black).statusBarsPadding().navigationBarsPadding()) {
        // With the star and the heart, the row no longer fits a 384 dp phone
        // (S24+): there, Edit becomes an icon and the gaps close.
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            val compact = maxWidth < 440.dp
            Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(if (compact) 0.dp else 4.dp)) {
                ToolText(L.t("Done"), onClose)
                Spacer(Modifier.weight(1f))
                if (current != null) {
                    val toggleStar = {
                        starred = !starred
                        Starred.set(context, current.id, starred)
                    }
                    // Debug builds: a long press opens a menu to switch the star's
                    // gesture, to choose it on the phone, and to ask the heart's question again.
                    val openMenu: (() -> Unit)? = if (!BuildConfig.DEBUG) null else ({ debugMenu = true })
                    Box {
                        if (starCheck) KaonaStarCheckButton(starred, L.t("Favorite"), openMenu, toggleStar)
                        else KaonaLikeButton(starred, L.t("Favorite"), star = true, sound = false, onLongClick = openMenu,
                            onToggle = toggleStar)
                        DropdownMenu(expanded = debugMenu, onDismissRequest = { debugMenu = false }) {
                            for ((name, check) in listOf("like" to false, "check" to true)) {
                                DropdownMenuItem(text = { Text(name) }, onClick = {
                                    debugMenu = false
                                    starCheck = check
                                    Starred.setCheckGesture(context, check)
                                })
                            }
                            DropdownMenuItem(text = { Text("reset heart") }, onClick = {
                                debugMenu = false
                                heartConsent = Starred.Consent.UNASKED
                                Starred.setHeartConsent(context, Starred.Consent.UNASKED)
                                Toast.makeText(context, "reset heart", Toast.LENGTH_SHORT).show()
                            })
                        }
                    }
                }
                // The library's own favourite (the kit's like, with `drop`), which the
                // phone's gallery shows too: asked once in a sentence, gone if refused.
                val liked = favorite
                if (current != null && liked != null && heartConsent != Starred.Consent.REFUSED) {
                    KaonaLikeButton(liked, L.t("Photo library favorite"), plays = heartConsent == Starred.Consent.ALLOWED) {
                        if (heartConsent == Starred.Consent.ALLOWED) setHeart(current, !liked) else askingHeart = true
                    }
                }
                ToolIcon(Icons.Outlined.Info, L.t("Information")) { showsInfo = true }
                if (current?.recipe != null) ToolIcon(Icons.Outlined.BookmarkBorder, L.t("Save as recipe")) { naming = current }
                if (current != null && !current.isVideo) {
                    if (compact) ToolIcon(Icons.Outlined.Tune, L.t("Edit")) { onEdit(current) }
                    else ToolText(L.t("Edit")) { onEdit(current) }
                }
                if (current != null) ToolIcon(Icons.Filled.Share, L.t("Share")) {
                    if (current.isVideo) shareDirect(context, current) else sharing = current
                }
                if (current != null) ToolIcon(Icons.Filled.Delete, L.t("Delete")) {
                    scope.launch {
                        val deleted = withContext(Dispatchers.IO) {
                            runCatching { context.contentResolver.delete(current.uri, null, null) > 0 }.getOrDefault(false)
                        }
                        if (deleted) {
                            model.forget(current)
                            if (model.shots.isEmpty()) onClose()
                        } else {
                            // Not ours any more (reinstalled, or moved): Android asks the person.
                            pendingDelete = current
                            val sender = MediaStore.createDeleteRequest(context.contentResolver, listOf(current.uri)).intentSender
                            deleteRequest.launch(IntentSenderRequest.Builder(sender).build())
                        }
                    }
                }
            }
        }
        // Zoomed in, one finger moves the photograph about: the pages do not
        // turn and the swipes up (information) and down (close) do not fire.
        HorizontalPager(state = pager, modifier = Modifier.weight(1f), userScrollEnabled = !zoomed,
            key = { shots.getOrNull(it)?.id ?: it }) { page ->
            val shot = shots.getOrNull(page) ?: return@HorizontalPager
            // As on the iPhone: up for the information, down past the edge to close.
            val swipes = Modifier.verticalSwipes(onUp = { showsInfo = true }, onDown = onClose, blocked = { zoomed })
            if (shot.isVideo) ClipPage(shot, swipes)
            else PhotoPage(model, shot, swipes, isCurrent = page == pager.currentPage, onZoomed = { zoomed = it })
        }
    }

    if (showsInfo && current != null) {
        InfoSheet(model, current, onClose = { showsInfo = false }, onMap = { showsInfo = false; onMap(current) })
    }
    sharing?.let { shot -> ShareSheet(shot, onClose = { sharing = null }) }
    if (askingHeart) {
        val answer = { allowed: Boolean ->
            askingHeart = false
            heartConsent = if (allowed) Starred.Consent.ALLOWED else Starred.Consent.REFUSED
            Starred.setHeartConsent(context, heartConsent)
            val shot = current
            val liked = favorite
            if (allowed && shot != null && liked != null) {
                if (!liked) {
                    KaonaSounds.play(KaonaSounds.Sound.DROP)
                    Haptics.tick()
                }
                setHeart(shot, !liked)
            }
        }
        AlertDialog(
            // Dismissed without an answer, it will be asked again.
            onDismissRequest = { askingHeart = false },
            title = { Text(L.t("Like it in your photo library too?")) },
            text = { Text(L.t("The heart also marks this photo as a favorite in your phone's photo library, where your other apps see it. The star keeps it among your favorites in this app only."), fontSize = 13.sp) },
            confirmButton = { TextButton(onClick = { answer(true) }) { Text(L.t("Allow")) } },
            dismissButton = { TextButton(onClick = { answer(false) }) { Text(L.t("Don't allow")) } },
        )
    }
    naming?.let { shot ->
        SaveRecipeDialog(onDone = { name ->
            naming = null
            val recipe = shot.recipe
            if (name != null && recipe != null) {
                model.adoptRecipe(recipe, name)
                model.applyRecipe(recipe.copy(name = name))
            }
        })
    }
}

/**
 * Vertical swipes on a page, the iPhone's: up shows the information, pulled
 * down past the edge closes - the page following the finger meanwhile.
 * Horizontal movement is left alone, for the pager; nothing happens while a
 * photograph is zoomed in ([blocked]).
 */
@Composable
private fun Modifier.verticalSwipes(onUp: () -> Unit, onDown: () -> Unit, blocked: () -> Boolean = { false }): Modifier {
    val scope = rememberCoroutineScope()
    val pull = remember { androidx.compose.animation.core.Animatable(0f) }
    val up by rememberUpdatedState(onUp)
    val down by rememberUpdatedState(onDown)
    return this
        .graphicsLayer {
            translationY = pull.value
            // Pulled down, the page lets the black through, as it leaves.
            alpha = 1f - (pull.value / (size.height.coerceAtLeast(1f) * 1.2f)).coerceIn(0f, 0.5f)
        }
        .pointerInput(Unit) {
            awaitEachGesture {
                val first = awaitFirstDown(requireUnconsumed = false)
                if (blocked()) return@awaitEachGesture
                val slop = viewConfiguration.touchSlop
                var vertical = false
                var travel = 0f
                while (true) {
                    val event = awaitPointerEvent()
                    if (event.changes.count { it.pressed } > 1) break
                    val change = event.changes.firstOrNull { it.id == first.id } ?: break
                    if (!change.pressed) break
                    // Taken already by the photograph within - moving around it zoomed in.
                    if (change.isConsumed && !vertical) break
                    val d = change.position - first.position
                    if (!vertical) {
                        if (kotlin.math.abs(d.y) > slop && kotlin.math.abs(d.y) > kotlin.math.abs(d.x) * 1.5f) vertical = true
                        else if (kotlin.math.abs(d.x) > slop) break
                    }
                    if (vertical) {
                        travel = d.y
                        // Up only a little - the information comes as a sheet - down all the way.
                        val shown = if (travel < 0f) travel / 3f else travel
                        scope.launch { pull.snapTo(shown) }
                        change.consume()
                    }
                }
                if (vertical) {
                    when {
                        travel > 90.dp.toPx() -> down()
                        travel < -60.dp.toPx() -> up()
                    }
                }
                scope.launch { pull.animateTo(0f, androidx.compose.animation.core.spring(dampingRatio = 0.8f)) }
            }
        }
}

@Composable
private fun PhotoPage(model: CameraViewModel, shot: Shot, swipes: Modifier = Modifier, isCurrent: Boolean = true,
                      onZoomed: (Boolean) -> Unit = {}) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var image by remember(shot.id) { mutableStateOf<ImageBitmap?>(null) }
    var neutral by remember(shot.id) { mutableStateOf<ImageBitmap?>(null) }
    var comparing by remember { mutableStateOf(false) }
    var scale by remember(shot.id) { mutableFloatStateOf(1f) }
    var offset by remember(shot.id) { mutableStateOf(Offset.Zero) }
    LaunchedEffect(shot.id) {
        image = withContext(Dispatchers.IO) { Originals.decode(context, shot.uri, 2400)?.asImageBitmap() }
    }
    // A page that leaves the screen goes back to 1x; the one on screen says whether it is zoomed.
    LaunchedEffect(isCurrent) {
        if (!isCurrent) {
            scale = 1f
            offset = Offset.Zero
        }
    }
    val isZoomed = scale > 1f
    LaunchedEffect(isZoomed, isCurrent) { if (isCurrent) onZoomed(isZoomed) }
    LaunchedEffect(comparing) {
        if (comparing && neutral == null) neutral = withContext(Dispatchers.IO) {
            val file = ShotStore.neutralFile(shot.id)
            when {
                shot.neutralUri != null -> Originals.decode(context, shot.neutralUri, 2400)?.asImageBitmap()
                file.exists() -> android.graphics.BitmapFactory.decodeFile(file.absolutePath)?.asImageBitmap()
                else -> null
            }
        }
    }
    Column(Modifier.fillMaxSize().then(swipes)) {
        Box(
            Modifier.weight(1f).fillMaxWidth().clipToBounds()
                // Pinch to look closer, towards the fingers; one finger pans only
                // once zoomed, so a swipe at full size still turns the page. A
                // double tap goes in to 2.5x where tapped, or back to 1x, as in
                // the phone's gallery. Kept inside the photograph's edges.
                .pointerInput(shot.id) {
                    val centre = Offset(size.width / 2f, size.height / 2f)
                    // How far the photograph may move from the centre at this zoom.
                    fun held(wanted: Offset, zoom: Float): Offset {
                        val bitmap = image ?: return Offset.Zero
                        val fit = minOf(size.width / bitmap.width.toFloat(), size.height / bitmap.height.toFloat())
                        val roomX = maxOf(0f, (bitmap.width * fit * zoom - size.width) / 2f)
                        val roomY = maxOf(0f, (bitmap.height * fit * zoom - size.height) / 2f)
                        return Offset(wanted.x.coerceIn(-roomX, roomX), wanted.y.coerceIn(-roomY, roomY))
                    }
                    var lastTapAt = 0L
                    var lastTapPlace = Offset.Zero
                    val slop = viewConfiguration.touchSlop
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        var several = false
                        var moved = false
                        var upAt = down.uptimeMillis
                        do {
                            val event = awaitPointerEvent()
                            if (event.changes.size > 1) several = true
                            event.changes.firstOrNull()?.let {
                                upAt = it.uptimeMillis
                                if ((it.position - down.position).getDistance() > slop) moved = true
                            }
                            if (event.changes.size > 1 || scale > 1f) {
                                val zoom = (scale * event.calculateZoom()).coerceIn(1f, 6f)
                                val point = event.calculateCentroid(useCurrent = false) - centre
                                val ratio = zoom / scale
                                val wanted = point - (point - offset) * ratio + event.calculatePan()
                                scale = zoom
                                offset = if (zoom > 1f) held(wanted, zoom) else Offset.Zero
                                event.changes.forEach { if (it.positionChanged()) it.consume() }
                            }
                        } while (event.changes.any { it.pressed })
                        if (several || moved || upAt - down.uptimeMillis > 250) return@awaitEachGesture
                        val second = down.uptimeMillis - lastTapAt < 300 &&
                            (down.position - lastTapPlace).getDistance() < 48.dp.toPx()
                        if (!second) {
                            lastTapAt = upAt
                            lastTapPlace = down.position
                            return@awaitEachGesture
                        }
                        lastTapAt = 0L
                        val fromScale = scale
                        val fromOffset = offset
                        val toScale = if (scale > 1f) 1f else 2.5f
                        val toOffset = if (toScale == 1f) Offset.Zero else held((centre - down.position) * 1.5f, toScale)
                        scope.launch {
                            animate(0f, 1f, animationSpec = tween(250)) { t, _ ->
                                scale = fromScale + (toScale - fromScale) * t
                                offset = fromOffset + (toOffset - fromOffset) * t
                            }
                        }
                    }
                }
                // Holding still shows the neutral; a moving finger is a swipe,
                // not a compare - the iPhone's 0.18 s and 12 points.
                .pointerInput(shot.id) {
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        val slop = 12.dp.toPx()
                        val interrupted = withTimeoutOrNull(180) {
                            while (true) {
                                val event = awaitPointerEvent()
                                val change = event.changes.firstOrNull() ?: return@withTimeoutOrNull true
                                if (!change.pressed || event.changes.size > 1 ||
                                    (change.position - down.position).getDistance() > slop) return@withTimeoutOrNull true
                            }
                            @Suppress("UNREACHABLE_CODE") true
                        }
                        if (interrupted == null) {
                            comparing = true
                            waitForUpOrCancellation()
                            comparing = false
                        }
                    }
                },
            contentAlignment = Alignment.Center,
        ) {
            val shown = if (comparing) neutral ?: image else image
            shown?.let {
                Image(it, contentDescription = null, contentScale = ContentScale.Fit,
                    modifier = Modifier.fillMaxSize().graphicsLayer {
                        scaleX = scale; scaleY = scale; translationX = offset.x; translationY = offset.y
                    })
            }
        }
        Text(if (comparing) L.t("NEUTRAL") else L.t("HOLD TO COMPARE"),
            color = if (comparing) Kaona.Yellow else Color.White.copy(alpha = 0.55f), fontSize = 11.sp,
            modifier = Modifier.align(Alignment.CenterHorizontally).padding(top = 6.dp))
        shot.recipe?.let { recipe ->
            MonoText(summary(model, recipe), size = 10.sp, color = Color.White.copy(alpha = 0.6f),
                modifier = Modifier.align(Alignment.CenterHorizontally).padding(bottom = 8.dp, top = 2.dp))
        }
    }
}

/** What a frame was made with, in one line: the look and anything moved from zero. */
fun summary(model: CameraViewModel, recipe: ShotRecipe): String {
    val look = model.looks.firstOrNull { it.id == recipe.lookId }?.name ?: L.t("Neutral")
    val parts = mutableListOf(if (recipe.lookId.isEmpty()) look else "$look ${(recipe.intensity * 100).toInt()}%")
    if (recipe.grain > 0.005f) parts += L.t("Grain") + " ${(recipe.grain * 100).toInt()}"
    if (recipe.halation > 0.005f) parts += L.t("Halation") + " ${(recipe.halation * 100).toInt()}"
    if (kotlin.math.abs(recipe.blackPoint) > 0.005f) parts += L.t("Black") + " ${signed(recipe.blackPoint)}"
    if (kotlin.math.abs(recipe.temperature) > 0.005f) parts += L.t("Temp") + " ${signed(recipe.temperature)}"
    if (kotlin.math.abs(recipe.tint) > 0.005f) parts += L.t("Tint") + " ${signed(recipe.tint)}"
    return parts.joinToString(" · ")
}

@Composable
private fun ClipPage(shot: Shot, swipes: Modifier = Modifier) {
    var view by remember(shot.id) { mutableStateOf<VideoView?>(null) }
    var playing by remember(shot.id) { mutableStateOf(true) }
    var position by remember(shot.id) { mutableFloatStateOf(0f) }
    var duration by remember(shot.id) { mutableFloatStateOf(0f) }
    var scrubbing by remember(shot.id) { mutableStateOf(false) }
    // Where the clip is, four times a second.
    LaunchedEffect(view) {
        while (true) {
            view?.let { v ->
                if (!scrubbing) position = v.currentPosition / 1000f
                if (v.duration > 0) duration = v.duration / 1000f
            }
            kotlinx.coroutines.delay(250)
        }
    }
    Column(Modifier.fillMaxSize().then(swipes)) {
        Box(Modifier.weight(1f).fillMaxWidth().clickableNoRipple {
            val v = view ?: return@clickableNoRipple
            if (v.isPlaying) v.pause() else v.start()
            playing = v.isPlaying
        }, contentAlignment = Alignment.Center) {
            AndroidView(factory = { context ->
                VideoView(context).apply {
                    setVideoURI(shot.uri)
                    setOnPreparedListener { it.isLooping = true; start() }
                    setOnErrorListener { _, what, _ -> Diagnostics.log("clip: cannot play ($what)"); true }
                    view = this
                }
            }, modifier = Modifier.fillMaxWidth())
            if (!playing) {
                Box(Modifier.size(74.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.45f)),
                    contentAlignment = Alignment.Center) {
                    Icon(Icons.Filled.PlayArrow, contentDescription = null, tint = Color.White, modifier = Modifier.size(40.dp))
                }
            }
        }
        // The bar: where the clip is, and a finger to move it.
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            MonoText(clipLength(position.toDouble()), size = 10.sp, color = Color.White.copy(alpha = 0.7f),
                weight = FontWeight.Normal, modifier = Modifier.width(44.dp))
            Slider(
                value = position.coerceIn(0f, duration.coerceAtLeast(0.01f)),
                onValueChange = { scrubbing = true; position = it; view?.seekTo((it * 1000).toInt()) },
                onValueChangeFinished = { scrubbing = false },
                valueRange = 0f..duration.coerceAtLeast(0.01f),
                modifier = Modifier.weight(1f).height(32.dp),
                colors = SliderDefaults.colors(thumbColor = Color.White, activeTrackColor = Color.White,
                    inactiveTrackColor = Color.White.copy(alpha = 0.2f)),
            )
            MonoText(clipLength(duration.toDouble()), size = 10.sp, color = Color.White.copy(alpha = 0.7f),
                weight = FontWeight.Normal, modifier = Modifier.width(44.dp).padding(start = 6.dp))
        }
        shot.video?.let { video ->
            MonoText(L.t(video.kind).uppercase() + " · " + clipLength(video.duration), size = 10.sp,
                color = Color.White.copy(alpha = 0.6f),
                modifier = Modifier.align(Alignment.CenterHorizontally).padding(top = 2.dp, bottom = 8.dp))
        }
    }
}

private fun shareDirect(context: android.content.Context, shot: Shot) {
    val intent = Intent(Intent.ACTION_SEND).apply {
        type = if (shot.isVideo) "video/mp4" else "image/jpeg"
        putExtra(Intent.EXTRA_STREAM, shot.uri)
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
    context.startActivity(Intent.createChooser(intent, L.t("Share")))
}

@Composable
private fun SaveRecipeDialog(onDone: (String?) -> Unit) {
    var name by remember { mutableStateOf("") }
    AlertDialog(
        onDismissRequest = { onDone(null) },
        title = { Text(L.t("Save as recipe")) },
        text = {
            Column {
                Text(L.t("Adds this frame's settings to your recipes and applies them."), fontSize = 13.sp)
                OutlinedTextField(name, { name = it }, placeholder = { Text(L.t("Name")) }, singleLine = true,
                    modifier = Modifier.padding(top = 12.dp))
            }
        },
        confirmButton = { TextButton(onClick = { onDone(name.trim().ifEmpty { null }) }) { Text(L.t("Save")) } },
        dismissButton = { TextButton(onClick = { onDone(null) }) { Text(L.t("Cancel")) } },
    )
}
