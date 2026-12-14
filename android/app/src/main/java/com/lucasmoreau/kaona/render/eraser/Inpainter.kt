package com.lucasmoreau.kaona.render.eraser

import java.util.stream.IntStream
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min

/**
 * Fills a hole in a picture with texture taken from the rest of it.
 *
 * Exemplar-based inpainting, the method behind "content-aware fill": every
 * small square that reaches into the hole is matched to the most similar square
 * outside it, and the hole is rebuilt from what those matches contain. The
 * matches are found with PatchMatch - a random guess for each square, improved
 * by borrowing good guesses from its neighbours and by searching ever closer
 * around the best one - and the whole thing runs coarse to fine, so the large
 * structure is settled on a small picture and only the detail on the large one.
 *
 * (Barnes, Shechtman, Finkelstein, Goldman, "PatchMatch", 2009; Wexler,
 * Shechtman, Irani, "Space-Time Completion of Video", 2007.)
 *
 * The iPhone's Inpainter.swift step for step - the same levels, rounds, seeds,
 * random numbers, sums in the same order and the same weights - but for three
 * things: the last bits of `exp`, which the two platforms round differently; a
 * guard against weights too small for a float (see [Level.weights]); and the
 * last step, which measures the seam along the hole's edge and spreads it
 * inwards ([Level.matchEdges]) where the iPhone imposed the average light of
 * everything around the hole - a pale, textureless patch in the stroke's shape
 * across any large hole (to be carried over to the iPhone). Plain Kotlin on the
 * CPU, spread over the cores in horizontal bands.
 */
object Inpainter {

    /** Progress, for testing. */
    var report: ((String) -> Unit)? = null

    /** Squares are 7 by 7. */
    private const val RADIUS = 3

    /**
     * The work is split into this many bands, whatever the number of cores, so
     * the result does not depend on the phone it runs on.
     */
    private const val BANDS = 8

    /** 0x9E3779B97F4A7C15, which spreads the random seeds, as a signed Long. */
    private const val GOLDEN = -0x61C8864680B583EBL

    /** 2^-126, java.lang.Float.MIN_NORMAL: below it a float keeps only some of its bits. */
    private const val SMALLEST_NORMAL = 1.17549435e-38f

    /**
     * Fills the hole in place. Deterministic: the same picture and hole always
     * give the same result, so an edit reopened later comes back unchanged.
     * Blocking and CPU-heavy (every core, for a second or more at 1280 pixels):
     * never on the main thread.
     *
     * @param rgb `width * height * 3` floats - r, g, b, gamma-encoded sRGB - row
     *   by row from the top.
     * @param hole `width * height` bytes, non-zero where the picture is replaced.
     */
    fun fill(rgb: FloatArray, hole: ByteArray, width: Int, height: Int) {
        if (width <= 2 * RADIUS + 2 || height <= 2 * RADIUS + 2) return
        if (rgb.size != width * height * 3 || hole.size != width * height) return
        if (hole.all { it.toInt() == 0 }) return

        // The pyramid, finest first, down to a picture a few dozen pixels across.
        // The finest level works on `rgb` itself, so the fill ends up in place.
        val levels = ArrayList<Level>()
        levels.add(Level(rgb, hole, width, height))
        while (levels.size < 9) {
            val last = levels[levels.size - 1]
            if (min(last.width, last.height) < 80) break
            levels.add(last.halved())
        }
        val coarsest = levels.size - 1
        // The smallest hole starts as its edges, smeared inwards.
        levels[coarsest].fillFromEdges()

        var matches: IntArray? = null
        for (index in coarsest downTo 0) {
            val level = levels[index]
            if (index < coarsest) {
                level.seedHole(levels[index + 1])
                val coarse = matches
                if (coarse != null) {
                    // The matches carried up, and the hole rebuilt from this
                    // level's own pixels along them - real texture to start from.
                    // Started from the smaller level's pixels scaled up instead,
                    // the hole is a blur, and a blur matches best with the
                    // smoothest parts of the picture: what came back was a pale,
                    // grainless stripe across the wood it was meant to continue.
                    val carried = upsample(coarse, levels[index + 1], level)
                    level.vote(evaluate(level, carried))
                    matches = carried
                }
            }
            // Many rounds where they are cheap, few at full size.
            val rounds = if (index == coarsest) 8 else if (index == 0) 3 else 5
            for (round in 0 until rounds) {
                val field = match(level, matches, (index * 977 + round * 31 + 1).toLong()) ?: break
                matches = field.match
                level.vote(field)

                val listener = report
                if (listener != null) {
                    var sum = 0f
                    var finite = 0
                    for (distance in field.distance) {
                        if (distance.isFinite()) {
                            sum += distance
                            finite++
                        }
                    }
                    val mean = sum / max(finite, 1).toFloat()
                    listener("level $index ${level.width}x${level.height} round $round: " +
                        "${level.targets.size} targets, ${level.sources.size} sources, mean difference $mean")
                }
            }
        }
        levels[0].matchEdges()
    }

