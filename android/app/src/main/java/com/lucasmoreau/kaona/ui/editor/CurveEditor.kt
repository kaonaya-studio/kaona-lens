package com.lucasmoreau.kaona.ui.editor

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import com.lucasmoreau.kaona.render.preset.CurveMath
import com.lucasmoreau.kaona.render.preset.LightroomPreset

/**
 * A point curve shaped with a finger, as in Lightroom - the iPhone's
 * CurveEditor. Drag a point to move it; touch the line anywhere else to add
 * one there and carry on dragging it; pull a point well off the top or bottom
 * to remove it. The two ends stay at the left and right edges - where black
 * and white go - but can be raised or lowered, which is how a faded black is
 * made. The line is drawn with the function the LUT is baked from.
 *
 * [CurveMath] works in the iPhone's points, so touches go to it in dp.
 */
@Composable
fun CurveEditor(points: List<LightroomPreset.Point>, colour: Color, onChange: (List<LightroomPreset.Point>) -> Unit) {
    val density = LocalDensity.current.density
    val current by rememberUpdatedState(points)
    val change by rememberUpdatedState(onChange)
    var dragging by remember { mutableStateOf<Int?>(null) }
    var removing by remember { mutableStateOf(false) }

    Canvas(
        Modifier
            .fillMaxWidth()
            .aspectRatio(1.7f)
            .clip(RoundedCornerShape(6.dp))
            .background(Color.White.copy(alpha = 0.04f))
            .pointerInput(Unit) {
                awaitEachGesture {
                    val down = awaitFirstDown()
                    val width = size.width / density.toDouble()
                    val height = size.height / density.toDouble()
                    val startX = down.position.x / density.toDouble()
                    val startY = down.position.y / density.toDouble()
                    // Grab the nearest point if the touch landed on one; otherwise
                    // add a point on the curve where the finger is, and move that.
                    var list = current
                    var index = CurveMath.grab(list, startX, startY, width, height)
                    if (index == null) {
                        val (added, at) = CurveMath.insert(list, startX, width)
                        list = added
                        index = at
                        change(added)
                    }
                    dragging = index
                    down.consume()
                    if (index != null) {
                        // The gesture's own copy is the truth until it ends: the
                        // state handed back only arrives with the next frame.
                        while (true) {
                            val event = awaitPointerEvent()
                            val pointer = event.changes.firstOrNull { it.id == down.id } ?: break
                            if (!pointer.pressed) break
                            val x = pointer.position.x / density.toDouble()
                            val y = pointer.position.y / density.toDouble()
                            removing = CurveMath.isRemoving(list, index, y, height)
                            list = CurveMath.moved(list, index, x, y, width, height)
                            change(list)
                            pointer.consume()
                        }
                        if (removing) change(CurveMath.removed(list, index))
                    }
                    dragging = null
                    removing = false
                }
            },
    ) {
        val w = size.width
        val h = size.height
        val grid = Color.White.copy(alpha = 0.12f)
        for (i in 1 until 4) {
            val x = w * i / 4
            val y = h * i / 4
            drawLine(grid, Offset(x, 0f), Offset(x, h), strokeWidth = 1.dp.toPx())
            drawLine(grid, Offset(0f, y), Offset(w, y), strokeWidth = 1.dp.toPx())
        }
        drawLine(grid, Offset(0f, h), Offset(w, 0f), strokeWidth = 1.dp.toPx())

        val line = Path()
        CurveMath.path(points, w.toDouble(), h.toDouble()).forEachIndexed { i, (x, y) ->
            if (i == 0) line.moveTo(x.toFloat(), y.toFloat()) else line.lineTo(x.toFloat(), y.toFloat())
        }
        drawPath(line, colour, style = Stroke(width = 2.dp.toPx()))

        val radius = 7.dp.toPx()
        points.forEachIndexed { index, point ->
            val (x, y) = CurveMath.position(point, w.toDouble(), h.toDouble())
            val centre = Offset(x.toFloat(), y.toFloat())
            val alpha = if (dragging == index && removing) 0.3f else 1f
            drawCircle(if (dragging == index) colour else Color.Black, radius, centre, alpha = alpha)
            drawCircle(colour, radius, centre, alpha = alpha, style = Stroke(width = 2.dp.toPx()))
        }
    }
}
