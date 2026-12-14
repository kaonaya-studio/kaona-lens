package com.lucasmoreau.kaona.render.eraser

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import java.util.stream.IntStream
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * What erasing a stroke leaves, or one piece of a long stroke: the fill,
 * opaque where the stroke was, fading to nothing just outside it, transparent
 * everywhere else. In the photograph's own pixels: [bitmap] (ARGB_8888, the
 * feathered mask in its alpha) goes at [left], [top] from the photograph's
 * top-left corner, as it is, with no scaling.
 */
class ErasePatch(val bitmap: Bitmap, val left: Int, val top: Int) {
    val right: Int get() = left + bitmap.width
    val bottom: Int get() = top + bitmap.height

    /**
     * Lays the patch over a canvas whose coordinates are the photograph's
     * pixels - scaled for a preview, with a filtering [paint].
     */
    fun draw(canvas: Canvas, paint: Paint? = null) =
        canvas.drawBitmap(bitmap, left.toFloat(), top.toFloat(), paint)
}

/**
 * Takes things out of a photograph: the area a stroke covers is replaced with
 * texture from around it, as Clean Up does in Photos.
 *
 * Each stroke is filled on its own, over the photograph as the strokes before
 * it left it. The work is done on a crop around the stroke, at most
 * [WORKING_SIDE] pixels across, and the result comes back as patches to lay
 * over the photograph - opaque where the stroke was, fading to nothing just
 * outside it, transparent everywhere else.
 *
 * How the editor uses it - PhotoEditor.swift's `erase`, `erasePatches`,
 * `syncErase()` and `editedSource`:
 *
 * - The edit holds the strokes in the order they were drawn, `erase:
 *   List<EraseStroke>`, saved with the rest of the edit as `"erase": [...]` of
 *   [EraseStroke.toJson], left out when there are none.
 * - Beside them, what each stroke left: a list of (stroke, patches), patches
 *   empty when the stroke could not be filled. Whenever the strokes change,
 *   keep the longest run of it, from the start, whose strokes still equal
 *   `erase`'s, and drop the rest (undo, clear all - recycle their bitmaps once
 *   nothing draws them). Then, if nothing is being filled and a stroke still
 *   lacks its patches, fill the next one, i = list size:
 *   `patch(erase[i], source, earlier = the patches of strokes 0 until i, in order)`.
 * - That call blocks for a second or more and uses every core: run it on a
 *   background thread (Dispatchers.Default), one stroke at a time - each is
 *   filled over the result of the ones before, as the iPhone's serial
 *   eraseQueue does. Back on the main thread, keep the result only if the list
 *   still has i entries and erase[i] is still that stroke (an undo may have
 *   come meanwhile), then look again for the next stroke.
 * - [Result.Failed] still takes its place in the list, with no patches.
 *   [Failure.TOO_LARGE]: "Too large to erase - try a smaller area."; [Failure.EMPTY]:
 *   "Nothing to erase there." - said only for a stroke just drawn, never for
 *   one reopened with an edit.
 * - What the crop, the grade and the save start from is the source with every
 *   patch drawn over it in order ([laidOver], or [ErasePatch.draw] on a preview
 *   canvas scaled to the photograph's pixels). Saving waits until every stroke
 *   has been through. Patches are in the pixels of the bitmap they were made
 *   on: a copy of another size takes them scaled by the ratio of the sizes.
 * - `source` is always the same upright, full-size photograph: the strokes are
 *   in fractions of it, before the crop and the turns, and the patches in its
 *   pixels. A bitmap that already has the earlier patches drawn in, with
 *   `earlier` left empty, does as well, for the memory of a full copy - though
 *   not to the bit: the soft edges round a little differently, which can send
 *   the matching elsewhere. Pick one way and keep to it, so that an edit
 *   reopened is filled as it was.
 */
object ObjectEraser {
    /**
     * The longest side the filling is done at. A larger crop is filled at this
     * size and scaled up: what replaces an object is texture rather than detail,
     * and the time grows with the square of the side.
     */
    const val WORKING_SIDE = 1280

