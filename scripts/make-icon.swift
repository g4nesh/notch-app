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
    fillGradient(context, path: tile, colors: [rgb(0x484647), rgb(0x29282C), rgb(0x141418)],
                 from: CGPoint(x: 230, y: 85), to: CGPoint(x: 720, y: 923))

    // A recessed camera cutout anchors the mark to the top edge.
    let camera = CGMutablePath()
    camera.move(to: CGPoint(x: 355, y: 84))
    camera.addCurve(to: CGPoint(x: 395, y: 125), control1: CGPoint(x: 375, y: 84), control2: CGPoint(x: 364, y: 125))
    camera.addLine(to: CGPoint(x: 629, y: 125))
    camera.addCurve(to: CGPoint(x: 669, y: 84), control1: CGPoint(x: 660, y: 125), control2: CGPoint(x: 649, y: 84))
    camera.closeSubpath()
    context.addPath(camera)
    context.setFillColor(rgb(0x151519))
    context.fillPath()

    // The two strokes are a split bell, open on its left like a turning page.
    let bell = CGMutablePath()
    bell.move(to: CGPoint(x: 343, y: 556))
    bell.addCurve(to: CGPoint(x: 413, y: 342), control1: CGPoint(x: 352, y: 457), control2: CGPoint(x: 355, y: 391))
    bell.addCurve(to: CGPoint(x: 512, y: 305), control1: CGPoint(x: 439, y: 320), control2: CGPoint(x: 473, y: 305))
    bell.addCurve(to: CGPoint(x: 685, y: 481), control1: CGPoint(x: 611, y: 305), control2: CGPoint(x: 677, y: 380))
    bell.addCurve(to: CGPoint(x: 742, y: 628), control1: CGPoint(x: 689, y: 550), control2: CGPoint(x: 707, y: 594))
    bell.addQuadCurve(to: CGPoint(x: 718, y: 677), control: CGPoint(x: 772, y: 662))
    bell.addLine(to: CGPoint(x: 301, y: 677))
    bell.addQuadCurve(to: CGPoint(x: 287, y: 617), control: CGPoint(x: 243, y: 677))
    bell.addLine(to: CGPoint(x: 434, y: 539))
    bell.addQuadCurve(to: CGPoint(x: 452, y: 565), control: CGPoint(x: 462, y: 529))
    bell.addLine(to: CGPoint(x: 411, y: 613))
    bell.addLine(to: CGPoint(x: 640, y: 613))
    bell.addCurve(to: CGPoint(x: 614, y: 484), control1: CGPoint(x: 623, y: 573), control2: CGPoint(x: 616, y: 529))
    bell.addCurve(to: CGPoint(x: 512, y: 377), control1: CGPoint(x: 610, y: 422), control2: CGPoint(x: 567, y: 377))
    bell.addCurve(to: CGPoint(x: 411, y: 489), control1: CGPoint(x: 458, y: 377), control2: CGPoint(x: 422, y: 420))
    bell.addQuadCurve(to: CGPoint(x: 394, y: 518), control: CGPoint(x: 410, y: 506))
    bell.closeSubpath()
    fillGradient(context, path: bell, colors: [rgb(0xFFEBAB), rgb(0xFFCA79), rgb(0xEC995D)],
                 from: CGPoint(x: 360, y: 339), to: CGPoint(x: 673, y: 712))

    let clapper = CGMutablePath()
    clapper.move(to: CGPoint(x: 451, y: 708))
    clapper.addLine(to: CGPoint(x: 573, y: 708))
    clapper.addCurve(to: CGPoint(x: 512, y: 756), control1: CGPoint(x: 570, y: 735), control2: CGPoint(x: 544, y: 756))
    clapper.addCurve(to: CGPoint(x: 451, y: 708), control1: CGPoint(x: 480, y: 756), control2: CGPoint(x: 454, y: 735))
    clapper.closeSubpath()
    fillGradient(context, path: clapper, colors: [rgb(0xFFCE82), rgb(0xED9F62)],
                 from: CGPoint(x: 510, y: 709), to: CGPoint(x: 520, y: 754))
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
