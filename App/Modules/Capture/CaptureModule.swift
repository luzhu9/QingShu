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
        case let .save(image): save(image)
        }
    }

    /// Saves next to the user's macOS screenshots (System screenshot location, else Desktop). Never overwrites.
    private func save(_ image: CGImage) {
        let custom = (UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location") as NSString?)?.expandingTildeInPath
        var folder = custom.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir) || !isDir.boolValue {
            folder = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = "轻枢截图 \(f.string(from: Date()))"
        var url = folder.appendingPathComponent(base + ".png"), n = 2
        while FileManager.default.fileExists(atPath: url.path) { url = folder.appendingPathComponent("\(base) \(n).png"); n += 1 }
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
              (try? png.write(to: url, options: .withoutOverwriting)) != nil else { NSSound.beep(); return }
        NSSound(named: "Pop")?.play()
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
        let config = settings(), endpoint = config.gatewayEndpoint, model = config.gatewayModel
        let panel = result ?? TextResultPanel()
        result = panel; panel.delegate = self
        panel.display(title: explain ? "解释一下" : "翻译", text: "正在翻译…", canCopy: false)
        panel.explain = { [weak self] in self?.work?.cancel(); self?.translate(source, explain: true) }
        panel.orderFrontRegardless(); panel.makeKey()
        work = Task { [weak panel] in
            do {
                guard let route = await TranslateRoute.resolve(endpoint: endpoint, model: model) else {
                    throw CaptureIssue("还没有可用的翻译方式。请打开 Magpie，或在「设置 → 截图与 OCR」填写一个 AI 接口。")
                }
                let text = try await route.translate(source, explain: explain)
                try Task.checkCancellation(); panel?.display(title: explain ? "解释一下" : "译文", text: text, canCopy: true)
            } catch where !Task.isCancelled { panel?.display(title: "没有完成", text: error.localizedDescription, canCopy: false) }
            catch {}
        }
    }
    private func pin(_ image: CGImage) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let panel = PinPanel(image: image, on: screen)
        panel.delegate = self; pins.append(panel); panel.show()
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

/// Floating result card: no title bar. Status on the left, icon buttons on the right,
/// drag anywhere on the background to move, Esc closes.
@MainActor private final class TextResultPanel: NSPanel {
    var explain: (() -> Void)?
    private let textView = NSTextView(), status = NSTextField(labelWithString: "")
    private var copyButton: ToolbarButton!, explainButton: ToolbarButton!
    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 460, height: 260), styleMask: [.borderless, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating; isReleasedWhenClosed = false; hidesOnDeactivate = false; minSize = CGSize(width: 280, height: 150)
        isMovableByWindowBackground = true; backgroundColor = .clear; isOpaque = false; hasShadow = true; animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)
        let card = NSVisualEffectView()
        card.material = .hudWindow; card.state = .active; card.blendingMode = .behindWindow
        card.wantsLayer = true; card.layer?.cornerRadius = 12; card.layer?.masksToBounds = true
        card.layer?.borderWidth = 0.5; card.layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        contentView = card

        status.font = .systemFont(ofSize: 12, weight: .medium); status.textColor = .secondaryLabelColor
        explainButton = ToolbarButton(icon: .explain, tip: "解释一下") { [weak self] in self?.explain?() }
        copyButton = ToolbarButton(icon: .copy, tip: "复制结果  ⌘C") { [weak self] in self?.copyResult() }
        let close = ToolbarButton(icon: .cancel, tip: "关闭  Esc") { [weak self] in self?.close() }
        let buttons = NSStackView(views: [explainButton, copyButton, close]); buttons.spacing = 2

        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.drawsBackground = false; scroll.scrollerStyle = .overlay
        textView.isEditable = false; textView.isSelectable = true; textView.isRichText = false; textView.drawsBackground = false
        textView.font = .systemFont(ofSize: 15); textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 12, height: 4); textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true; scroll.documentView = textView

        for view in [status, buttons, scroll] as [NSView] { view.translatesAutoresizingMaskIntoConstraints = false; card.addSubview(view) }
        NSLayoutConstraint.activate([
            status.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            status.centerYAnchor.constraint(equalTo: buttons.centerYAnchor),
            buttons.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            buttons.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: buttons.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10)
        ])
        center()
    }
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { close() }
        else if event.keyCode == 8, event.modifierFlags.contains(.command), copyButton.isEnabled { copyResult() }
        else { super.keyDown(with: event) }
    }
    func display(title: String, text: String, canCopy: Bool) {
        status.stringValue = title; textView.string = text
        copyButton.isEnabled = canCopy; explainButton.isEnabled = canCopy && title == "译文"
        status.textColor = title == "没有完成" ? NSColor.systemOrange : .secondaryLabelColor
    }
    private func copyResult() {
        let board = NSPasteboard.general
        if CaptureClipboard.writeText(textView.string, to: board, ifUnchanged: board.changeCount) { status.stringValue = "已复制" }
    }
}

