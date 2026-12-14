package com.lucasmoreau.kaona.ui

import com.lucasmoreau.kaona.app.Haptics
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.roundToInt

/**
 * Exposure compensation as a ruler: quarter-stop ticks, whole stops taller and
 * labelled, a red index on the value. Dragging moves it in thirds of a stop,
 * with a catch at zero - the iPhone's ExposureScale.
 */
@Composable
fun ExposureScale(
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    onChange: (Float) -> Unit,
    modifier: Modifier = Modifier,
) {
    val current by rememberUpdatedState(value)
    var dragStart by remember { mutableFloatStateOf(0f) }
    var dragged by remember { mutableFloatStateOf(0f) }
    val low = range.start.coerceAtMost(0f)
    val high = range.endInclusive.coerceAtLeast(0f)

    fun snap(v: Float): Float {
        val third = (v * 3f).roundToInt() / 3f
        return if (abs(third) < 0.17f) 0f else third.coerceIn(low, high)
    }

    // The scale is drawn inset, so the end stops' labels stay whole within it.
    val inset = with(LocalDensity.current) { 10.dp.toPx() }

    Canvas(
        modifier
            .pointerInput(low, high) {
                detectTapGestures { offset ->
                    val v = low + (high - low) * ((offset.x - inset) / (size.width - 2 * inset).coerceAtLeast(1f))
                    onChange(snap(v))
                }
            }
            .pointerInput(low, high) {
                detectHorizontalDragGestures(
                    onDragStart = { dragStart = current; dragged = 0f },
                ) { change, amount ->
                    change.consume()
                    dragged += amount
                    val next = snap(dragStart + (high - low) * dragged / (size.width - 2 * inset).coerceAtLeast(1f))
                    if (next != current) {
                        // A notch, as a physical dial clicks - and a firmer one at zero.
                        if (abs(next) < 0.001f) Haptics.homeDetent() else Haptics.detent()
                        onChange(next)
                    }
                }
            },
    ) {
        val span = (high - low).coerceAtLeast(0.01f)
        fun x(stops: Float) = inset + (size.width - 2 * inset) * (stops - low) / span
        val paint = android.graphics.Paint().apply {
            color = android.graphics.Color.argb(115, 255, 255, 255)
            textSize = 10f * density
            typeface = android.graphics.Typeface.MONOSPACE
            textAlign = android.graphics.Paint.Align.CENTER
            isAntiAlias = true
        }
        var quarter = floor(low * 4f) / 4f
        while (quarter <= high + 0.001f) {
            val whole = abs(quarter - quarter.roundToInt()) < 0.01f
            val tick = if (whole) 12f * density else 6f * density
            val color = Color.White.copy(alpha = if (whole) 0.65f else 0.30f)
            val px = x(quarter)
            drawLine(color, Offset(px, size.height - tick), Offset(px, size.height), 1f * density)
            if (whole) {
                val label = if (quarter.roundToInt() == 0) "0" else String.format(java.util.Locale.US, "%+d", quarter.roundToInt())
                drawIntoCanvas { it.nativeCanvas.drawText(label, px, size.height - tick - 3f * density, paint) }
            }
            quarter += 0.25f
        }
        val index = x(value.coerceIn(low, high))
        drawLine(Kaona.Red, Offset(index, size.height - 16f * density), Offset(index, size.height), 2f * density)
    }
}