    enum class Failure { EMPTY, TOO_LARGE }

    /** A stroke's patches, in the order they are laid, or why there are none. */
    sealed interface Result {
        /**
         * One patch for most strokes; one per piece for a long one, each filled
         * over the ones before it, as the iPhone composites them into one image.
         */
        class Success(val patches: List<ErasePatch>) : Result
        class Failed(val failure: Failure) : Result
    }

    /** Rows of the crop rendered together. */
    private const val CHUNK = 16

    /** Pixels of a patch written at a time. */
    private const val STRIP_PIXELS = 1 shl 20

    /**
     * The patches that erase [stroke] from [source], in [source]'s pixels, to be
     * drawn over it in order. [earlier] are the patches already laid over
     * [source] - those of the strokes before this one, in order - and the
     * stroke is filled over the photograph as they leave it.
     *
     * Blocking and CPU-heavy: never on the main thread. [source] is only read,
     * and must not change meanwhile; a hardware bitmap is copied first.
     */
    fun patch(stroke: EraseStroke, source: Bitmap, earlier: List<ErasePatch> = emptyList()): Result {
        if (stroke.points.isEmpty() || source.width <= 16 || source.height <= 16) {
            return Result.Failed(Failure.EMPTY)
        }
        // Read row by row, which a hardware bitmap does not allow.
        val readable = if (source.config == Bitmap.Config.HARDWARE) {
            source.copy(Bitmap.Config.ARGB_8888, false)
        } else {
            source
        }
        try {
            return erase(stroke, readable, earlier)
        } finally {
            if (readable !== source) readable.recycle()
        }
    }

    /**
     * The photograph with the patches laid over it in order - what the iPhone
     * calls the edited source. A new, mutable copy; [source] is left alone.
     */
    fun laidOver(source: Bitmap, patches: List<ErasePatch>): Bitmap {
        val copy = source.copy(Bitmap.Config.ARGB_8888, true)
        val canvas = Canvas(copy)
        for (patch in patches) patch.draw(canvas)
        return copy
    }

    private fun erase(stroke: EraseStroke, source: Bitmap, earlier: List<ErasePatch>): Result {
        val extentWidth = source.width.toDouble()
        val extentHeight = source.height.toDouble()

        // The stroke in the photograph's pixels, Core Image's way up - y from the
        // bottom - so that every rectangle below rounds as it does on the iPhone.
        // Rows turn over only where pixels are read and written.
        val radius = max(1.0, stroke.radius * max(extentWidth, extentHeight))
        val path = DoubleArray(stroke.points.size * 2)
        stroke.points.forEachIndexed { i, point ->
            path[i * 2] = point.x * extentWidth
            path[i * 2 + 1] = extentHeight - point.y * extentHeight
        }
        // A margin beyond the brush, so the object's edge and its soft fringe go
        // with it - the brush is rarely laid exactly on the outline.
        val reach = radius * 1.15 + 3

        // Too much of the picture leaves too little to fill it from.
        var area = PI * reach * reach
        for (i in 1 until path.size / 2) {
            area += hypot(path[i * 2] - path[i * 2 - 2], path[i * 2 + 1] - path[i * 2 - 1]) * 2 * reach
        }
        if (stroke.closed) area += abs(enclosedArea(path))
        if (!(area < extentWidth * extentHeight * 0.4)) return Result.Failed(Failure.TOO_LARGE)

        // A long stroke - along a cable, a wire, a fence - is filled a piece at a
        // time, each from its own surroundings. In one go, the crop would be the
        // whole photograph, scaled down to fit the working size: a thin line
        // across a 48-megapixel frame would be filled at a sixth of its
        // resolution and come back as a soft stripe.
        val pieces = if (stroke.closed) listOf(path) else split(path, reach, max(900.0, reach * 3))
        val laid = ArrayList<ErasePatch>(earlier)
        val made = ArrayList<ErasePatch>()
        for (piece in pieces) {
            val patch = fill(piece, reach, radius, stroke.closed, source, laid) ?: continue
            laid.add(patch)
            made.add(patch)
        }
        return if (made.isEmpty()) Result.Failed(Failure.EMPTY) else Result.Success(made)
    }