    // Levels

    private class Level(val rgb: FloatArray, val hole: ByteArray, val width: Int, val height: Int) {
        /** Pixels whose square reaches into the hole - the ones that need a match - in reading order. */
        val targets: IntArray
        /** For each pixel, its place in [targets], or -1. */
        val position: IntArray
        /** Centres whose whole square is clear of the hole and inside the frame: where matches may come from. */
        val isSource: BooleanArray
        val sources: IntArray
        /**
         * For each target, the share of its square outside the hole. A square
         * that is mostly picture was matched on what is really there; one that
         * is all hole, only on the current guess.
         */
        val known: FloatArray

        init {
            val r = Inpainter.RADIUS
            val grown = Inpainter.dilate(hole, width, height, r)
            // Counted first, then filled: primitive arrays rather than growing lists.
            var targetCount = 0
            var sourceCount = 0
            for (y in 0 until height) {
                for (x in 0 until width) {
                    if (grown[y * width + x].toInt() != 0) {
                        targetCount++
                    } else if (x >= r && y >= r && x < width - r && y < height - r) {
                        sourceCount++
                    }
                }
            }
            targets = IntArray(targetCount)
            sources = IntArray(sourceCount)
            position = IntArray(width * height)
            position.fill(-1)
            isSource = BooleanArray(width * height)
            var t = 0
            var s = 0
            for (y in 0 until height) {
                for (x in 0 until width) {
                    val i = y * width + x
                    if (grown[i].toInt() != 0) {
                        position[i] = t
                        targets[t] = i
                        t++
                    } else if (x >= r && y >= r && x < width - r && y < height - r) {
                        isSource[i] = true
                        sources[s] = i
                        s++
                    }
                }
            }
            known = FloatArray(targetCount)
            for (k in 0 until targetCount) {
                val pixel = targets[k]
                val x = pixel % width
                val y = pixel / width
                var inside = 0
                var outside = 0
                for (ny in max(0, y - r)..min(height - 1, y + r)) {
                    for (nx in max(0, x - r)..min(width - 1, x + r)) {
                        if (hole[ny * width + nx].toInt() != 0) inside++ else outside++
                    }
                }
                known[k] = outside.toFloat() / max(1, inside + outside).toFloat()
            }
        }

        /**
         * Half the size: the known pixels averaged, and the hole wherever any of
         * the four below was hole, so no part of it slips through a level.
         */
        fun halved(): Level {
            val w = width / 2
            val h = height / 2
            val small = FloatArray(w * h * 3)
            val smallHole = ByteArray(w * h)
            for (y in 0 until h) {
                for (x in 0 until w) {
                    var r = 0f
                    var g = 0f
                    var b = 0f
                    var count = 0f
                    var any: Byte = 0
                    for (dy in 0..1) {
                        for (dx in 0..1) {
                            val i = (y * 2 + dy) * width + x * 2 + dx
                            if (hole[i].toInt() != 0) {
                                any = 1
                            } else {
                                r += rgb[i * 3]
                                g += rgb[i * 3 + 1]
                                b += rgb[i * 3 + 2]
                                count += 1f
                            }
                        }
                    }
                    val o = (y * w + x) * 3
                    if (count > 0f) {
                        small[o] = r / count
                        small[o + 1] = g / count
                        small[o + 2] = b / count
                    }
                    smallHole[y * w + x] = any
                }
            }
            return Level(small, smallHole, w, h)
        }

