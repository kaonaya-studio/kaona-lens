import CoreGraphics
import CoreImage
import Foundation

/// One gesture of the eraser: the path a finger took over the photograph and
/// the width of the brush.
///
/// Kept with the edit in fractions of the photograph rather than in pixels: the
/// same edit is reopened on the full-size original or on a smaller copy of it,
/// and has to land in the same place on both.
struct EraseStroke: Codable, Equatable {
    /// Along the path, x from the left and y from the top, 0...1.
    var points: [CGPoint]
    /// The brush's radius, as a fraction of the photograph's longer side.
    var radius: Double
    /// Drawn as a loop around something: what it encloses goes too.
    var closed = false
}

/// Takes things out of a photograph: the area a stroke covers is replaced with
/// texture from around it, as Clean Up does in Photos.
///
/// Each stroke is filled on its own, over the photograph as the strokes before
/// it left it. The work is done on a crop around the stroke, at most
/// `workingSide` pixels across, and the result comes back as a patch to lay
/// over the photograph - opaque where the stroke was, fading to nothing just
/// outside it, transparent everywhere else.
enum ObjectEraser {
    /// The longest side the filling is done at. A larger crop is filled at this
    /// size and scaled up: what replaces an object is texture rather than detail,
    /// and the time grows with the square of the side.
    static let workingSide: CGFloat = 1280

    /// Extended, so a raw development's highlights above white survive the trip
    /// through the buffers.
    private static let colorSpace = CGColorSpace(name: CGColorSpace.extendedSRGB)!

    enum Failure: Error {
        case empty, tooLarge
    }

    /// The patch that erases `stroke` from `base`, in `base`'s coordinates.
    static func patch(for stroke: EraseStroke, over base: CIImage, extent: CGRect,
                      context: CIContext) -> Result<CIImage, Failure> {
        guard !stroke.points.isEmpty, extent.width > 16, extent.height > 16,
              !extent.isInfinite else { return .failure(.empty) }

        // The stroke in the photograph's pixels, Core Image's way up.
        let radius = max(1, CGFloat(stroke.radius) * max(extent.width, extent.height))
        let path = stroke.points.map {
            CGPoint(x: extent.minX + $0.x * extent.width, y: extent.maxY - $0.y * extent.height)
        }
        // A margin beyond the brush, so the object's edge and its soft fringe go
        // with it - the brush is rarely laid exactly on the outline.
        let reach = radius * 1.15 + 3

        // Too much of the picture leaves too little to fill it from.
        var area = CGFloat.pi * reach * reach
        for (a, b) in zip(path, path.dropFirst()) { area += hypot(b.x - a.x, b.y - a.y) * 2 * reach }
        if stroke.closed { area += abs(enclosedArea(path)) }
        guard area < extent.width * extent.height * 0.4 else { return .failure(.tooLarge) }

        // A long stroke - along a cable, a wire, a fence - is filled a piece at a
        // time, each from its own surroundings. In one go, the crop would be the
        // whole photograph, scaled down to fit the working size: a thin line
        // across a 48-megapixel frame would be filled at a sixth of its
        // resolution and come back as a soft stripe.
        let pieces = stroke.closed ? [path] : split(path, reach: reach, longest: max(900, reach * 3))
        var current = base
        var combined: CIImage?
        for piece in pieces {
            guard let patch = fill(piece, reach: reach, radius: radius, closed: stroke.closed,
                                   over: current, extent: extent, context: context) else { continue }
            current = patch.composited(over: current)
            combined = combined.map { patch.composited(over: $0) } ?? patch
        }
        guard let combined else { return .failure(.empty) }
        return .success(combined)
    }