    /** One piece of a stroke, filled; null when there is nothing to fill there. */
    private fun fill(path: DoubleArray, reach: Double, radius: Double, closed: Boolean,
                     source: Bitmap, laid: List<ErasePatch>): ErasePatch? {
        val extentWidth = source.width.toDouble()
        val extentHeight = source.height.toDouble()
        val count = path.size / 2
        var minX = Double.POSITIVE_INFINITY
        var minY = Double.POSITIVE_INFINITY
        var maxX = Double.NEGATIVE_INFINITY
        var maxY = Double.NEGATIVE_INFINITY
        for (i in 0 until count) {
            minX = min(minX, path[i * 2])
            maxX = max(maxX, path[i * 2])
            minY = min(minY, path[i * 2 + 1])
            maxY = max(maxY, path[i * 2 + 1])
        }
        // What the brush covered, within the photograph.
        val coveredMinX = max(minX - reach, 0.0)
        val coveredMinY = max(minY - reach, 0.0)
        val coveredWidth = min(maxX + reach, extentWidth) - coveredMinX
        val coveredHeight = min(maxY + reach, extentHeight) - coveredMinY
        if (!(coveredWidth >= 1.0 && coveredHeight >= 1.0)) return null

        // The crop the texture comes from: the piece and a margin around it,
        // wide enough to find its like in, near enough to stay relevant. Whole
        // pixels, rounded outwards.
        val margin = maxOf(96.0, reach * 2, max(coveredWidth, coveredHeight) * 0.5)
        val regionX = floor(max(coveredMinX - margin, 0.0))
        val regionY = floor(max(coveredMinY - margin, 0.0))
        val regionWidth = ceil(min(coveredMinX + coveredWidth + margin, extentWidth)) - regionX
        val regionHeight = ceil(min(coveredMinY + coveredHeight + margin, extentHeight)) - regionY
        val scale = min(1.0, WORKING_SIDE / max(regionWidth, regionHeight))
        val width = max(16, ceil(regionWidth * scale).toInt())
        val height = max(16, ceil(regionHeight * scale).toInt())

        // The crop, rendered, its first row the top of the picture.
        val rgb = render(Layers(source, laid), regionX.toInt(), regionY.toInt(),
            (regionX + regionWidth).toInt(), (regionY + regionHeight).toInt(), scale, width, height)

        // The hole, drawn at the same size.
        val local = DoubleArray(path.size)
        for (i in 0 until count) {
            local[i * 2] = (path[i * 2] - regionX) * scale
            local[i * 2 + 1] = (path[i * 2 + 1] - regionY) * scale
        }
        val hole = mask(local, max(reach * scale, 3 + radius * scale), closed, width, height)
        if (hole.all { it.toInt() == 0 }) return null

        Inpainter.fill(rgb, hole, width, height)

        // How much of the fill shows: all of it inside the hole, easing to none at
        // its edge over a couple of pixels - inside the margin, so the object
        // itself is covered completely.
        val alpha = feather(hole, width, height)
        var top = height
        var bottom = -1
        var left = width
        var right = -1
        for (y in 0 until height) {
            for (x in 0 until width) {
                if (alpha[y * width + x] > 0f) {
                    top = min(top, y)
                    bottom = max(bottom, y)
                    left = min(left, x)
                    right = max(right, x)
                }
            }
        }
        if (bottom < top || right < left) return null
        top = max(0, top - 1)
        left = max(0, left - 1)
        bottom = min(height - 1, bottom + 1)
        right = min(width - 1, right + 1)
        return place(rgb, alpha, width, height, left, top, right, bottom, regionX, regionY, scale,
            source.width, source.height)
    }

    // The crop