        /**
         * Fills the hole ring by ring from its edge, each pixel the average of
         * the known ones around it: a rough start that the matching then refines.
         */
        fun fillFromEdges() {
            val known = BooleanArray(width * height)
            var unknown = 0
            for (i in 0 until width * height) {
                known[i] = hole[i].toInt() == 0
                if (!known[i]) unknown++
            }
            // A ring never holds more than the hole: room for every update at once.
            val updated = IntArray(unknown)
            val values = FloatArray(unknown * 3)
            while (true) {
                var count = 0
                for (y in 0 until height) {
                    for (x in 0 until width) {
                        if (known[y * width + x]) continue
                        var r = 0f
                        var g = 0f
                        var b = 0f
                        var n = 0f
                        for (ny in max(0, y - 1)..min(height - 1, y + 1)) {
                            for (nx in max(0, x - 1)..min(width - 1, x + 1)) {
                                val i = ny * width + nx
                                if (!known[i]) continue
                                r += rgb[i * 3]
                                g += rgb[i * 3 + 1]
                                b += rgb[i * 3 + 2]
                                n += 1f
                            }
                        }
                        if (n > 0f) {
                            updated[count] = y * width + x
                            values[count * 3] = r / n
                            values[count * 3 + 1] = g / n
                            values[count * 3 + 2] = b / n
                            count++
                        }
                    }
                }
                if (count == 0) break
                for (k in 0 until count) {
                    val i = updated[k]
                    rgb[i * 3] = values[k * 3]
                    rgb[i * 3 + 1] = values[k * 3 + 1]
                    rgb[i * 3 + 2] = values[k * 3 + 2]
                    known[i] = true
                }
            }
        }

        /** The hole's starting values, scaled up from the level below, which is already filled. */
        fun seedHole(coarser: Level) {
            val cw = coarser.width
            val ch = coarser.height
            val c = coarser.rgb
            val sx = cw.toFloat() / width.toFloat()
            val sy = ch.toFloat() / height.toFloat()
            for (y in 0 until height) {
                for (x in 0 until width) {
                    if (hole[y * width + x].toInt() == 0) continue
                    val fx = max(0f, (x.toFloat() + 0.5f) * sx - 0.5f)
                    val fy = max(0f, (y.toFloat() + 0.5f) * sy - 0.5f)
                    val x0 = min(cw - 1, fx.toInt())
                    val y0 = min(ch - 1, fy.toInt())
                    val x1 = min(cw - 1, x0 + 1)
                    val y1 = min(ch - 1, y0 + 1)
                    val ax = min(1f, fx - x0.toFloat())
                    val ay = min(1f, fy - y0.toFloat())
                    val o = (y * width + x) * 3
                    for (k in 0 until 3) {
                        val a = c[(y0 * cw + x0) * 3 + k]
                        val b = c[(y0 * cw + x1) * 3 + k]
                        val d = c[(y1 * cw + x0) * 3 + k]
                        val e = c[(y1 * cw + x1) * 3 + k]
                        rgb[o + k] = (a + (b - a) * ax) * (1f - ay) + (d + (e - d) * ax) * ay
                    }
                }
            }
        }

        /**
         * Rebuilds the hole from its matches. Each hole pixel is covered by 49
         * squares, and each of those was matched somewhere: the pixel becomes the
         * average of what those 49 matches hold in its place - the closer matches
         * counting for more, and the squares that reach out of the hole for much
         * more, so the picture around the hole carries its texture inwards.
         */
        fun vote(field: Field) {
            val r = Inpainter.RADIUS
            val w = width
            val h = height
            val hole = hole
            val position = position
            val weights = weights(field)
            val match = field.match
            // Written in place: what is read comes only from matches, whose
            // squares never touch the hole.
            val out = rgb
            val bands = Inpainter.BANDS
            inBands(bands) { band ->
                for (y in band * h / bands until (band + 1) * h / bands) {
                    for (x in 0 until w) {
                        if (hole[y * w + x].toInt() == 0) continue
                        var red = 0f
                        var green = 0f
                        var blue = 0f
                        var total = 0f
                        for (dy in -r..r) {
                            val cy = y - dy
                            if (cy < 0 || cy >= h) continue
                            for (dx in -r..r) {
                                val cx = x - dx
                                if (cx < 0 || cx >= w) continue
                                val t = position[cy * w + cx]
                                if (t < 0 || match[t] < 0) continue
                                val s = (match[t] + dy * w + dx) * 3
                                val weight = weights[t]
                                red += out[s] * weight
                                green += out[s + 1] * weight
                                blue += out[s + 2] * weight
                                total += weight
                            }
                        }
                        if (total > 0f) {
                            val i = (y * w + x) * 3
                            out[i] = red / total
                            out[i + 1] = green / total
                            out[i + 2] = blue / total
                        }
                    }
                }
            }
        }