    /// One piece of a stroke, filled.
    private static func fill(_ path: [CGPoint], reach: CGFloat, radius: CGFloat, closed: Bool,
                             over base: CIImage, extent: CGRect, context: CIContext) -> CIImage? {
        var covered = CGRect.null
        for point in path { covered = covered.union(CGRect(origin: point, size: .zero)) }
        covered = covered.insetBy(dx: -reach, dy: -reach).intersection(extent)
        guard !covered.isNull, covered.width >= 1, covered.height >= 1 else { return nil }

        // The crop the texture comes from: the piece and a margin around it,
        // wide enough to find its like in, near enough to stay relevant.
        let margin = max(96, reach * 2, max(covered.width, covered.height) * 0.5)
        let region = covered.insetBy(dx: -margin, dy: -margin).intersection(extent).integral
        let scale = min(1, workingSide / max(region.width, region.height))
        let width = max(16, Int((region.width * scale).rounded(.up)))
        let height = max(16, Int((region.height * scale).rounded(.up)))

        // The crop, rendered.
        var rgba = [Float](repeating: 0, count: width * height * 4)
        let shifted = base.clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -region.minX, y: -region.minY))
        let scaled = scale < 1
            ? shifted.cropped(to: CGRect(x: -8, y: -8, width: region.width + 16, height: region.height + 16))
                .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale,
                                                                       kCIInputAspectRatioKey: 1])
            : shifted
        rgba.withUnsafeMutableBytes { buffer in
            context.render(scaled, toBitmap: buffer.baseAddress!, rowBytes: width * 16,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           format: .RGBAf, colorSpace: colorSpace)
        }

        // The hole, drawn at the same size. A bitmap context's first row is the
        // top of the picture, as the rendered crop's is.
        let hole = mask(path: path.map { CGPoint(x: ($0.x - region.minX) * scale,
                                                 y: ($0.y - region.minY) * scale) },
                        radius: max(reach * scale, 3 + radius * scale), closed: closed,
                        width: width, height: height)
        guard hole.contains(where: { $0 != 0 }) else { return nil }

        var rgb = [Float](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) {
            rgb[i * 3] = rgba[i * 4]; rgb[i * 3 + 1] = rgba[i * 4 + 1]; rgb[i * 3 + 2] = rgba[i * 4 + 2]
        }
        Inpainter.fill(rgb: &rgb, hole: hole, width: width, height: height)

        // How much of the fill shows: all of it inside the hole, easing to none at
        // its edge over a couple of pixels - inside the margin, so the object
        // itself is covered completely.
        let alpha = feather(hole, width: width, height: height)
        var top = height, bottom = -1, left = width, right = -1
        for y in 0..<height {
            for x in 0..<width where alpha[y * width + x] > 0 {
                top = min(top, y); bottom = max(bottom, y); left = min(left, x); right = max(right, x)
            }
        }
        guard bottom >= top, right >= left else { return nil }
        top = max(0, top - 1); left = max(0, left - 1)
        bottom = min(height - 1, bottom + 1); right = min(width - 1, right + 1)
        let patchWidth = right - left + 1, patchHeight = bottom - top + 1

        // Premultiplied, half floats: what Core Image expects, at half the memory.
        var patch = [Float16](repeating: 0, count: patchWidth * patchHeight * 4)
        for y in 0..<patchHeight {
            for x in 0..<patchWidth {
                let i = (y + top) * width + x + left
                let a = alpha[i]
                let o = (y * patchWidth + x) * 4
                patch[o] = Float16(rgb[i * 3] * a)
                patch[o + 1] = Float16(rgb[i * 3 + 1] * a)
                patch[o + 2] = Float16(rgb[i * 3 + 2] * a)
                patch[o + 3] = Float16(a)
            }
        }
        let data = patch.withUnsafeBytes { Data($0) }
        let image = CIImage(bitmapData: data, bytesPerRow: patchWidth * 8,
                            size: CGSize(width: patchWidth, height: patchHeight),
                            format: .RGBAh, colorSpace: colorSpace)
        // Back where it came from: the patch's bottom row is `bottom` rows down
        // the crop, and the crop sits at `region` in the photograph.
        let placed = image
            .transformed(by: CGAffineTransform(translationX: CGFloat(left),
                                               y: CGFloat(height - 1 - bottom)))
            .transformed(by: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
            .transformed(by: CGAffineTransform(translationX: region.minX, y: region.minY))
        return placed.cropped(to: placed.extent.intersection(extent))
    }

    /// The path cut into consecutive pieces, none wider or taller than
    /// `longest` once the brush is counted. Each piece starts where the last
    /// ended, so the line has no gap.
    private static func split(_ path: [CGPoint], reach: CGFloat, longest: CGFloat) -> [[CGPoint]] {
        var pieces: [[CGPoint]] = []
        var piece: [CGPoint] = []
        var bounds = CGRect.null
        for point in path {
            let grown = bounds.union(CGRect(origin: point, size: .zero))
            if piece.count > 1, max(grown.width, grown.height) + reach * 2 > longest {
                pieces.append(piece)
                piece = [piece[piece.count - 1]]
                bounds = CGRect(origin: piece[0], size: .zero)
            }
            piece.append(point)
            bounds = bounds.union(CGRect(origin: point, size: .zero))
        }
        if !piece.isEmpty { pieces.append(piece) }
        return pieces
    }

    /// The area inside a loop, by the shoelace formula.
    private static func enclosedArea(_ path: [CGPoint]) -> CGFloat {
        guard path.count > 2 else { return 0 }
        var sum: CGFloat = 0
        for (i, a) in path.enumerated() {
            let b = path[(i + 1) % path.count]
            sum += a.x * b.y - b.x * a.y
        }
        return sum / 2
    }

    /// The hole: the stroke drawn with a round brush, and for a loop the inside
    /// of the loop as well.
    private static func mask(path: [CGPoint], radius: CGFloat, closed: Bool,
                             width: Int, height: Int) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.setFillColor(gray: 1, alpha: 1)
            context.setStrokeColor(gray: 1, alpha: 1)
            context.setLineWidth(radius * 2)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            if path.count == 1 {
                context.fillEllipse(in: CGRect(x: path[0].x - radius, y: path[0].y - radius,
                                               width: radius * 2, height: radius * 2))
            } else {
                context.addLines(between: path)
                context.strokePath()
                if closed {
                    context.addLines(between: path)
                    context.closePath()
                    context.fillPath()
                }
            }
        }
        return pixels.map { $0 > 127 ? 1 : 0 }
    }

    /// The hole softened inwards: 1 from a couple of pixels inside its edge, 0 at
    /// the edge and beyond.
    private static func feather(_ hole: [UInt8], width: Int, height: Int) -> [Float] {
        let r = 2
        var rows = [Float](repeating: 0, count: width * height)
        var prefix = [Float](repeating: 0, count: max(width, height) + 1)
        for y in 0..<height {
            for x in 0..<width { prefix[x + 1] = prefix[x] + Float(hole[y * width + x]) }
            for x in 0..<width {
                let lo = max(0, x - r), hi = min(width - 1, x + r)
                rows[y * width + x] = (prefix[hi + 1] - prefix[lo]) / Float(hi - lo + 1)
            }
        }
        var alpha = [Float](repeating: 0, count: width * height)
        for x in 0..<width {
            for y in 0..<height { prefix[y + 1] = prefix[y] + rows[y * width + x] }
            for y in 0..<height {
                let lo = max(0, y - r), hi = min(height - 1, y + r)
                let blurred = (prefix[hi + 1] - prefix[lo]) / Float(hi - lo + 1)
                alpha[y * width + x] = hole[y * width + x] != 0 ? min(1, max(0, blurred * 2 - 1)) : 0
            }
        }
        return alpha
    }
}
