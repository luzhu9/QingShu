import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Geometry uses desktop points, with positive Y up. No AppKit or AX dependencies.
public enum WindowTile: Int, CaseIterable, Sendable {
    case right, upperRight, top, upperLeft, left, lowerLeft, bottom, lowerRight, maximize
    public var title: String { ["右半屏", "右上角", "上半屏", "左上角", "左半屏", "左下角", "下半屏", "右下角", "最大化"][rawValue] }
    /// Inside `center` points of the middle is maximize (the wheel's hole); outside, the nearest of eight directions.
    public static func direction(dx: CGFloat, dy: CGFloat, center: CGFloat = 24) -> Self? {
        guard hypot(dx, dy) >= center else { return .maximize }
        let angle: Double = atan2(Double(dy), Double(dx))
        let index = Int((angle * (4.0 / Double.pi)).rounded())
        return Self(rawValue: (index + 8) % 8)
    }
    public func frame(in area: CGRect) -> CGRect {
        if self == .maximize { return area }
        let x = area.minX + floor(area.width / 2), y = area.minY + floor(area.height / 2)
        let left = [.left, .upperLeft, .lowerLeft].contains(self), right = [.right, .upperRight, .lowerRight].contains(self)
        let top = [.top, .upperLeft, .upperRight].contains(self), bottom = [.bottom, .lowerLeft, .lowerRight].contains(self)
        let a = right ? x : area.minX, b = top ? y : area.minY
        return CGRect(x: a, y: b, width: (left ? x : area.maxX) - a, height: (bottom ? y : area.maxY) - b)
    }
    /// AX and AppKit global coordinates mirror around the primary display's top edge.
    public static func flip(_ rect: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// Direct window commands (no wheel). IDs are stable config keys.
public enum WindowCommands {
    public static let wheel = "window.wheel", center = "window.center", restore = "window.restore"
    public static let tiles: [WindowTile] = [.left, .right, .top, .bottom, .upperLeft, .upperRight, .lowerLeft, .lowerRight, .maximize]
    public static var all: [CommandDescriptor] {
        [.init(wheel, "窗口布局轮盘")] + tiles.map { .init($0.commandID, $0.title) } + [.init(center, "窗口居中"), .init(restore, "恢复窗口原大小")]
    }
    /// Widths (or heights) a repeated half-screen command steps through.
    public static let cycle: [CGFloat] = [1.0 / 2, 1.0 / 3, 2.0 / 3]
}

public extension WindowTile {
    var commandID: String { "window." + ["right", "upperRight", "top", "upperLeft", "left", "lowerLeft", "bottom", "lowerRight", "maximize"][rawValue] }
    init?(commandID: String) { guard let t = Self.allCases.first(where: { $0.commandID == commandID }) else { return nil }; self = t }
    /// Half-screen tiles can cycle through widths; corners and maximize can't.
    var cycles: Bool { [.left, .right, .top, .bottom].contains(self) }

    /// `fraction` is the share of the split axis this tile takes; `gap` is space between windows and screen edges.
    func frame(in area: CGRect, gap: CGFloat, fraction: CGFloat = 0.5) -> CGRect {
        let g = max(0, gap), a = area.insetBy(dx: g, dy: g)
        if self == .maximize { return a }
        let left = [.left, .upperLeft, .lowerLeft].contains(self), right = [.right, .upperRight, .lowerRight].contains(self)
        let top = [.top, .upperLeft, .upperRight].contains(self), bottom = [.bottom, .lowerLeft, .lowerRight].contains(self)
        let fx = left ? fraction : right ? 1 - fraction : 0.5, fy = bottom ? fraction : top ? 1 - fraction : 0.5
        let x = a.minX + floor(a.width * fx), y = a.minY + floor(a.height * fy)
        let x0 = right ? x : a.minX, x1 = left ? x : a.maxX, y0 = top ? y : a.minY, y1 = bottom ? y : a.maxY
        var r = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        let h = floor(g / 2)
        if r.minX > a.minX { r.origin.x += g - h; r.size.width -= g - h }
        if r.maxX < a.maxX { r.size.width -= h }
        if r.minY > a.minY { r.origin.y += g - h; r.size.height -= g - h }
        if r.maxY < a.maxY { r.size.height -= h }
        return r
    }

    /// Next frame for a repeated command: if the window already sits at step i, go to step i+1.
    func nextFrame(current: CGRect, in area: CGRect, gap: CGFloat, cycling: Bool) -> CGRect {
        let steps = cycling && cycles ? WindowCommands.cycle : [0.5]
        let frames = steps.map { frame(in: area, gap: gap, fraction: $0) }
        func near(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.minX - b.minX) < 12 && abs(a.minY - b.minY) < 12 && abs(a.width - b.width) < 24 && abs(a.height - b.height) < 24 }
        guard let i = frames.firstIndex(where: { near($0, current) }) else { return frames[0] }
        return frames[(i + 1) % frames.count]
    }

    static func centered(_ size: CGSize, in area: CGRect, gap: CGFloat = 0) -> CGRect {
        let a = area.insetBy(dx: max(0, gap), dy: max(0, gap))
        let w = min(size.width, a.width), h = min(size.height, a.height)
        return CGRect(x: a.minX + floor((a.width - w) / 2), y: a.minY + floor((a.height - h) / 2), width: w, height: h)
    }
}