        /**
         * What each target's match counts for in a vote: more the closer it
         * is, and much more the more of its square is real picture.
         */
        fun weights(field: Field): FloatArray {
            val distance = field.distance
            var finiteCount = 0
            for (d in distance) if (d.isFinite()) finiteCount++
            val finite = FloatArray(finiteCount)
            var k = 0
            for (d in distance) if (d.isFinite()) finite[k++] = d
            // The median, as the sorted array's middle: selected rather than sorted, the same value.
            val typical = max(if (finite.isEmpty()) 1f else Inpainter.select(finite, finite.size / 2), 1e-6f)
            val weights = FloatArray(distance.size)
            for (t in distance.indices) {
                val d = distance[t]
                val weight = if (d.isFinite()) exp(-d / (2f * typical)) * (0.02f + known[t]) else 0f
                // Not in the Swift: a weight below the smallest normal float is
                // nothing. Once most matches are exact the median is 0, typical
                // is 1e-6, and a poorer match's weight sinks to a subnormal of a
                // bit or two - a pixel voted by such weights alone came out pure
                // red, green or blue (0.54w / w = 1). Flushed, it keeps its last
                // value; any other weight, and so any other result, is unchanged.
                weights[t] = if (weight >= Inpainter.SMALLEST_NORMAL) weight else 0f
            }
            return weights
        }

        /**
         * Takes out the seam a fill can leave: texture copied from elsewhere
         * brings the brightness of elsewhere - a sky a little higher up, a lit
         * patch of sand - and its edge shows as a faint outline of the stroke.
         *
         * The difference is measured only where it shows, along the hole's
         * edge: the picture just outside against the fill just inside, each
         * averaged over a few pixels so the grain does not count. Then it is
         * spread over the hole as smoothly as can be, as a membrane stretched
         * from the edge, and added to the fill. At the edge the fill now meets
         * the picture exactly; inside, it keeps its own texture and shading.
         *
         * Not the average of everything around the hole, which this replaced:
         * across a large hole that average mixed what lay on either side - wet
         * and dry sand, sky and sea - and painted the whole fill one pale,
         * grey, textureless colour with the stroke's shape plain to see.
         */
        fun matchEdges() {
            val w = width
            val h = height
            val n = w * h
            // Hole pixels touching the picture: where the difference is measured.
            val edge = BooleanArray(n)
            var edges = 0
            for (y in 0 until h) {
                for (x in 0 until w) {
                    val i = y * w + x
                    if (hole[i].toInt() == 0) continue
                    var touches = false
                    for (ny in max(0, y - 1)..min(h - 1, y + 1)) {
                        for (nx in max(0, x - 1)..min(w - 1, x + 1)) {
                            if (hole[ny * w + nx].toInt() == 0) touches = true
                        }
                    }
                    if (touches) {
                        edge[i] = true
                        edges++
                    }
                }
            }
            if (edges == 0) return
            val reach = EDGE_REACH
            // Masked local means: picture outside, fill inside, over the same window.
            val outsideWeight = FloatArray(n)
            val insideWeight = FloatArray(n)
            for (i in 0 until n) {
                if (hole[i].toInt() != 0) insideWeight[i] = 1f else outsideWeight[i] = 1f
            }
            Inpainter.boxBlur(outsideWeight, 1, w, h, reach)
            Inpainter.boxBlur(insideWeight, 1, w, h, reach)
            val delta = FloatArray(n * 3)
            val weight = FloatArray(n)
            val plane = FloatArray(n)
            val other = FloatArray(n)
            for (c in 0 until 3) {
                for (i in 0 until n) {
                    val v = rgb[i * 3 + c]
                    if (hole[i].toInt() != 0) {
                        plane[i] = 0f
                        other[i] = v
                    } else {
                        plane[i] = v
                        other[i] = 0f
                    }
                }
                Inpainter.boxBlur(plane, 1, w, h, reach)
                Inpainter.boxBlur(other, 1, w, h, reach)
                for (i in 0 until n) {
                    if (!edge[i]) continue
                    val a = outsideWeight[i]
                    val f = insideWeight[i]
                    if (a < 1e-3f || f < 1e-3f) continue
                    // Bounded: an edge crossing what was not erased - a shadow, a
                    // leg outside the stroke - must not pour its darkness inwards.
                    delta[i * 3 + c] = (plane[i] / a - other[i] / f).coerceIn(-EDGE_LIMIT, EDGE_LIMIT)
                    weight[i] = 1f
                }
            }
            // Spread from the edge over the whole hole, smoothly.
            Inpainter.membrane(delta, weight, hole, w, h)
            for (i in 0 until n) {
                if (hole[i].toInt() == 0) continue
                for (c in 0 until 3) {
                    rgb[i * 3 + c] = (rgb[i * 3 + c] + delta[i * 3 + c]).coerceIn(0f, 1f)
                }
            }
        }
    }

