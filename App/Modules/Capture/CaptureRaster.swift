import AppKit

/// Selection and marks use AppKit points with the origin at the bottom left.
enum CaptureRaster {
    enum Tool: Int { case arrow, rectangle, mosaic }
    struct Mark {
        let tool: Tool
        let start: CGPoint
        let end: CGPoint
        var rect: CGRect { CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y).standardized }
    }

    static func crop(_ image: CGImage, rect: CGRect, in size: CGSize) -> CGImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let clipped = rect.intersection(CGRect(origin: .zero, size: size))
        guard !clipped.isEmpty else { return nil }
        let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
        return image.cropping(to: CGRect(x: clipped.minX * sx, y: (size.height - clipped.maxY) * sy,
                                         width: clipped.width * sx, height: clipped.height * sy).integral)
    }

    private static func bitmap(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func compose(_ image: CGImage, size: CGSize, marks: [Mark]) -> CGImage? {
        guard !marks.isEmpty else { return image }
        guard size.width > 0, size.height > 0, let ctx = bitmap(image.width, image.height) else { return nil }
        ctx.scaleBy(x: CGFloat(image.width) / size.width, y: CGFloat(image.height) / size.height)
        ctx.draw(image, in: CGRect(origin: .zero, size: size))
        ctx.setLineWidth(3); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.setStrokeColor(red: 1, green: 0.22, blue: 0.13, alpha: 1)
        for mark in marks {
            switch mark.tool {
            case .rectangle: ctx.stroke(mark.rect)
            case .arrow:
                let angle = atan2(mark.end.y - mark.start.y, mark.end.x - mark.start.x)
                let length = min(14, hypot(mark.end.x - mark.start.x, mark.end.y - mark.start.y) * 0.45)
                ctx.move(to: mark.start); ctx.addLine(to: mark.end)
                for side in [-0.52, 0.52] {
                    ctx.move(to: mark.end)
                    ctx.addLine(to: CGPoint(x: mark.end.x - length * cos(angle + side), y: mark.end.y - length * sin(angle + side)))
                }
                ctx.strokePath()
            case .mosaic:
                let box = mark.rect.intersection(CGRect(origin: .zero, size: size))
                guard !box.isEmpty else { continue }
                guard let current = ctx.makeImage(), let part = crop(current, rect: box, in: size),
                      let small = bitmap(max(1, Int(box.width / 12)), max(1, Int(box.height / 12))) else { return nil }
                small.interpolationQuality = .high
                small.draw(part, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
                guard let pixels = small.makeImage() else { return nil }
                ctx.saveGState(); ctx.interpolationQuality = .none; ctx.draw(pixels, in: box); ctx.restoreGState()
            }
        }
        return ctx.makeImage()
    }
}
