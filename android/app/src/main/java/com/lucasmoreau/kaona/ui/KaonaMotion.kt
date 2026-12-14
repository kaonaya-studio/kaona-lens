package com.lucasmoreau.kaona.ui

import android.provider.Settings
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.EnterExitState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.animateDp
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/*
 * The gestures of the Kaona suite (Kaona Kit 1.0.0), in Compose with the kit's
 * durations and curves - kaona-os docs/kaona-studio/kit/README.md, "La version
 * native" - as the iPhone's KaonaMotion.swift. Each one ends by itself: nothing
 * runs at rest, and with animations off in the system the result is shown.
 */

object KaonaEasing {
    val Swap = CubicBezierEasing(0.22f, 0.8f, 0.22f, 1f)
    val Check = CubicBezierEasing(0.65f, 0f, 0.35f, 1f)
    val Tick = CubicBezierEasing(0.3f, 1.5f, 0.5f, 1f)
}

/** Animations switched off in the system (developer options, accessibility). */
@Composable
fun reducedMotion(): Boolean {
    val context = LocalContext.current
    return remember {
        Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
    }
}

/**
 * The kit's swap (Uppwind s1·d2): the old text blurs and rises 0.45 em, the new
 * one comes out of the blur from 0.45 em lower. The blur needs Android 12;
 * before it the text only fades and moves.
 */
@Composable
fun SwapText(text: String, emDp: Dp, content: @Composable (String) -> Unit) {
    if (reducedMotion()) {
        content(text)
        return
    }
    AnimatedContent(
        targetState = text,
        transitionSpec = {
            (fadeIn(tween(420, 60, KaonaEasing.Swap)) +
                slideInVertically(tween(420, 60, KaonaEasing.Swap)) { (it * 0.45f).toInt().coerceAtLeast(1) }) togetherWith
                (fadeOut(tween(336, 0, KaonaEasing.Swap)) +
                    slideOutVertically(tween(336, 0, KaonaEasing.Swap)) { -(it * 0.45f).toInt().coerceAtLeast(1) })
        },
        label = "swap",
    ) { shown ->
        val blur by transition.animateDp(
            transitionSpec = { tween(if (targetState == EnterExitState.Visible) 420 else 336, easing = KaonaEasing.Swap) },
            label = "swap blur",
        ) { state -> if (state == EnterExitState.Visible) 0.dp else 6.dp }
        Box(Modifier.blur(blur)) { content(shown) }
    }
}

/**
 * The kit's check mark - the path M5.5 12.5 L9.7 16.7 L18.5 7.3 in a square
 * of 24 - drawn from end to end when it appears (320 ms). Never the character
 * U+2713.
 */
@Composable
fun KaonaCheck(color: Color, size: Dp = 22.dp) {
    val reduced = reducedMotion()
    val drawn = remember { Animatable(if (reduced) 1f else 0f) }
    LaunchedEffect(Unit) { if (!reduced) drawn.animateTo(1f, tween(320, easing = KaonaEasing.Check)) }
    Canvas(Modifier.size(size)) {
        val k = this.size.minDimension / 24f
        val path = Path().apply {
            moveTo(5.5f * k, 12.5f * k)
            lineTo(9.7f * k, 16.7f * k)
            lineTo(18.5f * k, 7.3f * k)
        }
        val measure = PathMeasure().apply { setPath(path, false) }
        val part = Path()
        measure.getSegment(0f, measure.length * drawn.value, part, true)
        drawPath(part, color, style = Stroke(width = 2.4f * k, cap = StrokeCap.Round, join = StrokeJoin.Round))
    }
}

/**
 * The kit's ring of graduations (Uppwind s4·a5), as a progress: one more
 * graduation lights up - and lengthens from the outer edge - as the work goes on.
 */
@Composable
fun KaonaRing(fraction: Float, lit: Color, size: Dp = 22.dp, ticks: Int = 30) {
    val reduced = reducedMotion()
    val on = (fraction.coerceIn(0f, 1f) * ticks).toInt()
    Box(Modifier.size(size), contentAlignment = Alignment.Center) {
        for (index in 0 until ticks) {
            val stretch by animateFloatAsState(
                if (index < on) 1.55f else 1f,
                if (reduced) tween(0) else tween(180, easing = KaonaEasing.Tick),
                label = "tick",
            )
            Canvas(Modifier.size(size)) {
                val length = this.size.minDimension * 0.2f
                val width = (this.size.minDimension / 18f).coerceAtLeast(1.2f * density)
                rotate(index * 360f / ticks) {
                    drawLine(if (index < on) lit else Color.White.copy(alpha = 0.22f),
                        start = Offset(center.x, 0f), end = Offset(center.x, length * stretch),
                        strokeWidth = width, cap = StrokeCap.Round)
                }
            }
        }
    }
}
