// Generate the two-leaf icon used by the modern Mac app.
import CoreGraphics
import Foundation
import ImageIO

let destination = URL(fileURLWithPath: CommandLine.arguments[1])
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
    let values = [16, 8, 0].map { CGFloat(rgb >> $0 & 255) / 255 }
    return CGColor(colorSpace: space, components: values + [alpha])!
}

func wing(_ left: Bool) -> CGPath {
    let p = CGMutablePath()
    // Same two folded leaves as the status item. The icon is optically
    // centered relative to the base rather than its geometric bounding box.
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: 504 + (x - 16.5) * 22.8, y: 501 + (y - 16) * 22.8)
    }
    if left {
        p.move(to: pt(3, 7))
        p.addCurve(to: pt(14.6, 29.5), control1: pt(1.6, 18), control2: pt(6, 27.5))
        p.addCurve(to: pt(18.8, 19.8), control1: pt(16, 28.6), control2: pt(19.4, 24.5))
        p.addCurve(to: pt(5.1, 5.1), control1: pt(18.1, 10.5), control2: pt(10.5, 6))
        p.addQuadCurve(to: pt(3, 7), control: pt(3.2, 4.8))
    } else {
        p.move(to: pt(13, 29.2))
        p.addCurve(to: pt(27.8, 2.5), control1: pt(11.3, 14.2), control2: pt(18.3, 5.4))
        p.addQuadCurve(to: pt(30, 4.4), control: pt(30.1, 1.7))
        p.addCurve(to: pt(14.4, 29.7), control1: pt(30, 18.9), control2: pt(23.8, 26.3))
        p.addQuadCurve(to: pt(13, 29.2), control: pt(13.5, 30))
    }
    p.closeSubpath()
    return p
}

