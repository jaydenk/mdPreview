// Clips the tidied artwork to a clean outline: a rounded square with the
// top-right corner cut along the page fold.
// Usage: swift clip.swift <input.png> <output.png>
import AppKit
let input = NSImage(contentsOfFile: CommandLine.arguments[1])!
let source = input.cgImage(forProposedRect: nil, context: nil, hints: nil)!
let size = 1024
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.interpolationQuality = .high
// Outline in top-left image coordinates.
let l: CGFloat = 110, r: CGFloat = 919, t: CGFloat = 119, b: CGFloat = 918
let radius: CGFloat = 176, join: CGFloat = 16
func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: CGFloat(size) - y) }
let foldStart = p(736, t), foldEnd = p(r, 302)
let path = CGMutablePath()
path.move(to: p(l + radius, t))
path.addArc(tangent1End: foldStart, tangent2End: foldEnd, radius: join)          // top edge into the fold
path.addArc(tangent1End: foldEnd, tangent2End: p(r, b - radius), radius: join)   // fold into the right edge
path.addArc(tangent1End: p(r, b), tangent2End: p(l, b), radius: radius)
path.addArc(tangent1End: p(l, b), tangent2End: p(l, t), radius: radius)
path.addArc(tangent1End: p(l, t), tangent2End: p(r, t), radius: radius)
path.closeSubpath()
ctx.addPath(path)
ctx.clip()
ctx.draw(source, in: CGRect(x: 0, y: 0, width: size, height: size))
let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
