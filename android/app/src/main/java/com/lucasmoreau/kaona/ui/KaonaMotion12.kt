package com.lucasmoreau.kaona.ui

import android.os.Handler
import android.os.Looper
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.foundation.background
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.FavoriteBorder
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.StarBorder
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.lucasmoreau.kaona.app.Haptics
import com.lucasmoreau.kaona.app.KaonaSounds
import kotlinx.coroutines.launch
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin

/*
 * The second wave of the suite's gestures (Kaona Kit 1.2.0), in Compose with
 * the kit's durations and curves - kaona-os docs/kaona-studio/kit/README.md,
 * "Les briques 1.2.0 en natif" (copied in vendor/kaona-kit/1.3.0/README.md) -
 * as the iPhone's KaonaMotion12.swift. Each sets its final state at once; the
 * movement only starts from the old look, ends by itself, runs nothing at rest
 * and, with animations off in the system, is not played at all.
 *
 * Each gesture moves one progress (0 to 1, linear) and computes its shape from
 * it while drawing: no recomposition per frame, and the kit's curves exactly.
 */

object KaonaEasing12 {
    /** CSS ease-out, the kit's "ease-out". */
    val EaseOut = CubicBezierEasing(0f, 0f, 0.58f, 1f)
    val EaseInOut = CubicBezierEasing(0.42f, 0f, 0.58f, 1f)
    /** flyTo. */
    val Fly = CubicBezierEasing(0.45f, 0f, 0.35f, 1f)
    /** pill, with its slight overshoot. */
    val Pill = CubicBezierEasing(0.3f, 1.25f, 0.5f, 1f)
    /** hud, in. */
    val Hud = CubicBezierEasing(0.22f, 0.8f, 0.22f, 1f)
}

/** The kit's colours in Kaona Lens: the heart is the accent (`--kaona-like`), done is green (`--kaona-yes`). */
object KaonaColor {
    val Accent = Kaona.Yellow
    val Like = Accent
    val Yes = Kaona.Green
}

/** Between [from] and [to] along [at] (0..1) of one stretch, eased. */
private fun ease(at: Float, from: Float, to: Float) = from + (to - from) * KaonaEasing12.EaseOut.transform(at.coerceIn(0f, 1f))

/** A value moved through keyframes `(time in ms, value)`, the first at 0, each stretch eased out. */
private fun keyframed(ms: Float, frames: List<Pair<Float, Float>>): Float {
    for (i in 1 until frames.size) {
        val (t1, v1) = frames[i]
        val (t0, v0) = frames[i - 1]
        if (ms <= t1) return ease((ms - t0) / (t1 - t0), v0, v1)
    }
    return frames.last().second
}

// like

private val HEART = listOf(0f to 1f, 120f to 0.72f, 290f to 1.22f, 460f to 1f)