    // Seams

    /** How far either side of the hole's edge its difference is averaged, in pixels. */
    private const val EDGE_REACH = 4

    /** The most an edge correction may change a channel. */
    private const val EDGE_LIMIT = 0.04f

    /**
     * Values known where [weight] is 1 spread smoothly over the hole, by
     * pull-push: averaged down a pyramid of halvings, each level filling its
     * gaps from the one below on the way back up. The result is as smooth as a
     * stretched membrane and costs a few passes over the hole whatever its size.
     * Outside the hole nothing is read or written.
     */
    internal fun membrane(values: FloatArray, weight: FloatArray, hole: ByteArray, width: Int, height: Int) {
        // Pull: halvings, each keeping the weighted average of the four below.
        val sizes = ArrayList<IntArray>()
        val levelValues = ArrayList<FloatArray>()
        val levelWeights = ArrayList<FloatArray>()
        var w = width
        var h = height
        var v = FloatArray(w * h * 3)
        var k = FloatArray(w * h)
        for (i in 0 until w * h) {
            if (hole[i].toInt() == 0 || weight[i] <= 0f) continue
            k[i] = 1f
            v[i * 3] = values[i * 3]
            v[i * 3 + 1] = values[i * 3 + 1]
            v[i * 3 + 2] = values[i * 3 + 2]
        }
        sizes.add(intArrayOf(w, h))
        levelValues.add(v)
        levelWeights.add(k)
        while (w > 1 || h > 1) {
            val sw = (w + 1) / 2
            val sh = (h + 1) / 2
            val sv = FloatArray(sw * sh * 3)
            val sk = FloatArray(sw * sh)
            for (y in 0 until h) {
                for (x in 0 until w) {
                    val i = y * w + x
                    val kk = k[i]
                    if (kk <= 0f) continue
                    val o = (y / 2) * sw + x / 2
                    sk[o] += kk
                    sv[o * 3] += v[i * 3] * kk
                    sv[o * 3 + 1] += v[i * 3 + 1] * kk
                    sv[o * 3 + 2] += v[i * 3 + 2] * kk
                }
            }
            for (o in 0 until sw * sh) {
                val kk = sk[o]
                if (kk <= 0f) continue
                sv[o * 3] /= kk
                sv[o * 3 + 1] /= kk
                sv[o * 3 + 2] /= kk
                // A coarse pixel counts as known once a quarter of it was.
                sk[o] = min(1f, kk)
            }
            w = sw
            h = sh
            v = sv
            k = sk
            sizes.add(intArrayOf(w, h))
            levelValues.add(v)
            levelWeights.add(k)
        }
        // Push: each level's gaps filled from the level below, bilinearly.
        for (level in sizes.size - 2 downTo 0) {
            val (fw, fh) = sizes[level]
            val (cw, ch) = sizes[level + 1]
            val fv = levelValues[level]
            val fk = levelWeights[level]
            val cv = levelValues[level + 1]
            for (y in 0 until fh) {
                for (x in 0 until fw) {
                    val i = y * fw + x
                    val kk = fk[i]
                    if (kk >= 1f) continue
                    val gx = ((x + 0.5f) / 2f - 0.5f).coerceIn(0f, (cw - 1).toFloat())
                    val gy = ((y + 0.5f) / 2f - 0.5f).coerceIn(0f, (ch - 1).toFloat())
                    val x0 = gx.toInt()
                    val y0 = gy.toInt()
                    val x1 = min(cw - 1, x0 + 1)
                    val y1 = min(ch - 1, y0 + 1)
                    val ax = gx - x0
                    val ay = gy - y0
                    for (c in 0 until 3) {
                        val top = cv[(y0 * cw + x0) * 3 + c] * (1 - ax) + cv[(y0 * cw + x1) * 3 + c] * ax
                        val bottom = cv[(y1 * cw + x0) * 3 + c] * (1 - ax) + cv[(y1 * cw + x1) * 3 + c] * ax
                        val coarse = top * (1 - ay) + bottom * ay
                        fv[i * 3 + c] = fv[i * 3 + c] * kk + coarse * (1 - kk)
                    }
                    fk[i] = 1f
                }
            }
        }
        val finest = levelValues[0]
        for (i in 0 until width * height) {
            if (hole[i].toInt() == 0) continue
            values[i * 3] = finest[i * 3]
            values[i * 3 + 1] = finest[i * 3 + 1]
            values[i * 3 + 2] = finest[i * 3 + 2]
        }
    }

