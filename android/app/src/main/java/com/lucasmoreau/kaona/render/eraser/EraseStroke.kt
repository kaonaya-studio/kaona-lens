package com.lucasmoreau.kaona.render.eraser

import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/**
 * One gesture of the eraser: the path a finger took over the photograph and
 * the width of the brush.
 *
 * Kept with the edit in fractions of the photograph rather than in pixels: the
 * same edit is reopened on the full-size original or on a smaller copy of it,
 * and has to land in the same place on both. The fractions are of the upright
 * source before the crop and the turns: the editor takes a touch back through
 * them, as PhotoEditor.swift's sourcePoint() does, rounded to five decimals.
 */
data class EraseStroke(
    /** Along the path, x from the left and y from the top, 0...1. */
    val points: List<Point>,
    /**
     * The brush's radius, as a fraction of the photograph's longer side: on the
     * iPhone, the brush's radius on screen times the framed width over the drawn
     * width, over the source's longer side.
     */
    val radius: Double,
    /** Drawn as a loop around something: what it encloses goes too. */
    val closed: Boolean = false,
) {
    /** A point on the photograph, x from the left and y from the top, 0...1. */
    data class Point(val x: Double, val y: Double)

    /**
     * As the iPhone's Codable writes it, so an edit reads the same on both:
     * `{"points": [[x, y], ...], "radius": r, "closed": false}` - a CGPoint
     * encodes as a two-number array.
     */
    fun toJson(): JSONObject {
        val array = JSONArray()
        for (point in points) array.put(JSONArray().put(point.x).put(point.y))
        return JSONObject()
            .put(KEY_POINTS, array)
            .put(KEY_RADIUS, radius)
            .put(KEY_CLOSED, closed)
    }

    companion object {
        private const val KEY_POINTS = "points"
        private const val KEY_RADIUS = "radius"
        private const val KEY_CLOSED = "closed"

        /**
         * Reads what [toJson], or the iPhone, wrote. Points written as
         * `{"x": .., "y": ..}` are read too, and a missing "closed" is false.
         */
        fun fromJson(json: JSONObject): EraseStroke {
            val array = json.getJSONArray(KEY_POINTS)
            val points = ArrayList<Point>(array.length())
            for (i in 0 until array.length()) {
                val point = when (val item = array.get(i)) {
                    is JSONArray -> Point(item.getDouble(0), item.getDouble(1))
                    is JSONObject -> Point(item.getDouble("x"), item.getDouble("y"))
                    else -> throw JSONException("point $i is neither [x, y] nor {x, y}: $item")
                }
                points.add(point)
            }
            return EraseStroke(points, json.getDouble(KEY_RADIUS), json.optBoolean(KEY_CLOSED, false))
        }
    }
}