/**
 * The kit's `like` (Uppwind s5·a3, s8·d1) for a photograph's favourite: the
 * heart sets at once; filled, it presses down and springs back (460 ms,
 * 1 → 0.72 → 1.22 → 1), a ring opens (0.4 → 1.5) and six sparks leave 60°
 * apart, to 0.85 × the button's size (520 ms). With `drop` and a light tap.
 *
 * The heart (the library's favourite) with `drop`; Lens's star takes it too,
 * silent ([star], [sound] off). [plays] off gives a tap with no movement, no
 * sound and no tap, for a heart that first asks. [onLongClick]: debug only.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun KaonaLikeButton(
    liked: Boolean,
    description: String,
    star: Boolean = false,
    sound: Boolean = true,
    plays: Boolean = true,
    onLongClick: (() -> Unit)? = null,
    onToggle: () -> Unit,
) {
    val reduced = reducedMotion()
    val burst = remember { Animatable(1f) }
    var likes by remember { mutableIntStateOf(0) }
    LaunchedEffect(likes) {
        if (likes == 0 || reduced) return@LaunchedEffect
        burst.snapTo(0f)
        burst.animateTo(1f, tween(520, easing = LinearEasing))
    }
    Box(
        Modifier.size(40.dp).clip(RoundedCornerShape(50))
            .combinedClickable(role = Role.Switch, onLongClick = onLongClick) {
                if (!liked && plays) {
                    likes++
                    if (sound) KaonaSounds.play(KaonaSounds.Sound.DROP)
                    Haptics.tick()
                }
                onToggle()
            }
            .semantics { contentDescription = description; selected = liked }
            .drawBehind {
                val t = burst.value
                if (t >= 1f) return@drawBehind
                val ms = t * 520f
                val e = KaonaEasing12.EaseOut.transform(t)
                val button = 22.dp.toPx()
                drawCircle(KaonaColor.Like.copy(alpha = 0.7f * (1 - e)), radius = button / 2 * (0.4f + 1.1f * e),
                    style = Stroke(1.5.dp.toPx()))
                val spark = if (ms < 200f) 1f else 1f - ease((ms - 200f) / 320f, 0f, 1f)
                val reach = button * 0.85f * (0.35f + 0.65f * e)
                for (i in 0 until 6) {
                    val angle = i * PI / 3 - PI / 2
                    drawCircle(KaonaColor.Like.copy(alpha = spark), radius = 1.75.dp.toPx(),
                        center = center + Offset((cos(angle) * reach).toFloat(), (sin(angle) * reach).toFloat()))
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        val icon = when {
            star -> if (liked) Icons.Filled.Star else Icons.Filled.StarBorder
            else -> if (liked) Icons.Filled.Favorite else Icons.Filled.FavoriteBorder
        }
        Icon(icon, contentDescription = null,
            tint = if (liked) KaonaColor.Like else Color.White,
            modifier = Modifier.size(22.dp).graphicsLayer {
                val s = if (burst.value >= 1f) 1f else keyframed(burst.value * 520f, HEART)
                scaleX = s; scaleY = s
            })
    }
}

// the star as a check

/** A five-pointed star filling [size], from the top point clockwise, so a measure draws it as the check is drawn. */
private fun starPath(size: Float): Path = Path().apply {
    val outer = size / 2
    val inner = outer * 0.45f
    val cx = size / 2
    val cy = size / 2 + size * 0.04f
    for (i in 0 until 10) {
        val r = if (i % 2 == 0) outer else inner
        val angle = i * PI / 5 - PI / 2
        val x = cx + (cos(angle) * r).toFloat()
        val y = cy + (sin(angle) * r).toFloat()
        if (i == 0) moveTo(x, y) else lineTo(x, y)
    }
    close()
}

/**
 * The star with the kit's `check` (320 ms, cubic-bezier(0.65, 0, 0.35, 1)):
 * starred, its outline draws itself from the top point round, and it fills as
 * the line closes. Silent, with the light tap. Unstarring only empties it;
 * with animations off the full star is simply shown.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun KaonaStarCheckButton(starred: Boolean, description: String, onLongClick: (() -> Unit)? = null, onToggle: () -> Unit) {
    val reduced = reducedMotion()
    val drawn = remember { Animatable(1f) }
    var stars by remember { mutableIntStateOf(0) }
    LaunchedEffect(stars) {
        if (stars == 0 || reduced) return@LaunchedEffect
        drawn.snapTo(0f)
        drawn.animateTo(1f, tween(320, easing = KaonaEasing.Check))
    }
    Box(
        Modifier.size(40.dp).clip(RoundedCornerShape(50))
            .combinedClickable(role = Role.Switch, onLongClick = onLongClick) {
                if (!starred) {
                    stars++
                    Haptics.tick()
                }
                onToggle()
            }
            .semantics { contentDescription = description; selected = starred },
        contentAlignment = Alignment.Center,
    ) {
        Canvas(Modifier.size(20.dp)) {
            val path = starPath(this.size.minDimension)
            val t = if (starred) drawn.value else 1f
            if (starred) drawPath(path, KaonaColor.Like.copy(alpha = ((t - 0.6f) / 0.4f).coerceIn(0f, 1f)))
            val part = Path()
            val measure = PathMeasure().apply { setPath(path, false) }
            measure.getSegment(0f, measure.length * t, part, true)
            drawPath(part, if (starred) KaonaColor.Like else Color.White,
                style = Stroke(width = 1.8.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
        }
    }
}

// flyTo + bump

/** The flight's shape at [t] (0..1 of its 600 ms, linear): how far along, on the kit's curve. */
fun flyProgress(t: Float) = KaonaEasing12.Fly.transform(t.coerceIn(0f, 1f))

