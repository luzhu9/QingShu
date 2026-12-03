import AppKit
import ApplicationServices
import CoreKit

struct LayoutError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Pins one AX window at invocation. Never searches by window title or reads its content.
@MainActor final class WindowTarget {
    let app: AXUIElement, window: AXUIElement, pid: pid_t
    let screen: NSScreen, primaryTop: CGFloat
    init(pid: pid_t) throws {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { throw LayoutError("请先切到要排列的应用窗口。") }
        self.pid = pid; app = AXUIElementCreateApplication(pid); AXUIElementSetMessagingTimeout(app, 0.35)
        window = try Self.focused(app)
        guard Self.attribute(window, kAXSubroleAttribute as CFString) as? String == kAXStandardWindowSubrole as String,
              Self.attribute(window, "AXFullScreen" as CFString) as? Bool != true else { throw LayoutError("此窗口不支持布局。请退出全屏，或选择普通窗口。") }
        for key in [kAXPositionAttribute, kAXSizeAttribute] {
            var writable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(window, key as CFString, &writable) == .success, writable.boolValue else { throw LayoutError("这个窗口不允许移动或调整大小。") }
        }
        let rect = try Self.frame(window)
        guard let primary = NSScreen.screens.first else { throw LayoutError("未找到显示器。") }; primaryTop = primary.frame.maxY
        let frame = WindowTile.flip(rect, primaryTop: primary.frame.maxY)
        func overlap(_ s: NSScreen) -> CGFloat { let r = s.frame.intersection(frame); return r.isNull ? 0 : r.width * r.height }
        guard let screen = NSScreen.screens.max(by: { overlap($0) < overlap($1) }), overlap(screen) > 0 else { throw LayoutError("目标窗口不在当前显示器上。") }; self.screen = screen
    }
    static func attribute(_ el: AXUIElement, _ key: CFString) -> CFTypeRef? {
        var value: CFTypeRef?; guard AXUIElementCopyAttributeValue(el, key, &value) == .success else { return nil }; return value
    }
    static func focused(_ app: AXUIElement) throws -> AXUIElement {
        guard let value = attribute(app, kAXFocusedWindowAttribute as CFString), CFGetTypeID(value) == AXUIElementGetTypeID() else { throw LayoutError("没有可排列的前台窗口。") }; return value as! AXUIElement
    }
    static func frame(_ window: AXUIElement) throws -> CGRect {
        var p = CGPoint.zero, s = CGSize.zero
        guard let a = attribute(window, kAXPositionAttribute as CFString), CFGetTypeID(a) == AXValueGetTypeID(), AXValueGetValue(a as! AXValue, .cgPoint, &p),
              let b = attribute(window, kAXSizeAttribute as CFString), CFGetTypeID(b) == AXValueGetTypeID(), AXValueGetValue(b as! AXValue, .cgSize, &s), s.width > 0, s.height > 0 else { throw LayoutError("无法读取窗口位置或大小。") }; return CGRect(origin: p, size: s)
    }
    /// Current window frame in AppKit coordinates (Y up).
    func currentFrame() throws -> CGRect { WindowTile.flip(try Self.frame(window), primaryTop: primaryTop) }
    /// `rect` is in AppKit coordinates.
    func apply(_ rect: CGRect) throws {
        guard CFEqual(try Self.focused(app), window), Self.attribute(window, "AXFullScreen" as CFString) as? Bool != true else { throw LayoutError("目标窗口已切换，本次布局已取消。") }
        let old = try Self.frame(window)
        let target = WindowTile.flip(rect, primaryTop: primaryTop)
        func size(_ s: CGSize) -> Bool { var value = s; guard let ax = AXValueCreate(.cgSize, &value) else { return false }; return AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, ax) == .success }
        func position(_ p: CGPoint) -> Bool { var value = p; guard let ax = AXValueCreate(.cgPoint, &value) else { return false }; return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, ax) == .success }
        guard size(target.size) else { throw LayoutError("应用拒绝了窗口大小调整。") }
        guard position(target.origin) else { _ = size(old.size); _ = position(old.origin); throw LayoutError("应用拒绝了窗口移动。") }
        // Some apps clamp size while the window still sits at its old origin; set size once more after moving.
        _ = size(target.size)
    }
}
