// Scales and centres the clipped artwork so the tile fills the standard
// 824-point macOS icon area of a 1024 canvas.
// Usage: swift fit.swift <input.png> <output.png>
import AppKit
let source = NSImage(contentsOfFile: CommandLine.arguments[1])!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.interpolationQuality = .high
// Tile bounds in the input, top-left coordinates: x 110...919, y 119...918.
let tile = CGRect(x: 110, y: 1024 - 918, width: 809, height: 799)
let scale = 824 / tile.width
ctx.translateBy(x: 512, y: 512)
ctx.scaleBy(x: scale, y: scale)
ctx.translateBy(x: -tile.midX, y: -tile.midY)
ctx.draw(source, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