private val BUMP = listOf(0f to 1f, 150f to 1.2f, 290f to 0.96f, 420f to 1f)

/** The kit's `bump` at [t] (0..1 of its 420 ms): 1 → 1.2 → 0.96 → 1. */
fun bumpScale(t: Float) = if (t >= 1f) 1f else keyframed(t * 420f, BUMP)

// confirm

/** Where a Save or Share button is in the kit's `confirm` (Uppwind s2·h3, s4·d2, s6·c4). */
sealed interface ConfirmPhase {
    data object Idle : ConfirmPhase
    /** At work; with the share done so far when it is known, never made up. */
    data class Working(val fraction: Float? = null) : ConfirmPhase
    data object Done : ConfirmPhase
}

private val SHAKE = listOf(0f to 0f, 70f to -12f, 154f to 10f, 238f to -7f, 322f to 4f, 420f to 0f)

/**
 * The kit's `confirm` around a button's label: while the work lasts a sheen
 * crosses it (1.1 s, the only thing that loops, and only then) and it fills
 * with the progress; done, it turns green and a check draws itself (320 ms);
 * each new [failures] shakes it (420 ms). The sounds are played by whoever
 * knows the outcome.
 */
@Composable
fun KaonaConfirmLabel(phase: ConfirmPhase, failures: Int, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    val reduced = reducedMotion()
    val shake = remember { Animatable(1f) }
    LaunchedEffect(failures) {
        if (failures == 0 || reduced) return@LaunchedEffect
        shake.snapTo(0f)
        shake.animateTo(1f, tween(420, easing = LinearEasing))
    }
    val fill = (phase as? ConfirmPhase.Working)?.fraction
    Box(
        modifier
            .graphicsLayer { translationX = if (shake.value >= 1f) 0f else keyframed(shake.value * 420f, SHAKE).dp.toPx() }
            .clip(RoundedCornerShape(50))
            .drawBehind {
                drawRect(if (phase == ConfirmPhase.Done) KaonaColor.Yes else Color.White.copy(alpha = 0.12f))
                if (fill != null) {
                    drawRect(KaonaColor.Accent.copy(alpha = 0.35f), size = Size(size.width * fill.coerceIn(0.04f, 1f), size.height))
                }
            }
            .padding(horizontal = 12.dp, vertical = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.graphicsLayer { alpha = if (phase == ConfirmPhase.Done) 0f else 1f }) { content() }
        if (phase == ConfirmPhase.Done) KaonaCheck(Color.White, 18.dp)
        if (phase is ConfirmPhase.Working && !reduced) Sheen(Modifier.matchParentSize())
    }
}

/** The sheen that crosses a working button, 1.1 s. It exists only while the work does. */
@Composable
private fun Sheen(modifier: Modifier) {
    val across by rememberInfiniteTransition(label = "sheen").animateFloat(
        -0.5f, 1f, infiniteRepeatable(tween(1100, easing = KaonaEasing12.EaseInOut), RepeatMode.Restart), label = "sheen x",
    )
    Box(modifier.drawBehind {
        val w = size.width * 0.5f
        val x = size.width * across
        drawRect(Brush.horizontalGradient(listOf(Color.Transparent, Color.White.copy(alpha = 0.28f), Color.Transparent),
            startX = x, endX = x + w), topLeft = Offset(x, 0f), size = Size(w, size.height))
    })
}

// hud

/**
 * The kit's `hud` (Uppwind s6·b2): the glass square with sixteen tiles, for
 * exposure, ISO and white balance while a dial moves. Shown from the hand only
 * (each dial calls [show]); gone 1.3 s after the last call. Only the HUD reads
 * this, so a dial that moves recomposes the HUD, not the camera screen.
 */
object KaonaHud {
    data class Shown(val icon: ImageVector, val fraction: Float, val text: String)

    var shown by mutableStateOf<Shown?>(null)
        private set

    private val main = Handler(Looper.getMainLooper())
    private val hide = Runnable { shown = null }

    fun show(icon: ImageVector, fraction: Float, text: String) {
        shown = Shown(icon, if (fraction.isNaN()) 0f else fraction.coerceIn(0f, 1f), text)
        main.removeCallbacks(hide)
        main.postDelayed(hide, 1300)
    }
}

