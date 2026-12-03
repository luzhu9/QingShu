import AppKit
import CoreKit
import ImageIO
import UniformTypeIdentifiers

@MainActor func runChecks() throws {
    let app = NSApplication.shared; app.setActivationPolicy(.accessory); app.finishLaunching()
    let screen = NSScreen.main!
    weak var released: LayoutWheel?
    try autoreleasepool {
        let w = LayoutWheel(near: CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY), on: screen, held: false)
        released = w
        var applied: [WindowTile?] = [], selected: [WindowTile?] = []
        w.onFinish = { applied.append($0) }; w.onSelect = { selected.append($0) }
        let c = CGPoint(x: w.face.bounds.midX, y: w.face.bounds.midY)
        for tile in WindowTile.allCases {
            let angle = CGFloat(tile.rawValue) * .pi / 4
            let r: CGFloat = tile == .maximize ? 0 : (WheelFace.radius + WheelFace.innerRadius) / 2
            let point = CGPoint(x: c.x + cos(angle)*r, y: c.y + sin(angle)*r)
            let mouse = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            w.sendEvent(mouse); precondition(applied.last! == tile)
        }
        w.choose(.upperRight); w.choose(.upperRight); precondition(selected.count == 1)
        @MainActor func key(_ k: UInt16) { w.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: k)!) }
        key(36); precondition(applied.last! == .upperRight); key(53); precondition(applied.last! == nil)
        let view = w.face; let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/window-check/wheel.png")); w.close()
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.06)); precondition(released == nil)
    let rect = WindowTile.upperRight.frame(in: screen.visibleFrame)
    let preview = LandingPreview(rect: rect)
    precondition(preview.frame == rect && preview.ignoresMouseEvents && !preview.canBecomeKey)
    precondition(preview.backdrop.blendingMode == .behindWindow && preview.backdrop.material == .hudWindow)
    precondition(preview.outline.layer?.borderWidth == 2)
    preview.setFrame(WindowTile.maximize.frame(in: screen.visibleFrame), display: false)
    precondition(preview.outline.frame == preview.contentView!.bounds && preview.backdrop.frame == preview.contentView!.bounds)
    preview.close()
    if let path = ProcessInfo.processInfo.environment["QINGSHU_WHEEL_PREVIEW"] {
        // Render only this synthetic wheel; no desktop pixels or other windows.
        let view = WheelFace(held: true), count = 85
        let host = NSPanel(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: true); host.isReleasedWhenClosed = false; host.contentView = view
        let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.gif.identifier as CFString, count, nil)!
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for i in 0..<count {
            let theta = Double(max(0,i-10)) * 2 * Double.pi / 64
            let r: CGFloat = i < 10 || i >= 75 ? 0 : 80
            let tile = WindowTile.direction(dx: r*cos(theta), dy: r*sin(theta))!
            if tile != view.selection { view.rotate(from: view.selection, to: tile); view.selection = tile }
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!; view.cacheDisplay(in: view.bounds, to: rep)
            CGImageDestinationAddImage(dest, rep.cgImage!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.04]] as CFDictionary)
            RunLoop.current.run(until: Date().addingTimeInterval(0.04))
        }
        precondition(CGImageDestinationFinalize(dest)); host.close()
    }
    print("PASS: nine wheel click targets, selection deduplication, confirm/cancel, HUD rendering and release")
}
try runChecks()