    /**
     * A box blur of interleaved channels, in place: a running sum along rows,
     * then along columns. Three in a row come close to a Gaussian.
     *
     * Rows and columns are shared out in bands, and columns are summed a few
     * side by side so each row is read a cache line at a time; every sum still
     * runs in the iPhone's order, so the values are its values.
     */
    internal fun boxBlur(data: FloatArray, channels: Int, width: Int, height: Int, radius: Int) {
        val w = width
        val h = height
        inBands(BANDS) { band ->
            val line = FloatArray((w + 1) * channels)
            for (y in band * h / BANDS until (band + 1) * h / BANDS) {
                val base = y * w * channels
                for (k in 0 until w * channels) line[k + channels] = line[k] + data[base + k]
                for (x in 0 until w) {
                    val lo = max(0, x - radius)
                    val hi = min(w - 1, x + radius)
                    val count = (hi - lo + 1).toFloat()
                    for (c in 0 until channels) {
                        data[base + x * channels + c] =
                            (line[(hi + 1) * channels + c] - line[lo * channels + c]) / count
                    }
                }
            }
        }
        val stripe = max(1, 16 / channels)
        val span = stripe * channels
        inBands(BANDS) { band ->
            val end = (band + 1) * w / BANDS
            // Row y + 1 of `line` holds the sums down to row y, for the stripe's columns.
            val line = FloatArray((h + 1) * span)
            var x0 = band * w / BANDS
            while (x0 < end) {
                val n = min(stripe, end - x0) * channels
                for (y in 0 until h) {
                    val from = (y * w + x0) * channels
                    val at = y * span
                    for (k in 0 until n) line[at + span + k] = line[at + k] + data[from + k]
                }
                for (y in 0 until h) {
                    val lo = max(0, y - radius)
                    val hi = min(h - 1, y + radius)
                    val count = (hi - lo + 1).toFloat()
                    val to = (y * w + x0) * channels
                    for (k in 0 until n) data[to + k] = (line[(hi + 1) * span + k] - line[lo * span + k]) / count
                }
                x0 += stripe
            }
        }
    }

    // Matching

    /** For each target, the centre of its best match, and how different it is. */
    private class Field(val match: IntArray, val distance: FloatArray)

    /**
     * How good the given matches are, as they stand - for rebuilding a level
     * from matches carried up from the one below. A target without one is left
     * out.
     */
    private fun evaluate(level: Level, given: IntArray): Field {
        val w = level.width
        val h = level.height
        val r = RADIUS
        val rgb = level.rgb
        val targets = level.targets
        val n = given.size
        val distance = FloatArray(n)
        distance.fill(Float.POSITIVE_INFINITY)
        inBands(BANDS) { band ->
            for (t in band * n / BANDS until (band + 1) * n / BANDS) {
                if (given[t] < 0) continue
                val p = targets[t]
                val q = given[t]
                val px = p % w
                val py = p / w
                val qx = q % w
                val qy = q / w
                var sum = 0f
                var count = 0f
                for (dy in max(-r, -py)..min(r, h - 1 - py)) {
                    for (dx in max(-r, -px)..min(r, w - 1 - px)) {
                        val a = ((py + dy) * w + px + dx) * 3
                        val b = ((qy + dy) * w + qx + dx) * 3
                        val d0 = rgb[a] - rgb[b]
                        val d1 = rgb[a + 1] - rgb[b + 1]
                        val d2 = rgb[a + 2] - rgb[b + 2]
                        sum += d0 * d0 + d1 * d1 + d2 * d2
                        count += 1f
                    }
                }
                distance[t] = sum / max(count, 1f)
            }
        }
        return Field(given, distance)
    }

    /** One round of PatchMatch over a level. */
    private fun match(level: Level, starting: IntArray?, seed: Long): Field? {
        val n = level.targets.size
        if (n == 0 || level.sources.isEmpty()) return null
        val match = IntArray(n)
        val distance = FloatArray(n)
        distance.fill(Float.POSITIVE_INFINITY)
        val bandCount = if (n < 4096) 1 else BANDS
        inBands(bandCount) { band ->
            // Wrapping, as Swift's &* and &+ on UInt64.
            Search(level, starting, match, distance, band * n / bandCount, (band + 1) * n / bandCount,
                seed * GOLDEN + (band + 1)).run()
        }
        return Field(match, distance)
    }