    /**
     * The photograph as the next fill sees it: the bitmap with the patches
     * already made laid over it, in order. Read a row at a time, by any number
     * of threads at once.
     */
    private class Layers(val source: Bitmap, val patches: List<ErasePatch>) {
        val width = source.width
        val height = source.height

        /**
         * Pixels [from] until [to] of row [y], counted from the top, into [line]
         * as r, g, b floats; [scratch] holds at least `to - from` ints.
         */
        fun readRow(y: Int, from: Int, to: Int, line: FloatArray, scratch: IntArray) {
            val n = to - from
            source.getPixels(scratch, 0, n, from, y, n, 1)
            for (i in 0 until n) {
                val p = scratch[i]
                line[i * 3] = UNIT[(p shr 16) and 0xFF]
                line[i * 3 + 1] = UNIT[(p shr 8) and 0xFF]
                line[i * 3 + 2] = UNIT[p and 0xFF]
            }
            for (index in patches.indices) {
                val patch = patches[index]
                if (y < patch.top || y >= patch.bottom) continue
                val a0 = max(from, patch.left)
                val a1 = min(to, patch.right)
                if (a0 >= a1) continue
                // Unpremultiplied, as getPixels gives them: laid over with their alpha.
                patch.bitmap.getPixels(scratch, 0, a1 - a0, a0 - patch.left, y - patch.top, a1 - a0, 1)
                for (k in 0 until a1 - a0) {
                    val p = scratch[k]
                    val a = UNIT[p ushr 24]
                    if (a == 0f) continue
                    val o = (a0 - from + k) * 3
                    line[o] = UNIT[(p shr 16) and 0xFF] * a + line[o] * (1f - a)
                    line[o + 1] = UNIT[(p shr 8) and 0xFF] * a + line[o + 1] * (1f - a)
                    line[o + 2] = UNIT[p and 0xFF] * a + line[o + 2] * (1f - a)
                }
            }
        }
    }

    /**
     * The crop the filling works on: the photograph over the region
     * [x0, x1) x [y0, y1) - y from the bottom - scaled by [scale] to
     * [width] x [height], r, g, b, first row at the top. Anchored at the
     * region's bottom-left corner, as Core Image renders it on the iPhone; past
     * the photograph's edge, its edge pixels go on.
     */
    private fun render(photo: Layers, x0: Int, y0: Int, x1: Int, y1: Int, scale: Double,
                       width: Int, height: Int): FloatArray {
        val out = FloatArray(width * height * 3)
        val sourceWidth = photo.width
        val sourceHeight = photo.height
        val chunks = (height + CHUNK - 1) / CHUNK
        if (scale >= 1.0) {
            // Pixel for pixel: row r of the crop is row y0 + height - 1 - r from
            // the bottom of the photograph.
            val from = max(0, x0)
            val to = min(sourceWidth, x0 + width)
            inParallel(chunks) { chunk ->
                val line = FloatArray((to - from) * 3)
                val scratch = IntArray(to - from)
                for (r in chunk * CHUNK until min(height, (chunk + 1) * CHUNK)) {
                    val y = (sourceHeight - y0 - height + r).coerceIn(0, sourceHeight - 1)
                    photo.readRow(y, from, to, line, scratch)
                    for (i in 0 until width) {
                        val k = ((x0 + i).coerceIn(from, to - 1) - from) * 3
                        val o = (r * width + i) * 3
                        out[o] = line[k]
                        out[o + 1] = line[k + 1]
                        out[o + 2] = line[k + 2]
                    }
                }
            }
            return out
        }

        // Smaller: a Lanczos filter stretched to the scale, as Core Image's
        // CILanczosScaleTransform, over the region and 8 pixels around it.
        val fromX = max(0, x0 - 8)
        val toX = min(sourceWidth, x1 + 8)
        val fromY = max(0, sourceHeight - y1 - 8)
        val toY = min(sourceHeight, sourceHeight - y0 + 8)
        // Where each sample of the crop falls in the photograph, rows counted from the top.
        val columns = taps(DoubleArray(width) { i -> x0 + (i + 0.5) / scale }, scale, fromX, toX)
        val rows = taps(DoubleArray(height) { r -> sourceHeight - (y0 + (height - r - 0.5) / scale) },
            scale, fromY, toY)
        val stride = width * 3
        inParallel(chunks) { chunk ->
            val r0 = chunk * CHUNK
            val r1 = min(height, r0 + CHUNK)
            var first = Int.MAX_VALUE
            var last = Int.MIN_VALUE
            for (t in rows.start[r0] until rows.start[r1]) {
                first = min(first, rows.index[t])
                last = max(last, rows.index[t])
            }
            // Across first: each photograph row this chunk needs, at the crop's width.
            val line = FloatArray((toX - fromX) * 3)
            val scratch = IntArray(toX - fromX)
            val across = FloatArray((last - first + 1) * stride)
            for (y in first..last) {
                photo.readRow(y, fromX, toX, line, scratch)
                val o = (y - first) * stride
                for (i in 0 until width) {
                    var red = 0f
                    var green = 0f
                    var blue = 0f
                    for (t in columns.start[i] until columns.start[i + 1]) {
                        val weight = columns.weight[t]
                        val k = (columns.index[t] - fromX) * 3
                        red += line[k] * weight
                        green += line[k + 1] * weight
                        blue += line[k + 2] * weight
                    }
                    across[o + i * 3] = red
                    across[o + i * 3 + 1] = green
                    across[o + i * 3 + 2] = blue
                }
            }
            // Then down.
            for (r in r0 until r1) {
                val o = r * stride
                for (t in rows.start[r] until rows.start[r + 1]) {
                    val weight = rows.weight[t]
                    val a = (rows.index[t] - first) * stride
                    for (k in 0 until stride) out[o + k] += across[a + k] * weight
                }
            }
        }
        return out
    }

