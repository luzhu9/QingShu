import AppKit
import CoreKit

@MainActor enum CaptureClipboard {
    @discardableResult static func writeText(_ text: String, to board: NSPasteboard, ifUnchanged count: Int) -> Bool {
        guard board.changeCount == count, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        board.clearContents(); return board.writeObjects([text as NSString])
    }
    static func writeImage(_ image: CGImage, to board: NSPasteboard) -> Bool {
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png) else { return false }
        board.clearContents(); return board.writeObjects([item])
    }
}

@MainActor final class CaptureModule: NSObject, FeatureModule, NSWindowDelegate {
    let settings: () -> Configuration
    let sourcePID: () -> pid_t
    private var session: CaptureSession?
    private var work: Task<Void, Never>?
    private var pins = [NSPanel]()
    private var result: TextResultPanel?
    init(settings: @escaping () -> Configuration, sourcePID: @escaping () -> pid_t) {
        self.settings = settings; self.sourcePID = sourcePID
    }
    func stop() {
        session?.cancel(); work?.cancel(); work = nil
        result?.close(); for pin in pins { pin.close() }
    }
    func perform(_ command: String) {
        session?.cancel(); work?.cancel(); result?.close()
        if command == "capture.selection" || command == "capture.explain" {
            guard PermissionCenter.accessibilityGranted else { permission(screen: false); return }
            do { translate(try CaptureText.selection(pid: sourcePID()), explain: command == "capture.explain") }
            catch { message(error.localizedDescription) }; return
        }
        if command == "capture.clipboardOCR" {
            let board = NSPasteboard.general
            if board.data(forType: .png) == nil && board.data(forType: .tiff) == nil, board.types?.contains(.string) == true { return }
            guard let image = NSImage(pasteboard: board)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { NSSound.beep(); return }
            recognize(image, translating: false); return
        }
        let mode: CaptureSession.Mode
        switch command { case "capture.edit": mode = .edit; case "capture.copy": mode = .copy; case "capture.ocr": mode = .ocr; case "capture.translate": mode = .translate; default: return }
        guard PermissionCenter.screenCaptureGranted || CGRequestScreenCaptureAccess() else { permission(screen: true); return }
        let returnTo = NSRunningApplication(processIdentifier: sourcePID())
        let session = CaptureSession(mode: mode, output: { [weak self] in self?.receive($0) }, finished: { [weak self] in
            self?.session = nil
            if NSApp.isActive, let returnTo, !returnTo.isTerminated, returnTo != .current { returnTo.activate() }
        }, failed: { [weak self] text in
            if mode == .ocr || mode == .copy { NSSound.beep() } else { self?.message(text) }
        })
        self.session = session; session.start()
    }
    private func receive(_ output: CaptureSession.Output) {
        switch output {
        case let .copy(image): if !CaptureClipboard.writeImage(image, to: .general) { NSSound.beep() }
        case let .pin(image): pin(image)
        case let .ocr(image): recognize(image, translating: false)
        case let .translate(image): recognize(image, translating: true)
        }
    }
    private func recognize(_ image: CGImage, translating: Bool) {
        let board = NSPasteboard.general, change = board.changeCount
        work = Task { [weak self] in
            do {
                let text = try await CaptureText.recognize(image); try Task.checkCancellation()
                if translating { self?.translate(text, explain: false) }
                else { _ = CaptureClipboard.writeText(text, to: board, ifUnchanged: change) }
            } catch where !Task.isCancelled { if translating { self?.message(error.localizedDescription) } else { NSSound.beep() } }
            catch {}
        }
    }
    private func translate(_ source: String, explain: Bool) {
        let config = settings()
        let panel = result ?? TextResultPanel()
        result = panel; panel.delegate = self
        panel.display(title: explain ? "解释一下" : "翻译", text: "正在请求网关…", canCopy: false)
        panel.explain = { [weak self] in self?.work?.cancel(); self?.translate(source, explain: true) }
        panel.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        work = Task { [weak panel] in
            do {
                let text = try await CaptureText.request(source, explain: explain, endpoint: config.gatewayEndpoint, model: config.gatewayModel)
                try Task.checkCancellation(); panel?.display(title: explain ? "解释一下" : "译文", text: text, canCopy: true)
            } catch where !Task.isCancelled { panel?.display(title: "网关请求失败", text: error.localizedDescription, canCopy: false) }
            catch {}
        }
    }
    private func pin(_ image: CGImage) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let available = screen?.visibleFrame.size ?? CGSize(width: 800, height: 600)
        let ratio = min(1 / (screen?.backingScaleFactor ?? 1), available.width * 0.85 / CGFloat(image.width), available.height * 0.85 / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * ratio, height: CGFloat(image.height) * ratio)
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "贴图"; panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false; panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; panel.contentAspectRatio = size
        let view = NSImageView(image: NSImage(cgImage: image, size: size)); view.imageScaling = .scaleProportionallyUpOrDown
        panel.contentView = view; panel.delegate = self; pins.append(panel); panel.center(); panel.orderFrontRegardless()
    }
    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel else { return }
        if panel === result { work?.cancel(); result = nil }
        pins.removeAll { $0 === panel }
    }
    private func permission(screen: Bool) {
        let alert = NSAlert(); alert.messageText = screen ? "截图需要屏幕录制权限" : "划词需要「\(PermissionCenter.controlTitle)」权限"
        alert.informativeText = screen ? "请为当前这份轻枢打开屏幕录制权限。如果 macOS 提示重启，请退出并重开。\n\(Bundle.main.bundleURL.path)" : PermissionCenter.controlInstructions
        alert.addButton(withTitle: "打开系统设置"); alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn { if screen { PermissionCenter.openScreenCapture() } else { PermissionCenter.openAccessibility() } }
    }
    private func message(_ text: String) { let alert = NSAlert(); alert.messageText = text; alert.runModal() }
}

@MainActor private final class TextResultPanel: NSPanel {
    var explain: (() -> Void)?
    private let textView = NSTextView(), copyButton = NSButton(), explainButton = NSButton()
    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 450, height: 260), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        level = .floating; isReleasedWhenClosed = false; hidesOnDeactivate = false; minSize = CGSize(width: 260, height: 150)
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true
        textView.isEditable = false; textView.isSelectable = true; textView.isRichText = false; textView.font = .systemFont(ofSize: 15)
        textView.textContainerInset = NSSize(width: 10, height: 10); textView.autoresizingMask = [.width]; textView.textContainer?.widthTracksTextView = true; scroll.documentView = textView
        copyButton.title = "复制结果"; copyButton.target = self; copyButton.action = #selector(copyResult)
        explainButton.title = "解释一下"; explainButton.target = self; explainButton.action = #selector(runExplain)
        let buttons = NSStackView(views: [explainButton, copyButton]); [explainButton, copyButton].forEach { $0.bezelStyle = .rounded }
        let root = NSView(); contentView = root
        for view in [scroll, buttons] as [NSView] { view.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(view) }
        NSLayoutConstraint.activate([scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor), scroll.topAnchor.constraint(equalTo: root.topAnchor), scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -8), buttons.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12), buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8)])
        center()
    }
    func display(title: String, text: String, canCopy: Bool) { self.title = title; textView.string = text; copyButton.isEnabled = canCopy; explainButton.isEnabled = canCopy && title == "译文" }
    @objc private func runExplain() { explain?() }
    @objc private func copyResult() { let board = NSPasteboard.general; _ = CaptureClipboard.writeText(textView.string, to: board, ifUnchanged: board.changeCount) }
}