    /**
     * One band of one round of PatchMatch: its own targets, its own random
     * numbers. A band reads and writes only its own targets' matches, so the
     * bands never wait for each other and the order they run in changes nothing.
     */
    private class Search(
        level: Level,
        private val starting: IntArray?,
        private val m: IntArray,
        private val d: FloatArray,
        private val start: Int,
        private val end: Int,
        seed: Long,
    ) {
        private val rgb = level.rgb
        private val w = level.width
        private val h = level.height
        private val total = level.width * level.height
        private val targets = level.targets
        private val sources = level.sources
        private val isSource = level.isSource
        private val position = level.position
        private val random = Random(seed)

        fun run() {
            val r = Inpainter.RADIUS

            // Where each target starts: where it was, or anywhere.
            for (t in start until end) {
                var q = -1
                if (starting != null && starting[t] >= 0) {
                    val previous = starting[t]
                    if (previous < total && isSource[previous]) q = previous
                }
                if (q < 0) q = sources[random.next(sources.size)]
                m[t] = q
                d[t] = difference(targets[t], q, Float.POSITIVE_INFINITY)
            }

            // Forwards, then backwards.
            for (sweep in 0 until 2) {
                val step = if (sweep == 0) 1 else -1
                var t = if (sweep == 0) start else end - 1
                while (t >= start && t < end) {
                    val p = targets[t]
                    val px = p % w
                    val py = p / w

                    // A neighbour already visited, in this band: its match,
                    // shifted by one, may suit this one.
                    val nx = px - step
                    if (nx >= 0 && nx < w) {
                        val neighbour = position[py * w + nx]
                        if (neighbour >= start && neighbour < end) {
                            val q = m[neighbour]
                            val cx = q % w + step
                            if (cx >= 0 && cx < w) consider(t, q - q % w + cx)
                        }
                    }
                    val ny = py - step
                    if (ny >= 0 && ny < h) {
                        val neighbour = position[ny * w + px]
                        if (neighbour >= start && neighbour < end) {
                            val q = m[neighbour]
                            val cy = q / w + step
                            if (cy >= 0 && cy < h) consider(t, cy * w + q % w)
                        }
                    }

                    // Then a look around the best so far, ever closer.
                    var reach = max(w, h) / 2
                    while (reach >= 1) {
                        val best = m[t]
                        val cx = best % w + random.next(2 * reach + 1) - reach
                        val cy = best / w + random.next(2 * reach + 1) - reach
                        if (cx >= r && cy >= r && cx < w - r && cy < h - r) consider(t, cy * w + cx)
                        reach /= 2
                    }
                    t += step
                }
            }
        }

        private fun consider(t: Int, q: Int) {
            if (q < 0 || q >= total || !isSource[q] || q == m[t]) return
            val candidate = difference(targets[t], q, d[t])
            if (candidate < d[t]) {
                d[t] = candidate
                m[t] = q
            }
        }

        /**
         * Mean squared difference between the square at `p` and the one at `q`,
         * over the part of the first inside the frame; infinity as soon as it
         * cannot beat `limit`.
         */
        private fun difference(p: Int, q: Int, limit: Float): Float {
            val rgb = rgb
            val w = w
            val r = Inpainter.RADIUS
            val px = p % w
            val py = p / w
            val qx = q % w
            val qy = q / w
            val x0 = max(-r, -px)
            val x1 = min(r, w - 1 - px)
            val y0 = max(-r, -py)
            val y1 = min(r, h - 1 - py)
            val count = ((x1 - x0 + 1) * (y1 - y0 + 1)).toFloat()
            val bound = limit * count
            var sum = 0f
            for (dy in y0..y1) {
                var a = ((py + dy) * w + px + x0) * 3
                var b = ((qy + dy) * w + qx + x0) * 3
                var x = x0
                while (x <= x1) {
                    val d0 = rgb[a] - rgb[b]
                    val d1 = rgb[a + 1] - rgb[b + 1]
                    val d2 = rgb[a + 2] - rgb[b + 2]
                    sum += d0 * d0 + d1 * d1 + d2 * d2
                    a += 3
                    b += 3
                    x++
                }
                if (sum >= bound) return Float.POSITIVE_INFINITY
            }
            return sum / count
        }
    }