    /** For each sample, which pixels it is made of and how much of each. */
    private class Taps(val start: IntArray, val index: IntArray, val weight: FloatArray)

    /**
     * A Lanczos-3 filter stretched to [scale] (below 1), for samples centred at
     * [centres] (pixel k's centre is k + 0.5), from pixels [from] until [to] -
     * those beyond taken from the nearest edge.
     */
    private fun taps(centres: DoubleArray, scale: Double, from: Int, to: Int): Taps {
        val support = 3 / scale
        val most = ceil(support * 2).toInt() + 2
        val start = IntArray(centres.size + 1)
        val index = IntArray(centres.size * most)
        val weight = FloatArray(centres.size * most)
        val raw = DoubleArray(most)
        var n = 0
        for (s in centres.indices) {
            val c = centres[s] - 0.5
            val first = floor(c - support).toInt() + 1
            val last = ceil(c + support).toInt() - 1
            var sum = 0.0
            for (k in first..last) {
                val value = lanczos((k - c) * scale)
                raw[k - first] = value
                sum += value
            }
            for (k in first..last) {
                index[n] = k.coerceIn(from, to - 1)
                weight[n] = (raw[k - first] / sum).toFloat()
                n++
            }
            start[s + 1] = n
        }
        return Taps(start, index, weight)
    }

    private fun lanczos(x: Double): Double {
        if (x == 0.0) return 1.0
        if (x <= -3.0 || x >= 3.0) return 0.0
        val px = PI * x
        return 3 * sin(px) * sin(px / 3) / (px * px)
    }

    // The patch

