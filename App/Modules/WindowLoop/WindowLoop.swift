import AppKit
import CoreKit

@MainActor final class WindowLoop: NSObject, FeatureModule {
    let source: () -> pid_t
    var held = false
    private var target: WindowTarget?, wheel: LayoutWheel?, preview: LandingPreview?
    init(source: @escaping () -> pid_t) { self.source = source }
    func perform(_ command: String) {
        let holdGesture = held; stop()
        guard PermissionCenter.accessibilityGranted else {
            let alert = NSAlert(); alert.messageText = "窗口布局需要「\(PermissionCenter.controlTitle)」权限"; alert.informativeText = PermissionCenter.controlInstructions + "\n不需要屏幕录制权限。"; alert.addButton(withTitle: "打开系统设置"); alert.addButton(withTitle: "取消")
            if alert.runModal() == .alertFirstButtonReturn { PermissionCenter.openAccessibility() }; return
        }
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
        do { try t.apply(tile) } catch { showError(error) }
    }
    private func showError(_ error: Error) { let a = NSAlert(); a.messageText = "未应用窗口布局"; a.informativeText = error.localizedDescription; a.runModal() }
    private func showPreview(_ tile: WindowTile?) {
        guard let tile, let target else { preview?.orderOut(nil); return }
        let rect = tile.frame(in: target.screen.visibleFrame)
        let p = preview ?? LandingPreview(rect: rect); preview = p; p.present(rect)
    }
    func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self); NotificationCenter.default.removeObserver(self)
        wheel?.close(); preview?.close(); wheel = nil; preview = nil; target = nil; held = false
    }
}
