import Foundation

/// Fills a hole in a picture with texture taken from the rest of it.
///
/// Exemplar-based inpainting, the method behind "content-aware fill": every
/// small square that reaches into the hole is matched to the most similar square
/// outside it, and the hole is rebuilt from what those matches contain. The
/// matches are found with PatchMatch - a random guess for each square, improved
/// by borrowing good guesses from its neighbours and by searching ever closer
/// around the best one - and the whole thing runs coarse to fine, so the large
/// structure is settled on a small picture and only the detail on the large one.
///
/// (Barnes, Shechtman, Finkelstein, Goldman, "PatchMatch", 2009; Wexler,
/// Shechtman, Irani, "Space-Time Completion of Video", 2007.)
///
/// Plain Swift on the CPU, spread over the cores in horizontal bands. Given a
/// crop around the hole of a megapixel or two, it takes well under a second.
enum Inpainter {

    /// Fills the hole in place. Deterministic: the same picture and hole always
    /// give the same result, so an edit reopened later comes back unchanged.
    ///
    /// - Parameters:
    ///   - rgb: `width * height * 3` floats, row by row.
    ///   - hole: `width * height` bytes, non-zero where the picture is replaced.
    static func fill(rgb: inout [Float], hole: [UInt8], width: Int, height: Int) {
        guard width > 2 * radius + 2, height > 2 * radius + 2,
              rgb.count == width * height * 3, hole.count == width * height,
              hole.contains(where: { $0 != 0 }) else { return }

        // The pyramid, finest first, down to a picture a few dozen pixels across.
        var levels = [Level(rgb: rgb, hole: hole, width: width, height: height)]
        while let last = levels.last, min(last.width, last.height) >= 80, levels.count < 9 {
            levels.append(last.halved())
        }
        // The smallest hole starts as its edges, smeared inwards.
        levels[levels.count - 1].fillFromEdges()

        var matches: [Int32]?
        for index in stride(from: levels.count - 1, through: 0, by: -1) {
            if index < levels.count - 1 {
                levels[index].seedHole(from: levels[index + 1])
                if let coarse = matches {
                    // The matches carried up, and the hole rebuilt from this
                    // level's own pixels along them - real texture to start from.
                    // Started from the smaller level's pixels scaled up instead,
                    // the hole is a blur, and a blur matches best with the
                    // smoothest parts of the picture: what came back was a pale,
                    // grainless stripe across the wood it was meant to continue.
                    let carried = upsample(coarse, from: levels[index + 1], to: levels[index])
                    levels[index].vote(evaluate(levels[index], carried))
                    matches = carried
                }
            }
            // Many rounds where they are cheap, few at full size.
            let rounds = index == levels.count - 1 ? 8 : (index == 0 ? 3 : 5)
            for round in 0..<rounds {
                guard let field = match(levels[index], starting: matches,
                                        seed: UInt64(index * 977 + round * 31 + 1)) else { break }
                matches = field.match
                levels[index].vote(field)

                if let report {
                    let finite = field.distance.filter { $0.isFinite }
                    let mean = finite.reduce(0, +) / Float(max(finite.count, 1))
                    report("level \(index) \(levels[index].width)x\(levels[index].height) round \(round): "
                           + "\(levels[index].targets.count) targets, \(levels[index].sources.count) sources, "
                           + "mean difference \(mean)")
                }
            }
        }
        levels[0].matchEdges()
        rgb = levels[0].rgb
    }

    /// Progress, for testing.
    static var report: ((String) -> Void)?

    /// Squares are 7 by 7.
    private static let radius = 3
    /// The work is split into this many bands, whatever the number of cores, so
    /// the result does not depend on the phone it runs on.
    private static let bands = 8

    // MARK: - Levels

    private struct Level {
        var rgb: [Float]
        let hole: [UInt8]
        let width: Int
        let height: Int
        /// Pixels whose square reaches into the hole - the ones that need a
        /// match - in reading order.
        let targets: [Int32]
        /// For each pixel, its place in `targets`, or -1.
        let position: [Int32]
        /// Centres whose whole square is clear of the hole and inside the frame:
        /// where matches may come from.
        let isSource: [Bool]
        let sources: [Int32]
        /// For each target, the share of its square outside the hole. A square
        /// that is mostly picture was matched on what is really there; one that
        /// is all hole, only on the current guess.
        let known: [Float]

