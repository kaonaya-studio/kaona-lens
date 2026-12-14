import CoreImage
import Foundation

/// A 3D lookup table loaded from an Adobe `.cube` file.
///
/// Convenient coincidence: the `.cube` format stores entries with the red
/// component varying fastest, which is exactly the order `CIColorCube` expects.
/// So the file's linear ordering carries straight through — we only interleave
/// an alpha of 1 after every triplet.
struct CubeLUT {
    let title: String
    let dimension: Int
    /// `dimension^3 * 4` little-endian Float32 values, RGBA, red varying fastest.
    let data: Data

    enum LoadError: LocalizedError {
        case missingSize
        case badEntryCount(expected: Int, found: Int)
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .missingSize:
                return String(localized: "No LUT_3D_SIZE declaration found.")
            case let .badEntryCount(expected, found):
                return String(localized: "Expected \(expected) entries, found \(found).")
            case let .unreadable(name):
                return String(localized: "Could not read \(name).")
            }
        }
    }

    /// The colour this LUT maps an input to, interpolated between grid points.
    ///
    /// Trilinear, as Core Image itself samples a cube, so a look sampled here
    /// matches the look applied by the pipeline.
    func sample(_ colour: (Double, Double, Double)) -> (Double, Double, Double) {
        let n = dimension
        let last = Double(n - 1)
        func split(_ v: Double) -> (Int, Int, Double) {
            let x = min(max(v, 0), 1) * last
            let i = min(Int(x), n - 2)
            return (i, i + 1, x - Double(i))
        }
        let (r0, r1, fr) = split(colour.0)
        let (g0, g1, fg) = split(colour.1)
        let (b0, b1, fb) = split(colour.2)
        return data.withUnsafeBytes { raw -> (Double, Double, Double) in
            let values = raw.bindMemory(to: Float.self)
            func at(_ r: Int, _ g: Int, _ b: Int, _ c: Int) -> Double {
                Double(values[((b * n + g) * n + r) * 4 + c])
            }
            func channel(_ c: Int) -> Double {
                let c00 = at(r0, g0, b0, c) * (1 - fr) + at(r1, g0, b0, c) * fr
                let c10 = at(r0, g1, b0, c) * (1 - fr) + at(r1, g1, b0, c) * fr
                let c01 = at(r0, g0, b1, c) * (1 - fr) + at(r1, g0, b1, c) * fr
                let c11 = at(r0, g1, b1, c) * (1 - fr) + at(r1, g1, b1, c) * fr
                let c0 = c00 * (1 - fg) + c10 * fg
                let c1 = c01 * (1 - fg) + c11 * fg
                return c0 * (1 - fb) + c1 * fb
            }
            return (channel(0), channel(1), channel(2))
        }
    }

    /// A LUT already in memory - the editor's, baked from a preset.
    init(title: String, dimension: Int, data: Data) {
        self.title = title
        self.dimension = dimension
        self.data = data
    }

    init(contentsOf url: URL) throws {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw LoadError.unreadable(url.lastPathComponent)
        }
        try self.init(text: text, fallbackTitle: url.deletingPathExtension().lastPathComponent)
    }

    init(text: String, fallbackTitle: String) throws {
        var size: Int?
        var title = fallbackTitle
        var floats: [Float] = []

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }

            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let head = fields.first else { continue }

            switch head.uppercased() {
            case "LUT_3D_SIZE":
                size = fields.count > 1 ? Int(fields[1]) : nil
                continue
            case "TITLE":
                if let quoted = line.range(of: "\"([^\"]*)\"", options: .regularExpression) {
                    title = String(line[quoted]).replacingOccurrences(of: "\"", with: "")
                }
                continue
            case "DOMAIN_MIN", "DOMAIN_MAX", "LUT_1D_SIZE", "LUT_IN_VIDEO_RANGE":
                continue
            default:
                break
            }

            guard fields.count == 3,
                  let r = Float(fields[0]), let g = Float(fields[1]), let b = Float(fields[2])
            else { continue }

            // Alpha of 1, and premultiplication is therefore a no-op.
            floats.append(contentsOf: [r, g, b, 1])
        }

        guard let dimension = size else { throw LoadError.missingSize }
        let expected = dimension * dimension * dimension * 4
        guard floats.count == expected else {
            throw LoadError.badEntryCount(expected: expected / 4, found: floats.count / 4)
        }

        self.title = title
        self.dimension = dimension
        self.data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// A `CIColorCubeWithColorSpace` filter that applies this LUT in sRGB.
    ///
    /// The LUT was fitted on gamma-encoded sRGB values by `tools/fit_lut.py`, so
    /// it must be applied there. As configured today that matches the context's
    /// working space, which makes the plain `CIColorCube` equivalent — but only by
    /// coincidence. Naming the space here pins the result to the space the LUT was
    /// fitted in, so changing `RenderPipeline.workingColorSpace` later cannot
    /// silently invalidate every look.
    func makeFilter(colorSpace: CGColorSpace) -> CIFilter? {
        CIFilter(name: "CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": dimension,
            "inputCubeData": data,
            "inputColorSpace": colorSpace,
            "inputExtrapolate": true,
        ])
    }
}

extension CubeLUT {
    /// This LUT as `.cube` text, red varying fastest, as the format requires.
    func cubeText(title name: String) -> String {
        var text = "TITLE \"\(name)\"\nLUT_3D_SIZE \(dimension)\n"
        text.reserveCapacity(dimension * dimension * dimension * 28)
        data.withUnsafeBytes { raw in
            let values = raw.bindMemory(to: Float.self)
            for i in 0..<(dimension * dimension * dimension) {
                text += String(format: "%.6f %.6f %.6f\n",
                               values[i * 4], values[i * 4 + 1], values[i * 4 + 2])
            }
        }
        return text
    }
}
