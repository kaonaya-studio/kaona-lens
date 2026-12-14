package com.lucasmoreau.kaona.ui.editor

import com.lucasmoreau.kaona.render.StillRenderer
import com.lucasmoreau.kaona.render.eraser.EraseStroke
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * The editor's framing: the turn, the straightening and the cut, worked out
 * as the iPhone's PhotoEditor does - its `cropLayout`, `frameGeometry` and
 * `sourcePoint` - and handed to the GPU as one texture transform.
 *
 * Core Image counts y upwards; bitmaps and the GPU path here count it from the
 * top. The shift is kept in Core Image's sense, as the iPhone stores it, and
 * turned over only where a rectangle is placed.
 */
object Framing {
    class Layout(val theta: Double, val fullW: Double, val fullH: Double, val w: Double, val h: Double)

    /**
     * The frame for a source of this size: its aspect, the largest such frame
     * that fits inside the turned and straightened picture, and the frame at
     * the chosen zoom. The largest fit is computed rather than approximated, so
     * straightening never shows a corner.
     */
    fun layout(crop: CropState, width: Double, height: Double): Layout {
        val theta = (crop.turns * 90.0 + crop.straighten) * PI / 180
        val c = abs(cos(theta))
        val s = abs(sin(theta))
        val turnedLandscape = if (crop.turns % 2 == 0) width > height else height > width
        val portrait = crop.ratio.portrait
        val aspect = if (portrait != null) {
            if (crop.landscape ?: turnedLandscape) 1 / portrait else portrait
        } else {
            if (crop.turns % 2 == 0) width / height else height / width
        }
        val fullH = min(width / (aspect * c + s), height / (aspect * s + c))
        val fullW = fullH * aspect
        val scale = max(crop.scale, 1.0)
        return Layout(theta, fullW, fullH, fullW / scale, fullH / scale)
    }

    /**
     * The rectangle cut from the picture turned about its centre - visually
     * clockwise by [theta] - with y from the top, in source pixels.
     */
    class Geometry(val theta: Double, val left: Double, val top: Double, val width: Double, val height: Double)

    /** Null when nothing is turned or cut. */
    fun geometry(crop: CropState, width: Int, height: Int): Geometry? {
        if (crop.isIdentity || width <= 1 || height <= 1) return null
        val w = width.toDouble()
        val h = height.toDouble()
        val layout = layout(crop, w, h)
        val maxX = (layout.fullW - layout.w) / 2
        val maxY = (layout.fullH - layout.h) / 2
        val dx = min(max(crop.shiftX, -maxX), maxX)
        val dy = min(max(crop.shiftY, -maxY), maxY)
        // Placed as Core Image places it, y upwards, and made whole pixels
        // outwards as CGRect.integral does - a hair of tolerance so arithmetic
        // noise does not add a pixel.
        val minX = floor(w / 2 + dx - layout.w / 2 + 1e-7)
        val minY = floor(h / 2 + dy - layout.h / 2 + 1e-7)
        val maxXr = ceil(w / 2 + dx + layout.w / 2 - 1e-7)
        val maxYr = ceil(h / 2 + dy + layout.h / 2 - 1e-7)
        return Geometry(layout.theta, minX, h - maxYr, maxXr - minX, maxYr - minY)
    }

    /**
     * What the renderer needs to draw the frame: its size - at most [maxEdge]
     * on the long side, 0 for the frame's own size - and where each of its
     * pixels comes from in the source.
     */
    fun frame(crop: CropState, width: Int, height: Int, maxEdge: Int): StillRenderer.Frame {
        val g = geometry(crop, width, height) ?: Geometry(0.0, 0.0, 0.0, width.toDouble(), height.toDouble())
        val k = if (maxEdge > 0) min(1.0, maxEdge / max(g.width, g.height)) else 1.0
        val outW = max(1, (g.width * k).roundToInt())
        val outH = max(1, (g.height * k).roundToInt())
        return StillRenderer.Frame(outW, outH, texMatrix(g, width.toDouble(), height.toDouble()))
    }

    /**
     * Output (u, v) to source (u, v), both from the top left: along the cut
     * rectangle's sides, then turned back about the centre.
     *
     * p = R(-theta) (q - centre) + centre, with q = (left + u w, top + v h).
     */
    private fun texMatrix(g: Geometry, width: Double, height: Double): FloatArray {
        val c = cos(g.theta)
        val s = sin(g.theta)
        val ax = g.left - width / 2
        val ay = g.top - height / 2
        val m = FloatArray(16)
        m[0] = (c * g.width / width).toFloat()
        m[1] = (-s * g.width / height).toFloat()
        m[4] = (s * g.height / width).toFloat()
        m[5] = (c * g.height / height).toFloat()
        m[10] = 1f
        m[12] = ((c * ax + s * ay + width / 2) / width).toFloat()
        m[13] = ((-s * ax + c * ay + height / 2) / height).toFloat()
        m[15] = 1f
        return m
    }

    /**
     * A point on the frame as drawn - [u], [v] fractions of it from the top
     * left - as a fraction of the source, back through the crop, the
     * straightening and the turns. Five decimals: a tenth of a pixel on a
     * 48-megapixel frame, and half the size in the saved edit.
     */
    fun sourcePoint(crop: CropState, width: Int, height: Int, u: Double, v: Double): EraseStroke.Point {
        val w = width.toDouble()
        val h = height.toDouble()
        val g = geometry(crop, width, height)
        val px: Double
        val py: Double
        if (g != null) {
            val qx = g.left + u * g.width - w / 2
            val qy = g.top + v * g.height - h / 2
            val c = cos(g.theta)
            val s = sin(g.theta)
            px = c * qx + s * qy + w / 2
            py = -s * qx + c * qy + h / 2
        } else {
            px = u * w
            py = v * h
        }
        return EraseStroke.Point(round5(px / w), round5(py / h))
    }

    /** Swift's rounded(): halves away from zero. */
    private fun round5(x: Double): Double {
        val scaled = x * 100_000
        return (if (scaled >= 0) floor(scaled + 0.5) else ceil(scaled - 0.5)) / 100_000
    }

    /**
     * The frame moved by a drag on the photograph: [tx], [ty] in the same
     * units as [drawnWidth], the width the picture is drawn at. Finger right
     * moves the picture right, so the frame goes left; the screen counts y
     * downwards, the shift upwards.
     */
    fun dragged(crop: CropState, startX: Double, startY: Double, tx: Double, ty: Double,
                drawnWidth: Double, width: Int, height: Int): CropState {
        val layout = layout(crop, width.toDouble(), height.toDouble())
        val pixelsPerPoint = layout.w / max(drawnWidth, 1.0)
        val maxX = (layout.fullW - layout.w) / 2
        val maxY = (layout.fullH - layout.h) / 2
        val x = startX - tx * pixelsPerPoint
        val y = startY + ty * pixelsPerPoint
        return crop.copy(shiftX = min(max(x, -maxX), maxX), shiftY = min(max(y, -maxY), maxY))
    }

    fun isLandscapeAfterTurns(crop: CropState, width: Int, height: Int): Boolean {
        val landscape = width > height
        return if (crop.turns % 2 == 0) landscape else !landscape
    }
}