/** In 240 ms (scale 0.94 → 1 and opacity); out in a fade. Takes no touches; silent for TalkBack, the dial reads its value. */
@Composable
fun KaonaHudView(modifier: Modifier = Modifier) {
    val reduced = reducedMotion()
    val shown = KaonaHud.shown
    var last by remember { mutableStateOf<KaonaHud.Shown?>(null) }
    if (shown != null) last = shown
    AnimatedVisibility(
        visible = shown != null,
        modifier = modifier.clearAndSetSemantics {},
        enter = if (reduced) fadeIn(tween(0)) else fadeIn(tween(240, easing = KaonaEasing12.Hud)) +
            scaleIn(tween(240, easing = KaonaEasing12.Hud), initialScale = 0.94f),
        exit = fadeOut(tween(if (reduced) 0 else 200)),
    ) {
        val value = shown ?: last ?: return@AnimatedVisibility
        Column(
            Modifier.size(104.dp, 96.dp).clip(RoundedCornerShape(18.dp)).background(Color(0x99222228)),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(7.dp, Alignment.CenterVertically),
        ) {
            Icon(value.icon, contentDescription = null, tint = Color.White, modifier = Modifier.size(26.dp))
            MonoText(value.text, size = 11.sp, weight = FontWeight.SemiBold)
            val lit = (value.fraction * 16).let { kotlin.math.round(it).toInt() }
            Row(horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                for (i in 0 until 16) {
                    Box(Modifier.size(3.5.dp, 6.dp).clip(RoundedCornerShape(1.dp))
                        .background(if (i < lit) Color.White.copy(alpha = 0.94f) else Color.White.copy(alpha = 0.2f)))
                }
            }
        }
    }
}

// pill

/**
 * The kit's `pill` (Uppwind s3·a3, s9·b5) on a row of choices: the lit capsule
 * slides from one to the other and stretches a little (340 ms). Drawn behind
 * the labels, so its frames redraw and recompose nothing.
 */
@Composable
fun KaonaPillRow(labels: List<String>, selected: Int, onSelect: (Int) -> Unit, modifier: Modifier = Modifier) {
    val reduced = reducedMotion()
    val bounds = remember { mutableStateMapOf<Int, Pair<Float, Float>>() }
    val x = remember { Animatable(0f) }
    val w = remember { Animatable(0f) }
    val target = bounds[selected]
    LaunchedEffect(target) {
        val (tx, tw) = target ?: return@LaunchedEffect
        if (reduced || w.value == 0f) {
            x.snapTo(tx); w.snapTo(tw)
        } else {
            launch { x.animateTo(tx, tween(340, easing = KaonaEasing12.Pill)) }
            w.animateTo(tw, tween(340, easing = KaonaEasing12.Pill))
        }
    }
    Row(
        modifier.clip(RoundedCornerShape(50)).background(Kaona.ChipOff).padding(3.dp)
            .drawBehind {
                if (w.value > 0f) {
                    drawRoundRect(Kaona.ChipOn, topLeft = Offset(x.value, 0f), size = Size(w.value, size.height),
                        cornerRadius = CornerRadius(size.height / 2))
                }
            },
    ) {
        val chosen = selected
        labels.forEachIndexed { index, label ->
            MonoText(label, size = 12.sp, color = if (index == chosen) Color.Black else Color.White.copy(alpha = 0.6f),
                weight = FontWeight.Bold,
                modifier = Modifier
                    .onGloballyPositioned { bounds[index] = it.positionInParent().x to it.size.width.toFloat() }
                    .clip(RoundedCornerShape(50))
                    .clickable(role = Role.Tab) { onSelect(index) }
                    .semantics { this.selected = index == chosen }
                    .padding(horizontal = 14.dp, vertical = 6.dp))
        }
    }
}

/** Where [value] sits in [range], 0..1, for the HUD's tiles. */
fun hudFraction(value: Float, range: ClosedFloatingPointRange<Float>) =
    (value - range.start) / (range.endInclusive - range.start).coerceAtLeast(0.01f)

/** The arc's height for a flight of [distancePx]: 30 dp plus a quarter of the distance, 120 dp at most. */
fun flightLift(distancePx: Float, density: Float) = min(120f * density, 30f * density + 0.25f * distancePx)