    /** A level's matches carried up to the level twice its size, as the next one's starting point. */
    private fun upsample(coarse: IntArray, small: Level, large: Level): IntArray {
        val sw = small.width
        val sh = small.height
        val lw = large.width
        val lh = large.height
        val result = IntArray(large.targets.size)
        result.fill(-1)
        for (t in large.targets.indices) {
            val p = large.targets[t]
            val x = p % lw
            val y = p / lw
            val cx = min(sw - 1, x / 2)
            val cy = min(sh - 1, y / 2)
            val ct = small.position[cy * sw + cx]
            if (ct < 0 || ct >= coarse.size) continue
            val q = coarse[ct]
            val qx = (q % sw) * 2 + (x - cx * 2)
            val qy = (q / sw) * 2 + (y - cy * 2)
            if (qx < 0 || qy < 0 || qx >= lw || qy >= lh) continue
            val candidate = qy * lw + qx
            if (large.isSource[candidate]) result[t] = candidate
        }
        return result
    }

    /**
     * The mask grown by `r` pixels in every direction: a running count along
     * rows, then along columns.
     */
    internal fun dilate(mask: ByteArray, width: Int, height: Int, r: Int): ByteArray {
        val rows = ByteArray(width * height)
        val prefix = IntArray(max(width, height) + 1)
        for (y in 0 until height) {
            val base = y * width
            for (x in 0 until width) prefix[x + 1] = prefix[x] + (if (mask[base + x].toInt() != 0) 1 else 0)
            for (x in 0 until width) {
                if (prefix[min(width - 1, x + r) + 1] - prefix[max(0, x - r)] > 0) rows[base + x] = 1
            }
        }
        val grown = ByteArray(width * height)
        for (x in 0 until width) {
            for (y in 0 until height) prefix[y + 1] = prefix[y] + (if (rows[y * width + x].toInt() != 0) 1 else 0)
            for (y in 0 until height) {
                if (prefix[min(height - 1, y + r) + 1] - prefix[max(0, y - r)] > 0) grown[y * width + x] = 1
            }
        }
        return grown
    }

    /**
     * The value a sort would put at `k`, found by partitioning around a median
     * of three until only `k`'s part is left (Hoare's quickselect). Rearranges
     * `values`; even long runs of equal values split down the middle.
     */
    internal fun select(values: FloatArray, k: Int): Float {
        var lo = 0
        var hi = values.size - 1
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (values[mid] < values[lo]) swap(values, lo, mid)
            if (values[hi] < values[lo]) swap(values, lo, hi)
            if (values[hi] < values[mid]) swap(values, mid, hi)
            val pivot = values[mid]
            var i = lo
            var j = hi
            while (i <= j) {
                while (values[i] < pivot) i++
                while (values[j] > pivot) j--
                if (i <= j) {
                    swap(values, i, j)
                    i++
                    j--
                }
            }
            // Now lo..j holds nothing above the pivot, i..hi nothing below,
            // and whatever lies between them is the pivot itself.
            if (k <= j) {
                hi = j
            } else if (k >= i) {
                lo = i
            } else {
                return values[k]
            }
        }
        return values[k]
    }

    private fun swap(values: FloatArray, a: Int, b: Int) {
        val kept = values[a]
        values[a] = values[b]
        values[b] = kept
    }

    /** Small, fast and repeatable: xorshift, as on the iPhone. */
    private class Random(seed: Long) {
        private var state = seed or 1L

        /** 0 until `bound`: the 64-bit state taken as unsigned, modulo `bound`. */
        fun next(bound: Int): Int {
            var s = state
            s = s xor (s shl 13)
            s = s xor (s ushr 7)
            s = s xor (s shl 17)
            state = s
            // An unsigned remainder without java.lang.Long.remainderUnsigned, which
            // older Android versions run through BigInteger: halve, divide, and
            // correct the one step the halving can leave over.
            val divisor = max(bound, 1).toLong()
            val quotient = ((s ushr 1) / divisor) shl 1
            var rest = s - quotient * divisor
            if (rest >= divisor) rest -= divisor
            return rest.toInt()
        }
    }
}

/** Runs `body` for each band, spread over the cores, and returns when all are done. */
private inline fun inBands(count: Int, crossinline body: (Int) -> Unit) {
    if (count == 1) {
        body(0)
    } else {
        IntStream.range(0, count).parallel().forEach { band -> body(band) }
    }
}
