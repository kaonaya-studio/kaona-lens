// Applies Lightroom presets to a photograph, for looking at before shipping.
//
// Compiled on the Mac together with the app's own converter, so what is judged is
// exactly the code the phone runs - not a second implementation that could agree
// with itself and disagree with the app.
//
//   swiftc -O ios/Kaona/Render/LightroomPreset.swift tools/preset_harness.swift -o preset_harness
//   ./preset_harness photo.jpg out.png preset1.xmp preset2.xmp ...
//
// The first tile is the photograph untouched; the rest follow in argument order.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
guard arguments.count >= 4 else {
    print("usage: preset_harness photo.jpg out.png preset.xmp ...")
    exit(1)
}

let tileWidth = 300
let columns = 4

guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: arguments[1]) as CFURL, nil),
      let photo = CGImageSourceCreateImageAtIndex(source, 0, nil)
else { print("cannot read \(arguments[1])"); exit(1) }

let tileHeight = Int(Double(photo.height) * Double(tileWidth) / Double(photo.width))
let space = CGColorSpace(name: CGColorSpace.sRGB)!

// The photograph, reduced, as 8-bit sRGB.
var pixels = [UInt8](repeating: 0, count: tileWidth * tileHeight * 4)
pixels.withUnsafeMutableBytes { buffer in
    let context = CGContext(data: buffer.baseAddress, width: tileWidth, height: tileHeight,
                            bitsPerComponent: 8, bytesPerRow: tileWidth * 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    context.draw(photo, in: CGRect(x: 0, y: 0, width: tileWidth, height: tileHeight))
}

let presets: [LightroomPreset] = arguments[3...].compactMap { path in
    let url = URL(fileURLWithPath: path)
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
    return try? LightroomPreset(xmp: text, name: url.deletingPathExtension().lastPathComponent)
}

let tiles = presets.count + 1
let rows = (tiles + columns - 1) / columns
let width = columns * tileWidth
let height = rows * tileHeight
var sheet = [UInt8](repeating: 0, count: width * height * 4)

for tile in 0..<tiles {
    let preset: LightroomPreset? = tile == 0 ? nil : presets[tile - 1]
    let originX = (tile % columns) * tileWidth
    let originY = (tile / columns) * tileHeight
    for y in 0..<tileHeight {
        for x in 0..<tileWidth {
            let i = (y * tileWidth + x) * 4
            var colour = (Double(pixels[i]) / 255, Double(pixels[i + 1]) / 255,
                          Double(pixels[i + 2]) / 255)
            if let preset { colour = preset.apply(colour) }
            let o = ((originY + y) * width + originX + x) * 4
            sheet[o] = UInt8(max(0, min(255, colour.0 * 255 + 0.5)))
            sheet[o + 1] = UInt8(max(0, min(255, colour.1 * 255 + 0.5)))
            sheet[o + 2] = UInt8(max(0, min(255, colour.2 * 255 + 0.5)))
            sheet[o + 3] = 255
        }
    }
    if let preset {
        let missing = preset.unsupported
        print("\(tile). \(preset.name)  grain \(String(format: "%.2f", preset.grain))"
              + (missing.isEmpty ? "" : "  not carried: \(missing.joined(separator: ", "))"))
    }
}

let output = sheet.withUnsafeMutableBytes { buffer -> CGImage? in
    CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
              bytesPerRow: width * 4, space: space,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
}
guard let output,
      let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: arguments[2]) as CFURL,
                                                        UTType.png.identifier as CFString, 1, nil)
else { print("cannot write"); exit(1) }
CGImageDestinationAddImage(destination, output, nil)
CGImageDestinationFinalize(destination)
print("wrote \(arguments[2]): \(tiles) tiles, \(columns) across")
