import AppKit

@MainActor final class PanelManager: NSObject, NSWindowDelegate {
    private var panels: [String: NSPanel] = [:]
    func show(_ id: String, make: () -> NSPanel) {
        let panel: NSPanel
        if let existing = panels[id] { panel = existing }
        else {
            panel = make(); panel.delegate = self; panel.isReleasedWhenClosed = false
            panels[id] = panel
            if panel.frame.origin == .zero { panel.center() }
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }
    func close(_ id: String) { panels[id]?.close() }
    func panel(_ id: String) -> NSPanel? { panels[id] }
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let id = panels.first(where: { $0.value === window })?.key else { return }
        panels.removeValue(forKey: id)
    }
}