    /**
     * The crop's [left, right] x [top, bottom] as a patch over the photograph,
     * back at the photograph's resolution. The patch's bottom row is `bottom`
     * rows down the crop, and the crop sits at the region in the photograph;
     * scaled up, it is sampled bilinearly in premultiplied colour, as Core Image
     * samples the iPhone's patch.
     */
    private fun place(rgb: FloatArray, alpha: FloatArray, width: Int, height: Int,
                      left: Int, top: Int, right: Int, bottom: Int,
                      regionX: Double, regionY: Double, scale: Double,
                      sourceWidth: Int, sourceHeight: Int): ErasePatch? {
        // Where it lands, y up, then in the bitmap's rows and within the photograph.
        val minX = regionX + left / scale
        val maxX = regionX + (right + 1) / scale
        val minY = regionY + (height - 1 - bottom) / scale
        val maxY = regionY + (height - top) / scale
        val x0 = max(0, floor(minX).toInt())
        val x1 = min(sourceWidth, ceil(maxX).toInt())
        val y0 = max(0, floor(sourceHeight - maxY).toInt())
        val y1 = min(sourceHeight, ceil(sourceHeight - minY).toInt())
        if (x0 >= x1 || y0 >= y1) return null
        val patchWidth = x1 - x0
        val patchHeight = y1 - y0

        // For each column and row of the patch, the two crop pixels around its
        // centre and how far between them; at scale 1, exactly one.
        val column0 = IntArray(patchWidth)
        val column1 = IntArray(patchWidth)
        val columnAt = FloatArray(patchWidth)
        for (i in 0 until patchWidth) {
            val u = ((x0 + i + 0.5 - regionX) * scale - 0.5).coerceIn(0.0, (width - 1).toDouble())
            val c = u.toInt()
            column0[i] = c
            column1[i] = min(c + 1, width - 1)
            columnAt[i] = (u - c).toFloat()
        }
        val row0 = IntArray(patchHeight)
        val row1 = IntArray(patchHeight)
        val rowAt = FloatArray(patchHeight)
        for (j in 0 until patchHeight) {
            // The centre, y up, in the crop's rows from the bottom; then from the top.
            val up = (sourceHeight - (y0 + j) - 0.5 - regionY) * scale - 0.5
            val v = (height - 1 - up).coerceIn(0.0, (height - 1).toDouble())
            val r = v.toInt()
            row0[j] = r
            row1[j] = min(r + 1, height - 1)
            rowAt[j] = (v - r).toFloat()
        }

        val bitmap = Bitmap.createBitmap(patchWidth, patchHeight, Bitmap.Config.ARGB_8888)
        val stripRows = max(1, min(patchHeight, STRIP_PIXELS / patchWidth))
        val pixels = IntArray(stripRows * patchWidth)
        var strip = 0
        while (strip < patchHeight) {
            val rows = min(stripRows, patchHeight - strip)
            val first = strip
            inParallel(rows) { k ->
                val j = first + k
                val fy = rowAt[j]
                val above = row0[j] * width
                val below = row1[j] * width
                val o = k * patchWidth
                for (i in 0 until patchWidth) {
                    pixels[o + i] = sample(rgb, alpha, above + column0[i], above + column1[i],
                        below + column0[i], below + column1[i], columnAt[i], fy)
                }
            }
            bitmap.setPixels(pixels, 0, patchWidth, 0, strip, patchWidth, rows)
            strip += rows
        }
        return ErasePatch(bitmap, x0, y0)
    }

    /**
     * Four crop pixels mixed bilinearly in premultiplied colour, as an
     * unpremultiplied ARGB colour for setPixels.
     */
    private fun sample(rgb: FloatArray, alpha: FloatArray, p00: Int, p01: Int, p10: Int, p11: Int,
                       fx: Float, fy: Float): Int {
        val a00 = alpha[p00] * (1f - fx) * (1f - fy)
        val a01 = alpha[p01] * fx * (1f - fy)
        val a10 = alpha[p10] * (1f - fx) * fy
        val a11 = alpha[p11] * fx * fy
        val a = a00 + a01 + a10 + a11
        val a8 = min(255, (a * 255f + 0.5f).toInt())
        if (a8 <= 0) return 0
        val red = (rgb[p00 * 3] * a00 + rgb[p01 * 3] * a01 + rgb[p10 * 3] * a10 + rgb[p11 * 3] * a11) / a
        val green = (rgb[p00 * 3 + 1] * a00 + rgb[p01 * 3 + 1] * a01 + rgb[p10 * 3 + 1] * a10 +
            rgb[p11 * 3 + 1] * a11) / a
        val blue = (rgb[p00 * 3 + 2] * a00 + rgb[p01 * 3 + 2] * a01 + rgb[p10 * 3 + 2] * a10 +
            rgb[p11 * 3 + 2] * a11) / a
        return (a8 shl 24) or (channel(red) shl 16) or (channel(green) shl 8) or channel(blue)
    }