        init(rgb: [Float], hole: [UInt8], width: Int, height: Int) {
            self.rgb = rgb
            self.hole = hole
            self.width = width
            self.height = height
            let r = Inpainter.radius
            let grown = Inpainter.dilate(hole, width: width, height: height, by: r)
            var targets: [Int32] = []
            var sources: [Int32] = []
            var position = [Int32](repeating: -1, count: width * height)
            var isSource = [Bool](repeating: false, count: width * height)
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * width + x
                    if grown[i] != 0 {
                        position[i] = Int32(targets.count)
                        targets.append(Int32(i))
                    } else if x >= r, y >= r, x < width - r, y < height - r {
                        isSource[i] = true
                        sources.append(Int32(i))
                    }
                }
            }
            self.targets = targets
            self.position = position
            self.isSource = isSource
            self.sources = sources
            var known = [Float](repeating: 0, count: targets.count)
            for (t, pixel) in targets.enumerated() {
                let x = Int(pixel) % width, y = Int(pixel) / width
                var inside = 0, outside = 0
                for ny in max(0, y - r)...min(height - 1, y + r) {
                    for nx in max(0, x - r)...min(width - 1, x + r) {
                        if hole[ny * width + nx] != 0 { inside += 1 } else { outside += 1 }
                    }
                }
                known[t] = Float(outside) / Float(max(1, inside + outside))
            }
            self.known = known
        }

        /// Half the size: the known pixels averaged, and the hole wherever any of
        /// the four below was hole, so no part of it slips through a level.
        func halved() -> Level {
            let w = width / 2, h = height / 2
            var small = [Float](repeating: 0, count: w * h * 3)
            var smallHole = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    var r: Float = 0, g: Float = 0, b: Float = 0, count: Float = 0
                    var any: UInt8 = 0
                    for dy in 0...1 {
                        for dx in 0...1 {
                            let i = (y * 2 + dy) * width + x * 2 + dx
                            if hole[i] != 0 {
                                any = 1
                            } else {
                                r += rgb[i * 3]; g += rgb[i * 3 + 1]; b += rgb[i * 3 + 2]
                                count += 1
                            }
                        }
                    }
                    let o = (y * w + x) * 3
                    if count > 0 { small[o] = r / count; small[o + 1] = g / count; small[o + 2] = b / count }
                    smallHole[y * w + x] = any
                }
            }
            return Level(rgb: small, hole: smallHole, width: w, height: h)
        }

        /// Fills the hole ring by ring from its edge, each pixel the average of
        /// the known ones around it: a rough start that the matching then refines.
        mutating func fillFromEdges() {
            var known = hole.map { $0 == 0 }
            while true {
                var updates: [(Int, Float, Float, Float)] = []
                for y in 0..<height {
                    for x in 0..<width where !known[y * width + x] {
                        var r: Float = 0, g: Float = 0, b: Float = 0, count: Float = 0
                        for ny in max(0, y - 1)...min(height - 1, y + 1) {
                            for nx in max(0, x - 1)...min(width - 1, x + 1) where known[ny * width + nx] {
                                let n = ny * width + nx
                                r += rgb[n * 3]; g += rgb[n * 3 + 1]; b += rgb[n * 3 + 2]
                                count += 1
                            }
                        }
                        if count > 0 { updates.append((y * width + x, r / count, g / count, b / count)) }
                    }
                }
                if updates.isEmpty { break }
                for (i, r, g, b) in updates {
                    rgb[i * 3] = r; rgb[i * 3 + 1] = g; rgb[i * 3 + 2] = b
                    known[i] = true
                }
            }
        }

        /// The hole's starting values, scaled up from the level below, which is
        /// already filled.
        mutating func seedHole(from coarser: Level) {
            let cw = coarser.width, ch = coarser.height
            let sx = Float(cw) / Float(width), sy = Float(ch) / Float(height)
            for y in 0..<height {
                for x in 0..<width where hole[y * width + x] != 0 {
                    let fx = max(0, (Float(x) + 0.5) * sx - 0.5), fy = max(0, (Float(y) + 0.5) * sy - 0.5)
                    let x0 = min(cw - 1, Int(fx)), y0 = min(ch - 1, Int(fy))
                    let x1 = min(cw - 1, x0 + 1), y1 = min(ch - 1, y0 + 1)
                    let ax = min(1, fx - Float(x0)), ay = min(1, fy - Float(y0))
                    let o = (y * width + x) * 3
                    for c in 0..<3 {
                        let a = coarser.rgb[(y0 * cw + x0) * 3 + c], b = coarser.rgb[(y0 * cw + x1) * 3 + c]
                        let d = coarser.rgb[(y1 * cw + x0) * 3 + c], e = coarser.rgb[(y1 * cw + x1) * 3 + c]
                        rgb[o + c] = (a + (b - a) * ax) * (1 - ay) + (d + (e - d) * ax) * ay
                    }
                }
            }
        }

        /// Rebuilds the hole from its matches. Each hole pixel is covered by 49
        /// squares, and each of those was matched somewhere: the pixel becomes the
        /// average of what those 49 matches hold in its place - the closer matches
        /// counting for more, and the squares that reach out of the hole for much
        /// more, so the picture around the hole carries its texture inwards.
        mutating func vote(_ field: Field) {
            let r = Inpainter.radius, w = width, h = height
            let hole = self.hole, position = self.position
            let weights = self.weights(field)
            let match = field.match
            rgb.withUnsafeMutableBufferPointer { pixels in
                hole.withUnsafeBufferPointer { hole in
                    position.withUnsafeBufferPointer { position in
                        match.withUnsafeBufferPointer { match in
                            weights.withUnsafeBufferPointer { weights in
                                // Written in place: what is read comes only from
                                // matches, whose squares never touch the hole.
                                let out = pixels.baseAddress!
                                DispatchQueue.concurrentPerform(iterations: Inpainter.bands) { band in
                                    let y0 = band * h / Inpainter.bands, y1 = (band + 1) * h / Inpainter.bands
                                    for y in y0..<y1 {
                                        for x in 0..<w where hole[y * w + x] != 0 {
                                            var red: Float = 0, green: Float = 0, blue: Float = 0, total: Float = 0
                                            for dy in -r...r {
                                                let cy = y - dy
                                                guard cy >= 0, cy < h else { continue }
                                                for dx in -r...r {
                                                    let cx = x - dx
                                                    guard cx >= 0, cx < w else { continue }
                                                    let t = Int(position[cy * w + cx])
                                                    guard t >= 0, match[t] >= 0 else { continue }
                                                    let s = (Int(match[t]) + dy * w + dx) * 3
                                                    let weight = weights[t]
                                                    red += out[s] * weight
                                                    green += out[s + 1] * weight
                                                    blue += out[s + 2] * weight
                                                    total += weight
                                                }
                                            }
                                            if total > 0 {
                                                let i = (y * w + x) * 3
                                                out[i] = red / total; out[i + 1] = green / total
                                                out[i + 2] = blue / total
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        /// What each target's match counts for in a vote: more the closer it
        /// is, and much more the more of its square is real picture.
        func weights(_ field: Field) -> [Float] {
            var finite = field.distance.filter { $0.isFinite }
            finite.sort()
            let typical = max(finite.isEmpty ? 1 : finite[finite.count / 2], 1e-6)
            return zip(field.distance, known).map { distance, known in
                let weight = distance.isFinite ? exp(-distance / (2 * typical)) * (0.02 + known) : 0
                // A weight below the smallest normal float is nothing. Once most
                // matches are exact the median is 0, typical is 1e-6, and a poorer
                // match's weight sinks to a subnormal of a bit or two - a pixel
                // voted by such weights alone came out pure red, green or blue.
                return weight >= .leastNormalMagnitude ? weight : 0
            }
        }

        /// Takes out the seam a fill can leave: texture copied from elsewhere
        /// brings the brightness of elsewhere - a sky a little higher up, a lit
        /// patch of sand - and its edge shows as a faint outline of the stroke.
        ///
        /// The difference is measured only where it shows, along the hole's
        /// edge: the picture just outside against the fill just inside, each
        /// averaged over a few pixels so the grain does not count. Then it is
        /// spread over the hole as smoothly as can be, as a membrane stretched
        /// from the edge, and added to the fill. At the edge the fill now meets
        /// the picture exactly; inside, it keeps its own texture and shading.
        ///
        /// Not the average of everything around the hole, which this replaced:
        /// across a large hole that average mixed what lay on either side - wet
        /// and dry sand, sky and sea - and painted the whole fill one pale, grey,
        /// textureless colour with the stroke's shape plain to see.
        mutating func matchEdges() {
            let w = width, h = height, n = w * h
            // Hole pixels touching the picture: where the difference is measured.
            var edge = [Bool](repeating: false, count: n)
            var edges = 0
            for y in 0..<h {
                for x in 0..<w where hole[y * w + x] != 0 {
                    var touches = false
                    for ny in max(0, y - 1)...min(h - 1, y + 1) {
                        for nx in max(0, x - 1)...min(w - 1, x + 1) where hole[ny * w + nx] == 0 {
                            touches = true
                        }
                    }
                    if touches {
                        edge[y * w + x] = true
                        edges += 1
                    }
                }
            }
            guard edges > 0 else { return }
            let reach = Inpainter.edgeReach
            // Masked local means: picture outside, fill inside, over the same window.
            var outside = [Float](repeating: 0, count: n * 4)
            var inside = [Float](repeating: 0, count: n * 4)
            for i in 0..<n {
                if hole[i] != 0 {
                    inside[i * 4] = rgb[i * 3]; inside[i * 4 + 1] = rgb[i * 3 + 1]
                    inside[i * 4 + 2] = rgb[i * 3 + 2]; inside[i * 4 + 3] = 1
                } else {
                    outside[i * 4] = rgb[i * 3]; outside[i * 4 + 1] = rgb[i * 3 + 1]
                    outside[i * 4 + 2] = rgb[i * 3 + 2]; outside[i * 4 + 3] = 1
                }
            }
            Inpainter.boxBlur(&outside, channels: 4, width: w, height: h, radius: reach)
            Inpainter.boxBlur(&inside, channels: 4, width: w, height: h, radius: reach)
            var delta = [Float](repeating: 0, count: n * 3)
            var weight = [Float](repeating: 0, count: n)
            for i in 0..<n where edge[i] {
                let a = outside[i * 4 + 3], f = inside[i * 4 + 3]
                guard a >= 1e-3, f >= 1e-3 else { continue }
                for c in 0..<3 {
                    // Bounded: an edge crossing what was not erased - a shadow, a
                    // leg outside the stroke - must not pour its darkness inwards.
                    let d = outside[i * 4 + c] / a - inside[i * 4 + c] / f
                    delta[i * 3 + c] = min(Inpainter.edgeLimit, max(-Inpainter.edgeLimit, d))
                }
                weight[i] = 1
            }
            // Spread from the edge over the whole hole, smoothly.
            Inpainter.membrane(&delta, weight: weight, hole: hole, width: w, height: h)
            for i in 0..<n where hole[i] != 0 {
                for c in 0..<3 {
                    rgb[i * 3 + c] = min(1, max(0, rgb[i * 3 + c] + delta[i * 3 + c]))
                }
            }
        }
    }

    // MARK: - Seams

    /// How far either side of the hole's edge its difference is averaged, in pixels.
    static let edgeReach = 4

    /// The most an edge correction may change a channel.
    static let edgeLimit: Float = 0.04

    /// Values known where `weight` is 1 spread smoothly over the hole, by
    /// pull-push: averaged down a pyramid of halvings, each level filling its
    /// gaps from the one below on the way back up. As smooth as a stretched
    /// membrane, for a few passes over the hole whatever its size. Outside the
    /// hole nothing is read or written.
    static func membrane(_ values: inout [Float], weight: [Float], hole: [UInt8], width: Int, height: Int) {
        var sizes: [(Int, Int)] = []
        var levelValues: [[Float]] = []
        var levelWeights: [[Float]] = []
        var w = width, h = height
        var v = [Float](repeating: 0, count: w * h * 3)
        var k = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) where hole[i] != 0 && weight[i] > 0 {
            k[i] = 1
            v[i * 3] = values[i * 3]; v[i * 3 + 1] = values[i * 3 + 1]; v[i * 3 + 2] = values[i * 3 + 2]
        }
        sizes.append((w, h)); levelValues.append(v); levelWeights.append(k)
        // Pull: halvings, each keeping the weighted average of the four below.
        while w > 1 || h > 1 {
            let sw = (w + 1) / 2, sh = (h + 1) / 2
            var sv = [Float](repeating: 0, count: sw * sh * 3)
            var sk = [Float](repeating: 0, count: sw * sh)
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x, kk = k[i]
                    guard kk > 0 else { continue }
                    let o = (y / 2) * sw + x / 2
                    sk[o] += kk
                    sv[o * 3] += v[i * 3] * kk; sv[o * 3 + 1] += v[i * 3 + 1] * kk; sv[o * 3 + 2] += v[i * 3 + 2] * kk
                }
            }
            for o in 0..<(sw * sh) where sk[o] > 0 {
                let kk = sk[o]
                sv[o * 3] /= kk; sv[o * 3 + 1] /= kk; sv[o * 3 + 2] /= kk
                // A coarse pixel counts as known once a quarter of it was.
                sk[o] = min(1, kk)
            }
            w = sw; h = sh; v = sv; k = sk
            sizes.append((w, h)); levelValues.append(v); levelWeights.append(k)
        }
        // Push: each level's gaps filled from the level below, bilinearly.
        for level in stride(from: sizes.count - 2, through: 0, by: -1) {
            let (fw, fh) = sizes[level], (cw, ch) = sizes[level + 1]
            let cv = levelValues[level + 1]
            var fv = levelValues[level], fk = levelWeights[level]
            for y in 0..<fh {
                for x in 0..<fw {
                    let i = y * fw + x, kk = fk[i]
                    guard kk < 1 else { continue }
                    let gx = min(Float(cw - 1), max(0, (Float(x) + 0.5) / 2 - 0.5))
                    let gy = min(Float(ch - 1), max(0, (Float(y) + 0.5) / 2 - 0.5))
                    let x0 = Int(gx), y0 = Int(gy)
                    let x1 = min(cw - 1, x0 + 1), y1 = min(ch - 1, y0 + 1)
                    let ax = gx - Float(x0), ay = gy - Float(y0)
                    for c in 0..<3 {
                        let top = cv[(y0 * cw + x0) * 3 + c] * (1 - ax) + cv[(y0 * cw + x1) * 3 + c] * ax
                        let bottom = cv[(y1 * cw + x0) * 3 + c] * (1 - ax) + cv[(y1 * cw + x1) * 3 + c] * ax
                        fv[i * 3 + c] = fv[i * 3 + c] * kk + (top * (1 - ay) + bottom * ay) * (1 - kk)
                    }
                    fk[i] = 1
                }
            }
            levelValues[level] = fv
            levelWeights[level] = fk
        }
        let finest = levelValues[0]
        for i in 0..<(width * height) where hole[i] != 0 {
            values[i * 3] = finest[i * 3]; values[i * 3 + 1] = finest[i * 3 + 1]; values[i * 3 + 2] = finest[i * 3 + 2]
        }
    }


    /// A box blur of interleaved channels, in place: a running sum along rows,
    /// then along columns. Three in a row come close to a Gaussian.
    static func boxBlur(_ data: inout [Float], channels: Int, width w: Int, height h: Int, radius: Int) {
        var line = [Float](repeating: 0, count: (max(w, h) + 1) * channels)
        for y in 0..<h {
            for x in 0..<w {
                for c in 0..<channels {
                    line[(x + 1) * channels + c] = line[x * channels + c] + data[(y * w + x) * channels + c]
                }
            }
            for x in 0..<w {
                let lo = max(0, x - radius), hi = min(w - 1, x + radius)
                let count = Float(hi - lo + 1)
                for c in 0..<channels {
                    data[(y * w + x) * channels + c] =
                        (line[(hi + 1) * channels + c] - line[lo * channels + c]) / count
                }
            }
        }
        for x in 0..<w {
            for y in 0..<h {
                for c in 0..<channels {
                    line[(y + 1) * channels + c] = line[y * channels + c] + data[(y * w + x) * channels + c]
                }
            }
            for y in 0..<h {
                let lo = max(0, y - radius), hi = min(h - 1, y + radius)
                let count = Float(hi - lo + 1)
                for c in 0..<channels {
                    data[(y * w + x) * channels + c] =
                        (line[(hi + 1) * channels + c] - line[lo * channels + c]) / count
                }
            }
        }
    }

    // MARK: - Matching

    /// For each target, the centre of its best match, and how different it is.
    private struct Field {
        var match: [Int32]
        var distance: [Float]
    }

    /// How good the given matches are, as they stand - for rebuilding a level
    /// from matches carried up from the one below. A target without one is left
    /// out.
    private static func evaluate(_ level: Level, _ given: [Int32]) -> Field {
        let w = level.width, h = level.height, r = radius
        var distance = [Float](repeating: .infinity, count: given.count)
        level.rgb.withUnsafeBufferPointer { rgb in
            level.targets.withUnsafeBufferPointer { targets in
                distance.withUnsafeMutableBufferPointer { out in
                    let d = out.baseAddress!
                    let n = given.count
                    DispatchQueue.concurrentPerform(iterations: bands) { band in
                        for t in (band * n / bands)..<((band + 1) * n / bands) where given[t] >= 0 {
                            let p = Int(targets[t]), q = Int(given[t])
                            let px = p % w, py = p / w, qx = q % w, qy = q / w
                            var sum: Float = 0, count: Float = 0
                            for dy in max(-r, -py)...min(r, h - 1 - py) {
                                for dx in max(-r, -px)...min(r, w - 1 - px) {
                                    let a = ((py + dy) * w + px + dx) * 3, b = ((qy + dy) * w + qx + dx) * 3
                                    let d0 = rgb[a] - rgb[b], d1 = rgb[a + 1] - rgb[b + 1], d2 = rgb[a + 2] - rgb[b + 2]
                                    sum += d0 * d0 + d1 * d1 + d2 * d2
                                    count += 1
                                }
                            }
                            d[t] = sum / max(count, 1)
                        }
                    }
                }
            }
        }
        return Field(match: given, distance: distance)
    }

    /// One round of PatchMatch over a level.
    private static func match(_ level: Level, starting: [Int32]?, seed: UInt64) -> Field? {
        let n = level.targets.count
        guard n > 0, !level.sources.isEmpty else { return nil }
        let w = level.width, h = level.height, r = radius, total = w * h
        var match = [Int32](repeating: 0, count: n)
        var distance = [Float](repeating: .infinity, count: n)
        let bandCount = n < 4096 ? 1 : bands

        level.rgb.withUnsafeBufferPointer { rgb in
            level.isSource.withUnsafeBufferPointer { isSource in
                level.position.withUnsafeBufferPointer { position in
                    level.targets.withUnsafeBufferPointer { targets in
                        level.sources.withUnsafeBufferPointer { sources in
                            match.withUnsafeMutableBufferPointer { matchBuffer in
                                distance.withUnsafeMutableBufferPointer { distanceBuffer in
                                    let m = matchBuffer.baseAddress!, d = distanceBuffer.baseAddress!

                                    /// Mean squared difference between the square at
                                    /// `p` and the one at `q`, over the part of the first
                                    /// inside the frame; infinity as soon as it cannot
                                    /// beat `limit`.
                                    func difference(_ p: Int, _ q: Int, _ limit: Float) -> Float {
                                        let px = p % w, py = p / w, qx = q % w, qy = q / w
                                        let x0 = max(-r, -px), x1 = min(r, w - 1 - px)
                                        let y0 = max(-r, -py), y1 = min(r, h - 1 - py)
                                        let count = Float((x1 - x0 + 1) * (y1 - y0 + 1))
                                        let bound = limit * count
                                        var sum: Float = 0
                                        for dy in y0...y1 {
                                            var a = ((py + dy) * w + px + x0) * 3
                                            var b = ((qy + dy) * w + qx + x0) * 3
                                            for _ in x0...x1 {
                                                let d0 = rgb[a] - rgb[b], d1 = rgb[a + 1] - rgb[b + 1]
                                                let d2 = rgb[a + 2] - rgb[b + 2]
                                                sum += d0 * d0 + d1 * d1 + d2 * d2
                                                a += 3; b += 3
                                            }
                                            if sum >= bound { return .infinity }
                                        }
                                        return sum / count
                                    }

                                    DispatchQueue.concurrentPerform(iterations: bandCount) { band in
                                        let start = band * n / bandCount, end = (band + 1) * n / bandCount
                                        var random = Random(seed: seed &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(band + 1))

                                        func consider(_ t: Int, _ q: Int) {
                                            guard q >= 0, q < total, isSource[q], q != Int(m[t]) else { return }
                                            let candidate = difference(Int(targets[t]), q, d[t])
                                            if candidate < d[t] { d[t] = candidate; m[t] = Int32(q) }
                                        }

                                        // Where each target starts: where it was, or anywhere.
                                        for t in start..<end {
                                            var q = -1
                                            if let starting, starting[t] >= 0 {
                                                let previous = Int(starting[t])
                                                if previous < total, isSource[previous] { q = previous }
                                            }
                                            if q < 0 { q = Int(sources[random.next(sources.count)]) }
                                            m[t] = Int32(q)
                                            d[t] = difference(Int(targets[t]), q, .infinity)
                                        }

                                        // Forwards, then backwards.
                                        for sweep in 0..<2 {
                                            let step = sweep == 0 ? 1 : -1
                                            var t = sweep == 0 ? start : end - 1
                                            while t >= start && t < end {
                                                let p = Int(targets[t])
                                                let px = p % w, py = p / w

                                                // A neighbour already visited, in this band:
                                                // its match, shifted by one, may suit this one.
                                                let nx = px - step
                                                if nx >= 0, nx < w {
                                                    let neighbour = Int(position[py * w + nx])
                                                    if neighbour >= start, neighbour < end {
                                                        let q = Int(m[neighbour]), cx = q % w + step
                                                        if cx >= 0, cx < w { consider(t, q - q % w + cx) }
                                                    }
                                                }
                                                let ny = py - step
                                                if ny >= 0, ny < h {
                                                    let neighbour = Int(position[ny * w + px])
                                                    if neighbour >= start, neighbour < end {
                                                        let q = Int(m[neighbour]), cy = q / w + step
                                                        if cy >= 0, cy < h { consider(t, cy * w + q % w) }
                                                    }
                                                }

                                                // Then a look around the best so far, ever closer.
                                                var reach = max(w, h) / 2
                                                while reach >= 1 {
                                                    let best = Int(m[t])
                                                    let cx = best % w + random.next(2 * reach + 1) - reach
                                                    let cy = best / w + random.next(2 * reach + 1) - reach
                                                    if cx >= r, cy >= r, cx < w - r, cy < h - r {
                                                        consider(t, cy * w + cx)
                                                    }
                                                    reach /= 2
                                                }
                                                t += step
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return Field(match: match, distance: distance)
    }

    /// A level's matches carried up to the level twice its size, as the next
    /// one's starting point.
    private static func upsample(_ coarse: [Int32], from small: Level, to large: Level) -> [Int32] {
        let sw = small.width, sh = small.height, lw = large.width, lh = large.height
        var result = [Int32](repeating: -1, count: large.targets.count)
        for (t, pixel) in large.targets.enumerated() {
            let p = Int(pixel), x = p % lw, y = p / lw
            let cx = min(sw - 1, x / 2), cy = min(sh - 1, y / 2)
            let ct = Int(small.position[cy * sw + cx])
            guard ct >= 0, ct < coarse.count else { continue }
            let q = Int(coarse[ct])
            let qx = (q % sw) * 2 + (x - cx * 2), qy = (q / sw) * 2 + (y - cy * 2)
            guard qx >= 0, qy >= 0, qx < lw, qy < lh else { continue }
            let candidate = qy * lw + qx
            if large.isSource[candidate] { result[t] = Int32(candidate) }
        }
        return result
    }

    /// The mask grown by `r` pixels in every direction: a running count along
    /// rows, then along columns.
    static func dilate(_ mask: [UInt8], width: Int, height: Int, by r: Int) -> [UInt8] {
        var rows = [UInt8](repeating: 0, count: width * height)
        var prefix = [Int](repeating: 0, count: max(width, height) + 1)
        for y in 0..<height {
            let base = y * width
            for x in 0..<width { prefix[x + 1] = prefix[x] + (mask[base + x] != 0 ? 1 : 0) }
            for x in 0..<width where prefix[min(width - 1, x + r) + 1] - prefix[max(0, x - r)] > 0 {
                rows[base + x] = 1
            }
        }
        var grown = [UInt8](repeating: 0, count: width * height)
        for x in 0..<width {
            for y in 0..<height { prefix[y + 1] = prefix[y] + (rows[y * width + x] != 0 ? 1 : 0) }
            for y in 0..<height where prefix[min(height - 1, y + r) + 1] - prefix[max(0, y - r)] > 0 {
                grown[y * width + x] = 1
            }
        }
        return grown
    }

    /// Small, fast and repeatable: xorshift.
    private struct Random {
        var state: UInt64
        init(seed: UInt64) { state = seed | 1 }
        mutating func next(_ bound: Int) -> Int {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Int(state % UInt64(max(bound, 1)))
        }
    }
}
