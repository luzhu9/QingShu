import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Geometry uses desktop points, with positive Y up. No AppKit or AX dependencies.
public enum WindowTile: Int, CaseIterable, Sendable {
    case right, upperRight, top, upperLeft, left, lowerLeft, bottom, lowerRight, maximize
    public var title: String { ["右半屏", "右上角", "上半屏", "左上角", "左半屏", "左下角", "下半屏", "右下角", "最大化"][rawValue] }
    public static func direction(dx: CGFloat, dy: CGFloat) -> Self? {
        guard hypot(dx, dy) >= 42 else { return .maximize }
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
