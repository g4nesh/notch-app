import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Draw in a 1024-point coordinate system, then rasterize each Finder icon size.
let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ hex: Int, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func fillGradient(_ context: CGContext, path: CGPath, colors: [CGColor], from: CGPoint, to: CGPoint) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    let gradient = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
}

func rounded(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func drawIcon(pixels: Int) -> CGImage {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                            bytesPerRow: 0, space: colorSpace,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    context.translateBy(x: 0, y: CGFloat(pixels))
    context.scaleBy(x: scale, y: -scale)

    let tile = rounded(CGRect(x: 92, y: 84, width: 840, height: 840), radius: 184)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 16 * scale, color: rgb(0x000000, alpha: 0.32))
    context.addPath(tile)
    context.setFillColor(rgb(0x29292C))
    context.fillPath()
    context.restoreGState()
    fillGradient(context, path: tile, colors: [rgb(0x8EBAAF), rgb(0x517587), rgb(0x233446)],
                 from: CGPoint(x: 165, y: 95), to: CGPoint(x: 754, y: 952))
    context.saveGState()
    context.addPath(tile)
    context.clip()
    // A softly lit desktop horizon behind the camera cutout.
    for (index, tone) in [0x617C84, 0x3B5363, 0x293C50].enumerated() {
        let offset = CGFloat(index * 75)
        let ridge = CGMutablePath()
        ridge.move(to: CGPoint(x: 50, y: 650 + offset))
        ridge.addCurve(to: CGPoint(x: 950, y: 405 + offset),
                       control1: CGPoint(x: 385, y: 740 + offset),
                       control2: CGPoint(x: 540, y: 280 + offset))
        ridge.addLine(to: CGPoint(x: 960, y: 960))
        ridge.addLine(to: CGPoint(x: 50, y: 960))
        ridge.closeSubpath()
        fillGradient(context, path: ridge, colors: [rgb(tone), rgb(0x182C40)],
                     from: CGPoint(x: 540, y: 360 + offset), to: CGPoint(x: 620, y: 990))
    }
    context.restoreGState()

    let camera = CGMutablePath()
    camera.move(to: CGPoint(x: 292, y: 84))
    camera.addQuadCurve(to: CGPoint(x: 318, y: 112), control: CGPoint(x: 318, y: 84))
    camera.addLine(to: CGPoint(x: 318, y: 194))
    camera.addQuadCurve(to: CGPoint(x: 370, y: 246), control: CGPoint(x: 318, y: 246))
    camera.addLine(to: CGPoint(x: 654, y: 246))
    camera.addQuadCurve(to: CGPoint(x: 706, y: 194), control: CGPoint(x: 706, y: 246))
    camera.addLine(to: CGPoint(x: 706, y: 112))
    camera.addQuadCurve(to: CGPoint(x: 732, y: 84), control: CGPoint(x: 706, y: 84))
    camera.closeSubpath()
    fillGradient(context, path: camera, colors: [rgb(0x0B1218), rgb(0x101B21)],
                 from: CGPoint(x: 512, y: 84), to: CGPoint(x: 512, y: 246))
    return context.makeImage()!
}

// Each ICNS chunk starts with a four-character type and its inclusive big-endian length.
func chunk(_ type: String, payload: Data) -> Data {
    var data = Data(type.utf8)
    var length = UInt32(payload.count + 8).bigEndian
    withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
    data.append(payload)
    return data
}

let representations = [("icp4", 16), ("icp5", 32), ("ic11", 32), ("ic12", 64),
                       ("ic07", 128), ("ic08", 256), ("ic13", 256), ("ic09", 512),
                       ("ic14", 512), ("ic10", 1024)]
var icons = Data()
for (type, pixels) in representations {
    let png = NSMutableData()
    let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, drawIcon(pixels: pixels), nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    icons.append(chunk(type, payload: png as Data))
}
try chunk("icns", payload: icons).write(to: outputURL, options: .atomic)
