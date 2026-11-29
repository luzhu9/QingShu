import AppKit
import ScreenCaptureKit

@MainActor final class CaptureSession {
    enum Mode { case edit, copy, ocr, translate }
    enum Output { case copy(CGImage), pin(CGImage), ocr(CGImage), translate(CGImage), save(CGImage) }
    private let mode: Mode
    private let output: (Output) -> Void
    private let finished: () -> Void
    private let failed: (String) -> Void
    private var panels = [NSPanel]()
    private var task: Task<Void, Never>?
    private var ended = false
    init(mode: Mode, output: @escaping (Output) -> Void, finished: @escaping () -> Void, failed: @escaping (String) -> Void) {
        self.mode = mode; self.output = output; self.finished = finished; self.failed = failed
    }

    func start() {
        NotificationCenter.default.addObserver(self, selector: #selector(screenLayoutChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                try Task.checkCancellation()
                let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
                for screen in NSScreen.screens {
                    guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32,
                          let display = content.displays.first(where: { $0.displayID == id }) else { continue }
                    let filter = SCContentFilter(display: display, excludingWindows: [])
                    let config = SCStreamConfiguration()
                    config.width = Int((screen.frame.width * CGFloat(filter.pointPixelScale)).rounded())
                    config.height = Int((screen.frame.height * CGFloat(filter.pointPixelScale)).rounded())
                    config.showsCursor = false
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    try Task.checkCancellation()
                    let displayBounds = CGDisplayBounds(id)
                    let boxes: [CGRect] = windows.compactMap { info in
                        guard info[kCGWindowLayer as String] as? Int == 0,
                              let dict = info[kCGWindowBounds as String] as? NSDictionary,
                              let rect = CGRect(dictionaryRepresentation: dict), rect.intersects(displayBounds) else { return nil }
                        return CGRect(x: rect.minX - displayBounds.minX, y: displayBounds.maxY - rect.maxY,
                                      width: rect.width, height: rect.height).intersection(CGRect(origin: .zero, size: screen.frame.size))
                    }
                    let panel = CaptureOverlayPanel(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                    panel.setFrame(screen.frame, display: false); panel.level = .screenSaver
                    panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false; panel.hasShadow = false
                    // The overlay is a frozen copy of the screen: macOS's default open/close window animation
                    // scales it, which looks like the whole screen zooming. Show and hide it instantly.
                    panel.animationBehavior = .none
                    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
                    let canvas = CaptureCanvas(image: image, size: screen.frame.size, boxes: boxes, mode: mode)
                    canvas.onFinish = { [weak self] result in self?.end(result) }
                    canvas.onError = { [weak self] in self?.fail("无法生成选区图像。") }
                    canvas.onChooseScreen = { [weak self, weak panel] in
                        self?.panels.filter { $0 !== panel }.forEach { $0.orderOut(nil) }
                    }
                    panel.contentView = canvas; panel.makeFirstResponder(canvas); panels.append(panel)
                }
                guard !panels.isEmpty else { fail("找不到可截取的显示器。"); return }
                NSApp.activate(ignoringOtherApps: true)
                panels.forEach { $0.orderFrontRegardless() }
                (panels.first { $0.frame.contains(NSEvent.mouseLocation) } ?? panels[0]).makeKey()
            } catch { if !Task.isCancelled { fail(error.localizedDescription) } }
        }
    }
    @objc private func screenLayoutChanged() { cancel() }
    func cancel() { end(nil) }
    private func fail(_ message: String) { guard !ended else { return }; end(nil); failed(message) }
    private func end(_ result: Output?) {
        guard !ended else { return }; ended = true; task?.cancel(); task = nil
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        panels.forEach { $0.close() }; panels.removeAll(); finished()
        if let result { output(result) }
    }
}

private final class CaptureOverlayPanel: NSPanel { override var canBecomeKey: Bool { true } }

