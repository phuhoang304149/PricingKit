import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count == 2,
      let canvas = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    fatalError("Usage: render-icon.swift OUTPUT.png")
}

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: red, green: green, blue: blue, alpha: alpha)
}

let rect = CGRect(x: 84, y: 84, width: 856, height: 856)
let tile = CGPath(roundedRect: rect, cornerWidth: 190, cornerHeight: 190, transform: nil)
canvas.addPath(tile)
canvas.setFillColor(color(0.059, 0.19, 0.37))
canvas.fillPath()
canvas.addPath(tile)
canvas.setStrokeColor(color(0.65, 0.84, 1, 0.19))
canvas.setLineWidth(3)
canvas.strokePath()

let tag = CGMutablePath()
tag.move(to: CGPoint(x: 449, y: 700))
tag.addLine(to: CGPoint(x: 727, y: 700))
tag.addQuadCurve(to: CGPoint(x: 775, y: 652), control: CGPoint(x: 775, y: 700))
tag.addLine(to: CGPoint(x: 775, y: 372))
tag.addQuadCurve(to: CGPoint(x: 727, y: 324), control: CGPoint(x: 775, y: 324))
tag.addLine(to: CGPoint(x: 449, y: 324))
tag.addQuadCurve(to: CGPoint(x: 411, y: 339), control: CGPoint(x: 426, y: 324))
tag.addLine(to: CGPoint(x: 268, y: 478))
tag.addQuadCurve(to: CGPoint(x: 268, y: 546), control: CGPoint(x: 233, y: 512))
tag.addLine(to: CGPoint(x: 411, y: 685))
tag.addQuadCurve(to: CGPoint(x: 449, y: 700), control: CGPoint(x: 426, y: 700))
tag.closeSubpath()
tag.addEllipse(in: CGRect(x: 356, y: 482, width: 60, height: 60))
canvas.addPath(tag)
canvas.setFillColor(color(0.33, 0.75, 0.98))
canvas.drawPath(using: .eoFill)

canvas.setFillColor(color(0.035, 0.16, 0.34))
for (x, height) in [(484, 88), (559, 139), (634, 202)] {
    let bar = CGRect(x: x, y: 407, width: 48, height: height)
    canvas.addPath(CGPath(roundedRect: bar, cornerWidth: 14, cornerHeight: 14, transform: nil))
    canvas.fillPath()
}

let output = URL(fileURLWithPath: CommandLine.arguments[1])
guard let image = canvas.makeImage(),
      let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    fatalError("Could not create the app icon.")
}
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("Could not write the app icon.") }