/// A screenshot stuck on screen: just the image, no title bar. Drag to move, scroll to zoom,
/// Esc (or right-click → 关闭) to close. Stays above other windows.
@MainActor final class PinPanel: NSPanel {
    private let image: CGImage
    private let natural: CGSize
    private var scale: CGFloat = 1
    init(image: CGImage, on screen: NSScreen?) {
        self.image = image
        let backing = screen?.backingScaleFactor ?? 2
        let available = screen?.visibleFrame.size ?? CGSize(width: 800, height: 600)
        let points = CGSize(width: CGFloat(image.width) / backing, height: CGFloat(image.height) / backing)
        let fit = min(1, available.width * 0.85 / points.width, available.height * 0.85 / points.height)
        natural = points
        scale = fit
        let size = CGSize(width: points.width * fit, height: points.height * fit)
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false; hidesOnDeactivate = false; level = .floating
        isMovableByWindowBackground = true; hasShadow = true; backgroundColor = .clear; isOpaque = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = DragImageView(image: NSImage(cgImage: image, size: points))
        view.imageScaling = .scaleProportionallyUpOrDown
        view.wantsLayer = true; view.layer?.cornerRadius = 4; view.layer?.masksToBounds = true
        view.layer?.borderWidth = 0.5; view.layer?.borderColor = NSColor(white: 0.5, alpha: 0.5).cgColor
        contentView = view
        let menu = NSMenu()
        menu.addItem(withTitle: "复制图片", action: #selector(copyImage), keyEquivalent: "c").target = self
        menu.addItem(withTitle: "原始大小", action: #selector(actualSize), keyEquivalent: "0").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "关闭", action: #selector(closePin), keyEquivalent: "").target = self
        view.menu = menu
        setAccessibilityLabel("贴图，按 Esc 关闭")
    }
    override var canBecomeKey: Bool { true }

    func show() {
        center(); orderFrontRegardless(); makeKey()
    }

    // Esc closes the focused pin; nothing else does.
    override func cancelOperation(_ sender: Any?) { close() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { close() }
        else if event.keyCode == 8, event.modifierFlags.contains(.command) { copyImage() }
        else { super.keyDown(with: event) }
    }

    /// Scroll to zoom around the pointer, 20 %–400 %.
    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 200 : event.scrollingDeltaY / 20
        zoom(to: min(4, max(0.2, scale * (1 + delta))), around: NSEvent.mouseLocation)
    }
    @objc private func actualSize() { zoom(to: 1, around: CGPoint(x: frame.midX, y: frame.midY)) }
    private func zoom(to newScale: CGFloat, around anchor: CGPoint) {
        guard abs(newScale - scale) > 0.001 else { return }
        let old = frame, ratio = newScale / scale
        let size = CGSize(width: natural.width * newScale, height: natural.height * newScale)
        let origin = CGPoint(x: anchor.x - (anchor.x - old.minX) * ratio, y: anchor.y - (anchor.y - old.minY) * ratio)
        scale = newScale
        setFrame(CGRect(origin: origin, size: size), display: true)
    }
    @objc private func copyImage() { _ = CaptureClipboard.writeImage(image, to: .general) }
    @objc private func closePin() { close() }
}

/// Image view that moves its window when dragged (a plain NSImageView swallows the drag).
@MainActor final class DragImageView: NSImageView {
    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.performDrag(with: event)
    }
    override var mouseDownCanMoveWindow: Bool { true }
}