@MainActor final class CaptureCanvas: NSView, NSTextFieldDelegate {
    var onFinish: ((CaptureSession.Output?) -> Void)?
    var onChooseScreen: (() -> Void)?
    var onError: (() -> Void)?
    let image: CGImage, boxes: [CGRect], mode: CaptureSession.Mode
    var selection = CGRect.zero
    var anchor: CGPoint?, hover: CGRect?, editing = false
    var source: CGImage?, preview: CGImage?, marks = [CaptureRaster.Mark]()
    var tool = CaptureRaster.Tool.rectangle { didSet { refreshToolbar() } }
    var color = CaptureRaster.palette[0] { didSet { refreshToolbar() } }
    var bar: NSView?, undoButton: NSButton?
    private var toolButtons = [CaptureRaster.Tool: ToolbarButton](), colorButtons = [ColorDot]()
    /// Live text box for the text tool; committed as a mark on Return or when focus leaves.
    private(set) var typing: NSTextField?
    private var typingAt = CGPoint.zero
    var draft: CaptureRaster.Mark?
    init(image: CGImage, size: CGSize, boxes: [CGRect], mode: CaptureSession.Mode) {
        self.image = image; self.boxes = boxes; self.mode = mode
        super.init(frame: CGRect(origin: .zero, size: size))
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { super.resetCursorRects(); addCursorRect(bounds, cursor: .crosshair) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) {
        guard !editing else { return }; let p = convert(event.locationInWindow, from: nil)
        hover = boxes.first { $0.contains(p) }; needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.draw(image, in: bounds)
        let box = editing || anchor != nil ? selection : (hover ?? .zero)
        ctx.saveGState(); ctx.addRect(bounds); if !box.isEmpty { ctx.addRect(box) }; ctx.clip(using: .evenOdd)
        ctx.setFillColor(gray: 0, alpha: 0.44); ctx.fill(bounds); ctx.restoreGState()
        if let preview, editing { ctx.draw(preview, in: selection) }
        if !box.isEmpty { ctx.setStrokeColor(NSColor.systemTeal.cgColor); ctx.setLineWidth(1); ctx.stroke(box.insetBy(dx: 0.5, dy: 0.5)) }
    }
    private func point(_ event: NSEvent, clippedTo rect: CGRect) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(rect.minX, p.x), rect.maxX), y: min(max(rect.minY, p.y), rect.maxY))
    }
    private func snap(_ p: CGPoint, option: Bool) -> CGPoint {
        guard !option else { return p }
        let area = boxes.filter { $0.insetBy(dx: -6, dy: -6).contains(p) }
        func near(_ edges: [CGFloat], _ value: CGFloat) -> CGFloat {
            guard let e = edges.min(by: { abs($0 - value) < abs($1 - value) }), abs(e - value) <= 6 else { return value }; return e
        }
        return CGPoint(x: near(area.flatMap { [$0.minX, $0.maxX] }, p.x), y: near(area.flatMap { [$0.minY, $0.maxY] }, p.y))
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeKey(); window?.makeFirstResponder(self)
        let p = point(event, clippedTo: bounds)
        if editing {
            commitTyping()
            guard selection.contains(p) else { return }
            if tool == .text { beginTyping(at: p); return }
            anchor = p
            if tool == .pen { draft = CaptureRaster.Mark(tool: .pen, start: local(p), end: local(p), points: [local(p)], color: color) }
            return
        }
        anchor = snap(p, option: event.modifierFlags.contains(.option)); selection = .zero; needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard let a = anchor else { return }
        if editing {
            let end = local(point(event, clippedTo: selection))
            if tool == .pen, var pen = draft { pen.points.append(end); draft = pen }
            else { draft = CaptureRaster.Mark(tool: tool, start: local(a), end: end, color: color) }
            refreshPreview(); return
        }
        let end = snap(point(event, clippedTo: bounds), option: event.modifierFlags.contains(.option))
        selection = CGRect(x: a.x, y: a.y, width: end.x - a.x, height: end.y - a.y).standardized; needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard anchor != nil else { return }; mouseDragged(with: event); anchor = nil
        if editing {
            if let draft, draft.isVisible { marks.append(draft) }
            draft = nil; refreshPreview(); return
        }
        if selection.width < 3 && selection.height < 3 { selection = boxes.first { $0.contains(point(event, clippedTo: bounds)) } ?? .zero }
        guard selection.width >= 2, selection.height >= 2, let cropped = CaptureRaster.crop(image, rect: selection, in: bounds.size) else { needsDisplay = true; return }
        switch mode {
        case .copy: onFinish?(.copy(cropped))
        case .ocr: onFinish?(.ocr(cropped))
        case .translate: onFinish?(.translate(cropped))
        case .edit: editing = true; source = cropped; preview = cropped; onChooseScreen?(); showTools(); needsDisplay = true
        }
    }
    func refreshPreview() {
        guard let source else { return }
        preview = CaptureRaster.compose(source, size: selection.size, marks: marks + (draft.map { [$0] } ?? []))
        undoButton?.isEnabled = !marks.isEmpty; needsDisplay = true
    }
    private func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - selection.minX, y: p.y - selection.minY) }

    /// Icon toolbar under the selection: tools · colours · undo · pin, OCR, translate, save · cancel, done.
    func showTools() {
        func group(_ views: [NSView]) -> NSStackView { let g = NSStackView(views: views); g.spacing = 2; return g }
        func divider() -> NSView {
            let v = NSBox(); v.boxType = .separator
            v.translatesAutoresizingMaskIntoConstraints = false; v.heightAnchor.constraint(equalToConstant: 18).isActive = true
            return v
        }
        let toolTips: [CaptureRaster.Tool: (CaptureIcon, String)] = [
            .rectangle: (.rectangle, "矩形"), .ellipse: (.ellipse, "椭圆"), .arrow: (.arrow, "箭头"),
            .pen: (.pen, "画笔"), .text: (.text, "文字"), .mosaic: (.mosaic, "马赛克")
        ]
        let tools = group(CaptureRaster.Tool.allCases.map { t in
            let b = ToolbarButton(icon: toolTips[t]!.0, tip: toolTips[t]!.1) { [weak self] in self?.tool = t }
            toolButtons[t] = b; return b
        })
        colorButtons = CaptureRaster.palette.map { c in ColorDot(color: c) { [weak self] in self?.color = c } }
        let colors = group(colorButtons); colors.spacing = 6
        let undo = ToolbarButton(icon: .undo, tip: "撤销  ⌘Z") { [weak self] in self?.undo() }
        undo.isEnabled = false; undoButton = undo
        let pin = ToolbarButton(icon: .pin, tip: "贴到屏幕上") { [weak self] in self?.finish { .pin($0) } }
        let ocr = ToolbarButton(icon: .ocr, tip: "识别文字并复制") { [weak self] in self?.finish { .ocr($0) } }
        let translate = ToolbarButton(icon: .translate, tip: "翻译") { [weak self] in self?.finish { .translate($0) } }
        let save = ToolbarButton(icon: .save, tip: "保存到截图文件夹  ⌘S") { [weak self] in self?.finish { .save($0) } }
        let cancel = ToolbarButton(icon: .cancel, tip: "取消  Esc") { [weak self] in self?.onFinish?(nil) }
        let done = ToolbarButton(icon: .done, tip: "复制到剪贴板  ↩", accent: true) { [weak self] in self?.finish { .copy($0) } }

        let stack = NSStackView(views: [tools, divider(), colors, divider(), group([undo]), divider(),
                                        group([pin, ocr, translate, save]), divider(), group([cancel, done])])
        stack.spacing = 8; stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 6)
        let panel = NSVisualEffectView()
        panel.material = .hudWindow; panel.state = .active; panel.blendingMode = .withinWindow
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.wantsLayer = true; panel.layer?.cornerRadius = 10; panel.layer?.masksToBounds = true
        panel.layer?.borderWidth = 0.5; panel.layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: panel.leadingAnchor), stack.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
                                     stack.topAnchor.constraint(equalTo: panel.topAnchor), stack.bottomAnchor.constraint(equalTo: panel.bottomAnchor)])
        addSubview(panel); let size = stack.fittingSize
        let x = max(0, min(bounds.width - size.width, selection.maxX - size.width))
        let below = selection.minY - size.height - 6
        let y = below >= 0 ? below : min(bounds.height - size.height, selection.maxY + 6)
        panel.frame = CGRect(origin: CGPoint(x: x, y: y), size: size); bar = panel
        refreshToolbar()
    }

    private func refreshToolbar() {
        for (t, b) in toolButtons { b.isOn = t == tool }
        for d in colorButtons { d.isOn = d.color == color }
        typing?.textColor = color
    }

    private func finish(_ make: (CGImage) -> CaptureSession.Output) {
        commitTyping()
        guard let preview else { onError?(); return }
        onFinish?(make(preview))
    }

    // MARK: Text tool

    func beginTyping(at p: CGPoint) {
        let field = NSTextField(string: "")
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.font = CaptureRaster.textAttributes(color)[.font] as? NSFont; field.textColor = color
        field.placeholderString = "输入文字"
        field.delegate = self
        field.frame = CGRect(x: p.x, y: p.y - 26, width: max(120, selection.maxX - p.x), height: 26)
        addSubview(field); window?.makeFirstResponder(field)
        typing = field; typingAt = local(p)
    }

    /// Return commits, Esc discards just this text, not the whole capture.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) { commitTyping(); return true }
        if selector == #selector(NSResponder.cancelOperation(_:)) { discardTyping(); return true }
        return false
    }
    func controlTextDidEndEditing(_ obj: Notification) { commitTyping() }

    func commitTyping() {
        guard let field = typing else { return }
        typing = nil
        let mark = CaptureRaster.Mark(tool: .text, start: typingAt, end: typingAt, text: field.stringValue, color: color)
        field.removeFromSuperview(); window?.makeFirstResponder(self)
        if mark.isVisible { marks.append(mark); refreshPreview() }
    }
    private func discardTyping() { typing?.removeFromSuperview(); typing = nil; window?.makeFirstResponder(self) }

    func undo() { if !marks.isEmpty { marks.removeLast(); refreshPreview() } }
    override func keyDown(with event: NSEvent) {
        let command = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 53: onFinish?(nil)
        case 6 where editing && command: undo()
        case 36 where editing, 76 where editing: finish { .copy($0) }  // Return: copy and close
        case 8 where editing && command: finish { .copy($0) }          // ⌘C
        case 1 where editing && command: finish { .save($0) }          // ⌘S
        default: super.keyDown(with: event)
        }
    }
    override func cancelOperation(_ sender: Any?) { onFinish?(nil) }
}