func icon(dimension: Int) -> CGImage {
    let context = CGContext(data: nil, width: dimension, height: dimension, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(dimension) / 1024
    context.translateBy(x: 0, y: CGFloat(dimension))
    context.scaleBy(x: scale, y: -scale)
    func cropped(_ path: CGPath, _ draw: () -> Void) {
        context.saveGState()
        context.addPath(path)
        context.clip()
        draw()
        context.restoreGState()
    }
    func gradient(_ colors: [CGColor]) -> CGGradient {
        CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
    }
    func linear(_ colors: [CGColor], _ a: CGPoint, _ b: CGPoint) {
        context.drawLinearGradient(gradient(colors), start: a, end: b,
                                  options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    func pool(_ rgb: Int, _ opacity: CGFloat, _ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
        let point = CGPoint(x: x, y: y)
        context.drawRadialGradient(gradient([color(rgb, opacity), color(rgb, opacity * 0.56), color(rgb, 0)]),
                                   startCenter: point, startRadius: 0, endCenter: point, endRadius: radius, options: [])
    }
    func shadow(_ path: CGPath, _ dx: CGFloat, _ dy: CGFloat, _ blur: CGFloat, _ cast: CGColor, _ fill: CGColor) {
        context.saveGState()
        context.setShadow(offset: CGSize(width: dx * scale, height: -dy * scale), blur: blur * scale, color: cast)
        context.addPath(path)
        context.setFillColor(fill)
        context.fillPath()
        context.restoreGState()
    }
    func rim(_ path: CGPath, width: CGFloat, _ from: CGColor, _ to: CGColor) {
        let stroke = path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 3)
        cropped(stroke) {
            linear([from, to], .init(x: 355, y: 196), .init(x: 653, y: 866))
        }
    }

    let base = CGMutablePath()
    base.move(to: .init(x: 512, y: 100))
    base.addLine(to: .init(x: 633, y: 100))
    base.addCurve(to: .init(x: 924, y: 391), control1: .init(x: 839, y: 100), control2: .init(x: 924, y: 185))
    base.addLine(to: .init(x: 924, y: 633))
    base.addCurve(to: .init(x: 633, y: 924), control1: .init(x: 924, y: 839), control2: .init(x: 839, y: 924))
    base.addLine(to: .init(x: 391, y: 924))
    base.addCurve(to: .init(x: 100, y: 633), control1: .init(x: 185, y: 924), control2: .init(x: 100, y: 839))
    base.addLine(to: .init(x: 100, y: 391))
    base.addCurve(to: .init(x: 391, y: 100), control1: .init(x: 100, y: 185), control2: .init(x: 185, y: 100))
    base.closeSubpath()
    shadow(base, 0, 16, 23, color(0x11182E, 0.19), color(0xE9F0FF))
    cropped(base) {
        linear([color(0xF3FBFF), color(0xF9FBFF), color(0xDEEBFF)], .init(x: 340, y: 110), .init(x: 490, y: 915))
        pool(0xABDEFF, 0.72, 638, 464, 384)
        pool(0x7589FF, 0.32, 472, 708, 344)
        pool(0xFFFFFF, 0.85, 253, 153, 505)
        rim(base, width: 24, color(0xFFFFFF, 0.88), color(0xB5C0ED, 0.20))
    }
    rim(base, width: 5, color(0xFFFFFF), color(0xFFFFFF, 0.65))

    let left = wing(true), right = wing(false)
    for path in [left, right] {
        shadow(path, 4, 22, 38, color(0x1F36C3, 0.31), color(0x0059E3))
    }
    cropped(left) {
        linear([color(0x39BCFF), color(0x057BFF), color(0x0930D4), color(0x371DAD)],
               .init(x: 273, y: 255), .init(x: 502, y: 831))
        pool(0xCEFFFF, 0.83, 287, 219, 215)
        pool(0x23C8FF, 0.84, 124, 509, 313)
        pool(0x1321C3, 0.79, 531, 532, 195)
        shadow(right, -14, 7, 50, color(0x211190, 0.78), color(0x1A1EA1))
    }
    rim(left, width: 4, color(0xFFFFFF, 0.93), color(0xB5DEFF, 0.27))
    cropped(right) {
        linear([color(0x89E8FF), color(0x07BAFF), color(0x0586FF), color(0x2045FD), color(0x2826EC)],
               .init(x: 770, y: 206), .init(x: 434, y: 813))
        pool(0xEEFFFF, 0.79, 742, 125, 222)
        pool(0x44FEFF, 0.63, 487, 401, 233)
        pool(0x1B4BF1, 0.63, 864, 611, 245)
        pool(0x7976FF, 0.58, 497, 827, 125)
        let arc = CGMutablePath()
        arc.move(to: .init(x: 405, y: 860))
        arc.addCurve(to: .init(x: 856, y: 320), control1: .init(x: 592, y: 790), control2: .init(x: 742, y: 390))
        arc.addLine(to: .init(x: 898, y: 810))
        arc.closeSubpath()
        cropped(arc) {
            linear([color(0xB3FFFF, 0), color(0x66E2FF, 0.52), color(0x7774FF, 0.3)],
                   .init(x: 815, y: 343), .init(x: 431, y: 833))
        }
        rim(right, width: 19, color(0xFFFFFF, 0.45), color(0x507BFF, 0.2))
    }
    rim(right, width: 4, color(0xFFFFFF, 0.97), color(0xD9F2FF, 0.51))
    return context.makeImage()!
}

// A modern icns family stores a PNG per size, including separate retina
// representations. Generate each at its native resolution so small details
// remain crisp in Finder and the system's file-type services aren't needed.
func chunk(_ type: String, data: Data) -> Data {
    var result = Data(type.utf8)
    var size = UInt32(8 + data.count).bigEndian
    withUnsafeBytes(of: &size) { result.append(contentsOf: $0) }
    result.append(data)
    return result
}

var family = Data()
for (tag, pixels) in [("icp4", 16), ("ic11", 32), ("icp5", 32), ("ic12", 64),
                      ("ic07", 128), ("ic13", 256), ("ic08", 256), ("ic14", 512),
                      ("ic09", 512), ("ic10", 1024)] {
    let data = NSMutableData()
    let encoder = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(encoder, icon(dimension: pixels), nil)
    guard CGImageDestinationFinalize(encoder) else { fatalError("Could not encode icon") }
    family.append(chunk(tag, data: data as Data))
}
let result = chunk("icns", data: family)
guard let source = CGImageSourceCreateWithData(result as CFData, nil), CGImageSourceGetCount(source) >= 7 else {
    fatalError("Invalid icon family")
}
try result.write(to: destination, options: .atomic)
