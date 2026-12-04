// Tidies a background-removed icon image: smooths the cut-out edge, trims the
// fringe, and places it on a 1024 x 1024 transparent canvas.
// Usage: swift tidy.swift <input.png> <output.png> [x y width height]
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

let args = CommandLine.arguments
let source = CIImage(contentsOf: URL(fileURLWithPath: args[1]))!
let canvas = CGRect(x: 0, y: 0, width: 1024, height: 1024)
// Where the artwork sits on the canvas (top-left origin, as in the SVG wrapper).
let x = args.count > 3 ? CGFloat(Double(args[3])!) : 98
let y = args.count > 4 ? CGFloat(Double(args[4])!) : 98
let w = args.count > 5 ? CGFloat(Double(args[5])!) : source.extent.width
let h = args.count > 6 ? CGFloat(Double(args[6])!) : source.extent.height

// Scale and position (Core Image has a bottom-left origin).
let placed = source
    .transformed(by: CGAffineTransform(scaleX: w / source.extent.width, y: h / source.extent.height))
    .transformed(by: CGAffineTransform(translationX: x, y: 1024 - y - h))
    .composited(over: CIImage(color: .clear).cropped(to: canvas))
    .cropped(to: canvas)

// Mask from the alpha channel: white where opaque.
let alphaToWhite = CIFilter.colorMatrix()
alphaToWhite.inputImage = placed
alphaToWhite.rVector = CIVector(x: 0, y: 0, z: 0, w: 1)
alphaToWhite.gVector = CIVector(x: 0, y: 0, z: 0, w: 1)
alphaToWhite.bVector = CIVector(x: 0, y: 0, z: 0, w: 1)
alphaToWhite.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
alphaToWhite.biasVector = CIVector(x: 0, y: 0, z: 0, w: 1)
let mask = alphaToWhite.outputImage!.cropped(to: canvas)

// Blur, then re-sharpen with a steep ramp centred above one half. This rounds
// off jagged steps and pulls the edge in by about a pixel to drop the fringe.
let blur = CIFilter.gaussianBlur()
blur.inputImage = mask.clampedToExtent()
blur.radius = 2.5
let ramp = CIFilter.colorClamp()
let steep = CIFilter.colorMatrix()
let gain: CGFloat = 5, centre: CGFloat = 0.6
steep.inputImage = blur.outputImage!.cropped(to: canvas)
steep.rVector = CIVector(x: gain, y: 0, z: 0, w: 0)
steep.gVector = CIVector(x: 0, y: gain, z: 0, w: 0)
steep.bVector = CIVector(x: 0, y: 0, z: gain, w: 0)
steep.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
let bias = 0.5 - gain * centre
steep.biasVector = CIVector(x: bias, y: bias, z: bias, w: 0)
ramp.inputImage = steep.outputImage
ramp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 1)
ramp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
let smoothMask = ramp.outputImage!.cropped(to: canvas)

// Make the artwork fully opaque where it has any colour (so fringe pixels do
// not show through as dark halos), then cut it with the smooth mask.
let opaque = placed.unpremultiplyingAlpha().settingAlphaOne(in: canvas)
let blend = CIFilter.blendWithMask()
blend.inputImage = opaque
blend.backgroundImage = CIImage(color: .clear).cropped(to: canvas)
blend.maskImage = smoothMask
let result = blend.outputImage!.cropped(to: canvas)

let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
try! context.writePNGRepresentation(of: result, to: URL(fileURLWithPath: args[2]),
                                    format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
