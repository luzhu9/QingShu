import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// One vector master, drawn on a 100 × 100 grid (origin bottom-left).
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let set = root.appendingPathComponent("QingShu.iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
func color(_ rgb: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
}
func render(_ pixels: Int, _ url: URL, menu: Bool = false) throws {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let k = CGFloat(pixels) / 100
    ctx.scaleBy(x: k, y: k)
    if !menu {
        ctx.setFillColor(color(0x20565C)) // deep enamel
        ctx.addPath(CGPath(roundedRect: CGRect(x: 5, y: 5, width: 90, height: 90), cornerWidth: 21, cornerHeight: 21, transform: nil))
        ctx.fillPath()
    }
    ctx.translateBy(x: 50, y: 50)
    if menu { ctx.scaleBy(x: 1.36, y: 1.36) }
    ctx.rotate(by: .pi / 6)
    ctx.setLineCap(.round)
    ctx.setStrokeColor(menu ? color(0) : color(0x9DE5D5)) // sea-glass teeth
    ctx.setLineWidth(menu ? 8 : 7)
    let teeth: [(CGFloat, CGFloat)] = [(-6,-18), (8,-19), (22,-16)]
    for (x, bottom) in teeth {
        ctx.move(to: CGPoint(x: x, y: 8)); ctx.addLine(to: CGPoint(x: x, y: bottom)); ctx.strokePath()
    }
    ctx.setLineWidth(12)
    ctx.move(to: CGPoint(x: -25, y: 10)); ctx.addLine(to: CGPoint(x: 23, y: 10)); ctx.strokePath()
    ctx.setFillColor(menu ? color(0) : color(0xF7D48B)) // brass pivot
    ctx.fillEllipse(in: CGRect(x: -32, y: 3, width: 14, height: 14))
    if !menu {
        ctx.setFillColor(color(0x20565C)); ctx.fillEllipse(in: CGRect(x: -27.5, y: 7.5, width: 5, height: 5))
    }
    guard let image = ctx.makeImage(), let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
}
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        try render(size * scale, set.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
try render(76, root.appendingPathComponent("MenuMark.png"), menu: true)