/// Square icon button for the capture toolbar; `isOn` marks the active tool.
@MainActor final class ToolbarButton: NSButton {
    private let onClick: () -> Void
    private let accent: Bool
    var isOn = false { didSet { needsDisplay = true } }
    init(icon: CaptureIcon, tip: String, accent: Bool = false, onClick: @escaping () -> Void) {
        self.onClick = onClick; self.accent = accent
        super.init(frame: .zero)
        image = icon.image; imagePosition = .imageOnly; isBordered = false; title = ""
        toolTip = tip; setAccessibilityLabel(tip)
        contentTintColor = accent ? .white : NSColor(white: 1, alpha: 0.88)
        wantsLayer = true; target = self; action = #selector(pressed)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 30), heightAnchor.constraint(equalToConstant: 28)])
    }
    required init?(coder: NSCoder) { nil }
    @objc private func pressed() { onClick() }
    override var isEnabled: Bool { didSet { alphaValue = isEnabled ? 1 : 0.35 } }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 6
        layer?.backgroundColor = accent ? NSColor.controlAccentColor.cgColor
            : isOn ? NSColor(white: 1, alpha: 0.18).cgColor : NSColor.clear.cgColor
    }
}

/// Colour swatch; ringed when selected.
@MainActor final class ColorDot: NSButton {
    let color: NSColor
    private let onClick: () -> Void
    var isOn = false { didSet { needsDisplay = true } }
    init(color: NSColor, onClick: @escaping () -> Void) {
        self.color = color; self.onClick = onClick
        super.init(frame: .zero)
        isBordered = false; title = ""; wantsLayer = true; target = self; action = #selector(pressed)
        setAccessibilityLabel("颜色")
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 16), heightAnchor.constraint(equalToConstant: 16)])
    }
    required init?(coder: NSCoder) { nil }
    @objc private func pressed() { onClick() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 8
        layer?.backgroundColor = color.cgColor
        layer?.borderWidth = isOn ? 2.5 : 1
        layer?.borderColor = (isOn ? NSColor.white : NSColor(white: 1, alpha: 0.3)).cgColor
    }
}