    private fun channel(value: Float): Int = (value.coerceIn(0f, 1f) * 255f + 0.5f).toInt()

    // The stroke

    /**
     * The path cut into consecutive pieces, none wider or taller than
     * `longest` once the brush is counted. Each piece starts where the last
     * ended, so the line has no gap.
     */
    private fun split(path: DoubleArray, reach: Double, longest: Double): List<DoubleArray> {
        val pieces = ArrayList<DoubleArray>()
        val count = path.size / 2
        // The piece is points start until i, and these its bounds.
        var start = 0
        var minX = Double.POSITIVE_INFINITY
        var minY = Double.POSITIVE_INFINITY
        var maxX = Double.NEGATIVE_INFINITY
        var maxY = Double.NEGATIVE_INFINITY
        for (i in 0 until count) {
            val x = path[i * 2]
            val y = path[i * 2 + 1]
            val grownWidth = max(maxX, x) - min(minX, x)
            val grownHeight = max(maxY, y) - min(minY, y)
            if (i - start > 1 && max(grownWidth, grownHeight) + reach * 2 > longest) {
                pieces.add(path.copyOfRange(start * 2, i * 2))
                start = i - 1
                minX = path[start * 2]
                maxX = minX
                minY = path[start * 2 + 1]
                maxY = minY
            }
            minX = min(minX, x)
            maxX = max(maxX, x)
            minY = min(minY, y)
            maxY = max(maxY, y)
        }
        if (count > start) pieces.add(path.copyOfRange(start * 2, count * 2))
        return pieces
    }

    /** The area inside a loop, by the shoelace formula. */
    private fun enclosedArea(path: DoubleArray): Double {
        val count = path.size / 2
        if (count <= 2) return 0.0
        var sum = 0.0
        for (i in 0 until count) {
            val j = (i + 1) % count
            sum += path[i * 2] * path[j * 2 + 1] - path[j * 2] * path[i * 2 + 1]
        }
        return sum / 2
    }

    /**
     * The hole: the stroke drawn with a round brush, and for a loop the inside
     * of the loop as well. [path] is in the crop's pixels, y up; a pixel is in
     * where its centre is, which is where Core Graphics' antialiased drawing,
     * thresholded at half, puts it on the iPhone.
     */
    private fun mask(path: DoubleArray, radius: Double, closed: Boolean, width: Int, height: Int): ByteArray {
        val pixels = ByteArray(width * height)
        val count = path.size / 2
        if (count == 1) {
            capsule(pixels, width, height, path[0], path[1], path[0], path[1], radius)
        } else {
            // Round caps and round joins: every point within the radius of the line.
            for (k in 0 until count - 1) {
                capsule(pixels, width, height, path[k * 2], path[k * 2 + 1], path[k * 2 + 2], path[k * 2 + 3], radius)
            }
            if (closed) polygon(pixels, width, height, path)
        }
        return pixels
    }

