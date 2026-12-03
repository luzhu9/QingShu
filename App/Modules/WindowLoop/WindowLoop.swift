import AppKit
import CoreKit

@MainActor final class WindowLoop: NSObject, FeatureModule {
    let source: () -> pid_t, settings: () -> Configuration
    var held = false
    private var target: WindowTarget?, wheel: LayoutWheel?, preview: LandingPreview?
    /// Frames before the first layout, per window, for 「恢复窗口原大小」.
    private var original: [(window: AXUIElement, frame: CGRect)] = []
    init(source: @escaping () -> pid_t, settings: @escaping () -> Configuration) { self.source = source; self.settings = settings }
    private var gap: CGFloat { CGFloat(settings().windowGap) }
    func perform(_ command: String) {
        let holdGesture = held; stop()
        guard PermissionCenter.accessibilityGranted else {
            let alert = NSAlert(); alert.messageText = "窗口布局需要「\(PermissionCenter.controlTitle)」权限"; alert.informativeText = PermissionCenter.controlInstructions + "\n不需要屏幕录制权限。"; alert.addButton(withTitle: "打开系统设置"); alert.addButton(withTitle: "取消")
            if alert.runModal() == .alertFirstButtonReturn { PermissionCenter.openAccessibility() }; return
        }
        if command != WindowCommands.wheel { return runDirect(command) }
        do {
            let target = try WindowTarget(pid: source()); self.target = target
            let mouse = NSEvent.mouseLocation, screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? target.screen
            let panel = LayoutWheel(near: mouse, on: screen, held: holdGesture); wheel = panel; held = holdGesture
            panel.onSelect = { [weak self] in self?.showPreview($0) }; panel.onFinish = { [weak self] in self?.finish($0) }
            let ws = NSWorkspace.shared.notificationCenter
            ws.addObserver(self, selector: #selector(activated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
            ws.addObserver(self, selector: #selector(cancel), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(cancel), name: NSApplication.didChangeScreenParametersNotification, object: nil)
            panel.start()
        } catch { stop(); showError(error) }
    }
    func releaseGesture() { guard held, let wheel else { return }; wheel.updatePointer(); finish(wheel.face.selection) }
    func cancelGesture() { if held { stop() } }
    @objc private func activated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.processIdentifier != target?.pid, app != .current else { return }; stop()
    }
    @objc private func cancel() { stop() }
    private func finish(_ tile: WindowTile?) {
        let t = target; stop(); guard let t, let tile else { return }
        if let front = NSWorkspace.shared.frontmostApplication, front != .current && front.processIdentifier != t.pid { return }
        do { try place(t, tile.frame(in: t.screen.visibleFrame, gap: gap)) } catch { showError(error) }
    }
    private func runDirect(_ command: String) {
        do {
            let t = try WindowTarget(pid: source()), area = t.screen.visibleFrame, current = try t.currentFrame()
            if command == WindowCommands.restore {
                guard let i = original.firstIndex(where: { CFEqual($0.window, t.window) }) else { NSSound.beep(); return }
                try t.apply(original[i].frame); original.remove(at: i)
            } else if command == WindowCommands.center {
                try place(t, WindowTile.centered(current.size, in: area, gap: gap))
            } else if let tile = WindowTile(commandID: command) {
                try place(t, tile.nextFrame(current: current, in: area, gap: gap, cycling: settings().windowCycle))
            }
        } catch { showError(error) }
    }
    /// Remembers the pre-layout frame once, then moves the window.
    private func place(_ t: WindowTarget, _ rect: CGRect) throws {
        let before = try t.currentFrame()
        try t.apply(rect)
        if !original.contains(where: { CFEqual($0.window, t.window) }) {
            original.append((t.window, before)); if original.count > 30 { original.removeFirst() }
        }
    }
    private func showError(_ error: Error) { let a = NSAlert(); a.messageText = "未应用窗口布局"; a.informativeText = error.localizedDescription; a.runModal() }
    private func showPreview(_ tile: WindowTile?) {
        guard let tile, let target else { preview?.orderOut(nil); return }
        let rect = tile.frame(in: target.screen.visibleFrame, gap: gap)
        let p = preview ?? LandingPreview(rect: rect); preview = p; p.present(rect)
    }
    func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self); NotificationCenter.default.removeObserver(self)
        wheel?.close(); preview?.close(); wheel = nil; preview = nil; target = nil; held = false
    }
}
