import AppKit

/// A single click-through panel. WindowServer supplies the live backdrop; no screen capture.
@MainActor final class LandingPreview: NSPanel {
    let backdrop = NSVisualEffectView()
    let outline = NSView()
    init(rect: CGRect) {
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating; isOpaque = false; backgroundColor = .clear; hasShadow = false
        ignoresMouseEvents = true; hidesOnDeactivate = false; isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let root = NSView(frame: CGRect(origin: .zero, size: rect.size)); contentView = root
        root.wantsLayer = true; root.layer?.cornerRadius = 9; root.layer?.masksToBounds = true
        backdrop.appearance = NSAppearance(named: .darkAqua); backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow; backdrop.state = .active
        backdrop.alphaValue = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 0 : 0.65
        for v in [backdrop, outline] { v.frame = root.bounds; v.autoresizingMask = [.width, .height]; root.addSubview(v) }
        outline.wantsLayer = true; outline.layer?.cornerRadius = 9
        let tint: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 0.85 : 0.16
        outline.layer?.backgroundColor = NSColor(white: 0.11, alpha: tint).cgColor
        outline.layer?.borderWidth = 2; outline.layer?.borderColor = NSColor(srgbRed: 0.12, green: 0.51, blue: 1, alpha: 1).cgColor
        setAccessibilityElement(false)
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    func present(_ rect: CGRect) { setFrame(rect, display: true); orderFrontRegardless() }
}
