package com.lucasmoreau.kaona.render.preset

import com.lucasmoreau.kaona.render.preset.LightroomPreset.Point
import kotlin.math.hypot

/**
 * The curve editor's arithmetic - the iPhone's CurveEditor without its view.
 *
 * The curve itself is [LightroomPreset.evaluate], the function the LUT is baked
 * from, so what the editor draws is exactly what the photograph gets. This is
 * the rest: where points sit on screen, which one a touch grabs, how a point is
 * added on the line, how a dragged one is kept a function, and when one pulled
 * off the top or bottom is removed. The two ends stay at the left and right
 * edges - they are where black and white go - but can be raised or lowered.
 *
 * View units: the editor's own (points on the iPhone), origin top left, y down.
 * Curve units: Lightroom's 0-255. Points are kept sorted by x.
 */
object CurveMath {
    /** Segments the line is drawn with. */
    const val STEPS = 96

    /** How near a touch must land to grab a point, in view units. */
    const val GRAB_RADIUS = 28.0

    /** How far past the top or bottom edge a point is pulled to be removed, in view units. */
    const val REMOVE_MARGIN = 30.0

    /** The closest an inner point comes to its neighbours, in curve units. */
    const val MIN_GAP = 2.0

    /** Where a point sits in a view [width] x [height]. */
    fun position(point: Point, width: Double, height: Double): Pair<Double, Double> =
        Pair(point.x / 255 * width, (1 - point.y / 255) * height)

    /** The line to draw: [steps] + 1 view positions, left to right. */
    fun path(points: List<Point>, width: Double, height: Double, steps: Int = STEPS): List<Pair<Double, Double>> =
        List(steps + 1) { i ->
            val x = i.toDouble() / steps.toDouble()
            val y = LightroomPreset.evaluate(points, x)
            Pair(x * width, (1 - y) * height)
        }

    /** The point a touch at ([x], [y]) grabs: the nearest, when it is within [GRAB_RADIUS]. */
    fun grab(points: List<Point>, x: Double, y: Double, width: Double, height: Double): Int? {
        fun distance(index: Int): Double {
            val (px, py) = position(points[index], width, height)
            return hypot(px - x, py - y)
        }
        // The first of equally near points, as Swift's min(by:) picks.
        val nearest = points.indices.minByOrNull { distance(it) } ?: return null
        return if (distance(nearest) < GRAB_RADIUS) nearest else null
    }

    /**
     * A touch that grabbed nothing: a new point on the line under it, to be
     * dragged from there. The new list, and where the point landed in it.
     */
    fun insert(points: List<Point>, x: Double, width: Double): Pair<List<Point>, Int?> {
        val curveX = swiftMin(swiftMax(x / width, 0.0), 1.0) * 255
        val curveY = LightroomPreset.evaluate(points, curveX / 255) * 255
        val added = (points + Point(curveX, curveY)).sortedBy { it.x }
        val index = added.indexOfFirst { it.x == curveX }
        return Pair(added, if (index >= 0) index else null)
    }

    /** True for the two ends, which every curve needs and which never move sideways. */
    fun isEnd(points: List<Point>, index: Int): Boolean = index == 0 || index == points.size - 1

    /** Whether a drag to height [y] marks the point for removal on release. */
    fun isRemoving(points: List<Point>, index: Int, y: Double, height: Double): Boolean =
        !isEnd(points, index) && (y < -REMOVE_MARGIN || y > height + REMOVE_MARGIN)

    /**
     * [points] with the one at [index] following a touch at ([x], [y]): any
     * height on the curve's scale; sideways only between its neighbours, so the
     * curve stays a function, and not at all for an end.
     */
    fun moved(points: List<Point>, index: Int, x: Double, y: Double, width: Double, height: Double): List<Point> {
        var curveY = (1 - y / height) * 255
        curveY = swiftMin(swiftMax(curveY, 0.0), 255.0)
        var curveX = points[index].x
        if (!isEnd(points, index)) {
            val low = points[index - 1].x + MIN_GAP
            val high = points[index + 1].x - MIN_GAP
            curveX = swiftMin(swiftMax(x / width * 255, low), high)
        }
        return points.toMutableList().also { it[index] = Point(curveX, curveY) }
    }

    /** [points] without the one at [index] - unless it is an end, which stays. */
    fun removed(points: List<Point>, index: Int): List<Point> =
        if (index > 0 && index < points.size - 1) points.toMutableList().also { it.removeAt(index) } else points
}
