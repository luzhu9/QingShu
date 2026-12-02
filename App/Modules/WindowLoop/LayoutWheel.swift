import AppKit
import CoreKit

@MainActor final class WheelFace: NSView {
    var selection: WindowTile? { didSet { if selection != oldValue { needsDisplay = true } } }
    // Compact ring: about 85pt across with a 48pt hole.
    static let radius: CGFloat = 43
    static let innerRadius: CGFloat = 24
    static let panelRadius: CGFloat = 56 // ring plus room for the window shadow
    private var fromAngle = 0.0, toAngle = 0.0, started = -1000.0
    func angle(at t: Double) -> Double {
        let progress = min(1, max(0, (t-started)/0.095))
        return fromAngle + (toAngle-fromAngle)*(1-pow(1-progress, 3))
    }
    func rotate(from old: WindowTile?, to new: WindowTile?) {
        guard let new, new != .maximize else { needsDisplay = true; return }
        let now = ProcessInfo.processInfo.systemUptime, dest = Double(new.rawValue)*45
        fromAngle = (old == nil || old == .maximize || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) ? dest : angle(at: now)
        var delta = (dest-fromAngle).truncatingRemainder(dividingBy: 360); if delta > 180 { delta -= 360 }; if delta < -180 { delta += 360 }
        toAngle = fromAngle + delta; started = now; needsDisplay = true
    }
    func animateIfNeeded() { if ProcessInfo.processInfo.systemUptime-started < 0.13 { needsDisplay = true } }
    let held: Bool
    init(held: Bool) { self.held = held; super.init(frame: CGRect(x: 0, y: 0, width: 2*Self.panelRadius, height: 2*Self.panelRadius)); setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("窗口布局轮盘") }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let outer = Self.radius, inner = Self.innerRadius
        func circle(_ radius: CGFloat) -> NSBezierPath {
            NSBezierPath(ovalIn: CGRect(x: c.x-radius, y: c.y-radius, width: 2*radius, height: 2*radius))
        }
        let ring = circle(outer); ring.append(circle(inner)); ring.windingRule = .evenOdd
        NSColor(white: 0.155, alpha: 0.98).setFill(); ring.fill()
        NSColor(white: 0, alpha: 0.35).setStroke(); ring.lineWidth = 1; ring.stroke()
        // One accent gradient for every selected state, lighter on top like a lit surface.
        let accent = NSGradient(starting: NSColor(srgbRed: 0.12, green: 0.53, blue: 1.0, alpha: 1),
                                ending: NSColor(srgbRed: 0.02, green: 0.37, blue: 0.86, alpha: 1))!
        if let selection {
            if selection == .maximize {
                // Center = whole window: fill the entire ring.
                accent.draw(in: ring, angle: -90)
            } else {
                let deg = angle(at: ProcessInfo.processInfo.systemUptime)
                let sector = NSBezierPath(); sector.appendArc(withCenter: c, radius: outer, startAngle: deg-22.5, endAngle: deg+22.5); sector.appendArc(withCenter: c, radius: inner, startAngle: deg+22.5, endAngle: deg-22.5, clockwise: true); sector.close()
                accent.draw(in: sector, angle: -90)
            }
        }
    }
}

@MainActor final class LayoutWheel: NSPanel {
    let face: WheelFace
    let anchor: CGPoint
    private let held: Bool
    private var timer: Timer?
    var onSelect: ((WindowTile?) -> Void)?
    var onFinish: ((WindowTile?) -> Void)?
    init(near mouse: CGPoint, on screen: NSScreen, held: Bool) {
        self.held = held; face = WheelFace(held: held)
        let frame = screen.visibleFrame, r = WheelFace.panelRadius
        let center = CGPoint(x: max(frame.minX + r, min(frame.maxX - r, mouse.x)), y: max(frame.minY + r, min(frame.maxY - r, mouse.y)))
        anchor = held ? mouse : center
        super.init(contentRect: CGRect(x: center.x-r, y: center.y-r, width: 2*r, height: 2*r), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false; backgroundColor = .clear; hasShadow = true; level = .popUpMenu; hidesOnDeactivate = false; isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; contentView = face
        setAccessibilityLabel("窗口布局"); becomesKeyOnlyIfNeeded = false
    }
    override var canBecomeKey: Bool { !held }
    private var last: CGPoint?
    func start() {
        if held { orderFrontRegardless() } else { makeKeyAndOrderFront(nil) }
        last = NSEvent.mouseLocation
        if held { choose(.maximize) }
        let t = Timer(timeInterval: 1.0/45, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.updatePointer(); self?.face.animateIfNeeded() } }
        timer = t; RunLoop.main.add(t, forMode: .common)
    }
    func updatePointer() {
        let p = NSEvent.mouseLocation; guard last != p else { return }; last = p
        let dx = p.x-anchor.x, dy = p.y-anchor.y
        choose(!held && hypot(dx,dy) > WheelFace.radius ? nil : WindowTile.direction(dx: dx, dy: dy, center: WheelFace.innerRadius))
    }
    func choose(_ tile: WindowTile?) { guard face.selection != tile else { return }; let previous = face.selection; face.rotate(from: previous, to: tile); face.selection = tile
        if previous != nil && tile != nil { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        face.setAccessibilityValue(tile?.title ?? "未选择"); onSelect?(tile) }
    override func sendEvent(_ event: NSEvent) {
        if !held && event.type == .leftMouseDown {
            let p = event.locationInWindow; let dx = p.x-face.bounds.midX, dy = p.y-face.bounds.midY
            onFinish?(hypot(dx,dy) <= WheelFace.radius ? WindowTile.direction(dx: dx, dy: dy, center: WheelFace.innerRadius) : nil); return
        }
        if event.type == .keyDown {
            switch event.keyCode {
            case 53: onFinish?(nil)
            case 36, 76: onFinish?(face.selection)
            case 123: choose(.left); case 124: choose(.right); case 125: choose(.bottom); case 126: choose(.top)
            case 48: let step = event.modifierFlags.contains(.shift) ? 8 : 1; choose(WindowTile(rawValue: ((face.selection?.rawValue ?? 0) + step) % 9))
            default: super.sendEvent(event)
            }; return
        }; super.sendEvent(event)
    }
    override func resignKey() { super.resignKey(); if !held && isVisible { onFinish?(nil) } }
    override func close() { timer?.invalidate(); timer = nil; onSelect = nil; onFinish = nil; super.close() }
}