    /** Every pixel whose centre is within [radius] of the segment from a to b. */
    private fun capsule(pixels: ByteArray, width: Int, height: Int,
                        ax: Double, ay: Double, bx: Double, by: Double, radius: Double) {
        // Pixel (x, row) has its centre at (x + 0.5, height - row - 0.5), y up.
        val left = max(0, floor(min(ax, bx) - radius - 0.5).toInt())
        val right = min(width - 1, ceil(max(ax, bx) + radius - 0.5).toInt())
        val firstRow = max(0, floor(height - 0.5 - max(ay, by) - radius).toInt())
        val lastRow = min(height - 1, ceil(height - 0.5 - min(ay, by) + radius).toInt())
        if (left > right || firstRow > lastRow) return
        val dx = bx - ax
        val dy = by - ay
        val length = dx * dx + dy * dy
        val reach = radius * radius
        for (row in firstRow..lastRow) {
            val py = height - row - 0.5
            for (x in left..right) {
                val px = x + 0.5
                val t = if (length > 0.0) (((px - ax) * dx + (py - ay) * dy) / length).coerceIn(0.0, 1.0) else 0.0
                val ex = px - (ax + t * dx)
                val ey = py - (ay + t * dy)
                if (ex * ex + ey * ey <= reach) pixels[row * width + x] = 1
            }
        }
    }

    /** The inside of a loop, filled as Core Graphics fills a path: by the non-zero winding rule. */
    private fun polygon(pixels: ByteArray, width: Int, height: Int, path: DoubleArray) {
        val count = path.size / 2
        val crossings = DoubleArray(count)
        val directions = IntArray(count)
        for (row in 0 until height) {
            val py = height - row - 0.5
            // Where the outline crosses the row's centre line, in order along it,
            // and which way it was going.
            var n = 0
            for (k in 0 until count) {
                val j = if (k + 1 == count) 0 else k + 1
                val ax = path[k * 2]
                val ay = path[k * 2 + 1]
                val bx = path[j * 2]
                val by = path[j * 2 + 1]
                val direction = if (ay <= py && by > py) 1 else if (by <= py && ay > py) -1 else 0
                if (direction == 0) continue
                val x = ax + (py - ay) * (bx - ax) / (by - ay)
                var at = n
                while (at > 0 && crossings[at - 1] > x) {
                    crossings[at] = crossings[at - 1]
                    directions[at] = directions[at - 1]
                    at--
                }
                crossings[at] = x
                directions[at] = direction
                n++
            }
            var winding = 0
            for (c in 0 until n - 1) {
                winding += directions[c]
                if (winding == 0) continue
                // Pixels whose centre lies from this crossing up to the next.
                val from = max(0, ceil(crossings[c] - 0.5).toInt())
                val to = min(width - 1, ceil(crossings[c + 1] - 0.5).toInt() - 1)
                for (x in from..to) pixels[row * width + x] = 1
            }
        }
    }

    /**
     * The hole softened inwards: 1 from a couple of pixels inside its edge, 0 at
     * the edge and beyond.
     */
    private fun feather(hole: ByteArray, width: Int, height: Int): FloatArray {
        val r = 2
        val rows = FloatArray(width * height)
        val prefix = FloatArray(max(width, height) + 1)
        for (y in 0 until height) {
            for (x in 0 until width) prefix[x + 1] = prefix[x] + hole[y * width + x].toInt().toFloat()
            for (x in 0 until width) {
                val lo = max(0, x - r)
                val hi = min(width - 1, x + r)
                rows[y * width + x] = (prefix[hi + 1] - prefix[lo]) / (hi - lo + 1).toFloat()
            }
        }
        val alpha = FloatArray(width * height)
        for (x in 0 until width) {
            for (y in 0 until height) prefix[y + 1] = prefix[y] + rows[y * width + x]
            for (y in 0 until height) {
                val lo = max(0, y - r)
                val hi = min(height - 1, y + r)
                val blurred = (prefix[hi + 1] - prefix[lo]) / (hi - lo + 1).toFloat()
                alpha[y * width + x] = if (hole[y * width + x].toInt() != 0) min(1f, max(0f, blurred * 2 - 1)) else 0f
            }
        }
        return alpha
    }
}

/** 0...255 as 0...1. */
private val UNIT = FloatArray(256) { it / 255f }

/** Runs `body` for 0 until `count`, spread over the cores, and returns when all are done. */
private inline fun inParallel(count: Int, crossinline body: (Int) -> Unit) {
    if (count == 1) {
        body(0)
    } else if (count > 1) {
        IntStream.range(0, count).parallel().forEach { index -> body(index) }
    }
}
