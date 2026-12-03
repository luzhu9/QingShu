import AppKit

/// Selection and marks use AppKit points with the origin at the bottom left.
enum CaptureRaster {
    enum Tool: Int, CaseIterable { case rectangle, ellipse, arrow, pen, text, mosaic }
    /// Annotation colours offered in the toolbar: red, yellow, blue, white.
    static let palette: [NSColor] = [
        NSColor(srgbRed: 1, green: 0.22, blue: 0.13, alpha: 1), NSColor(srgbRed: 1, green: 0.8, blue: 0.1, alpha: 1),
        NSColor(srgbRed: 0.1, green: 0.5, blue: 1, alpha: 1), .white
    ]
    static let textSize: CGFloat = 18
    struct Mark {
        let tool: Tool
        let start: CGPoint
        let end: CGPoint
        var points: [CGPoint] = []          // freehand pen
        var text = ""                        // text tool, drawn with its top-left at `start`
        var color: NSColor = palette[0]
        var rect: CGRect { CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y).standardized }
        var isVisible: Bool {
            switch tool {
            case .text: return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .pen: return points.count >= 2
            default: return hypot(end.x - start.x, end.y - start.y) >= 2
            }
        }
    }

    static func textAttributes(_ color: NSColor) -> [NSAttributedString.Key: Any] {
        let shadow = NSShadow(); shadow.shadowColor = NSColor.black.withAlphaComponent(0.35); shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        return [.font: NSFont.systemFont(ofSize: textSize, weight: .semibold), .foregroundColor: color, .shadow: shadow]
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
        for mark in marks {
            ctx.setStrokeColor(mark.color.usingColorSpace(.sRGB)?.cgColor ?? mark.color.cgColor)
            switch mark.tool {
            case .rectangle: ctx.stroke(mark.rect)
            case .ellipse: ctx.strokeEllipse(in: mark.rect)
            case .pen:
                guard let first = mark.points.first else { continue }
                ctx.move(to: first); mark.points.dropFirst().forEach { ctx.addLine(to: $0) }; ctx.strokePath()
            case .text:
                let text = NSAttributedString(string: mark.text, attributes: textAttributes(mark.color))
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                let height = text.boundingRect(with: CGSize(width: 10_000, height: 10_000), options: [.usesLineFragmentOrigin]).height
                text.draw(at: CGPoint(x: mark.start.x, y: mark.start.y - height))
                NSGraphicsContext.restoreGraphicsState()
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
