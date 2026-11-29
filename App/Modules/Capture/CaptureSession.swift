import AppKit
import ScreenCaptureKit

@MainActor final class CaptureSession {
    enum Mode { case edit, copy, ocr, translate }
    enum Output { case copy(CGImage), pin(CGImage), ocr(CGImage), translate(CGImage) }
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

@MainActor final class CaptureCanvas: NSView {
    var onFinish: ((CaptureSession.Output?) -> Void)?
    var onChooseScreen: (() -> Void)?
    var onError: (() -> Void)?
    let image: CGImage, boxes: [CGRect], mode: CaptureSession.Mode
    var selection = CGRect.zero
    var anchor: CGPoint?, hover: CGRect?, editing = false
    var source: CGImage?, preview: CGImage?, marks = [CaptureRaster.Mark]()
    var tool = CaptureRaster.Tool.arrow
    var bar: NSStackView?, undoButton: NSButton?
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
        if editing { if selection.contains(p) { anchor = p }; return }
        anchor = snap(p, option: event.modifierFlags.contains(.option)); selection = .zero; needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard let a = anchor else { return }
        if editing {
            let end = point(event, clippedTo: selection)
            draft = CaptureRaster.Mark(tool: tool, start: CGPoint(x: a.x - selection.minX, y: a.y - selection.minY), end: CGPoint(x: end.x - selection.minX, y: end.y - selection.minY))
            refreshPreview(); return
        }
        let end = snap(point(event, clippedTo: bounds), option: event.modifierFlags.contains(.option))
        selection = CGRect(x: a.x, y: a.y, width: end.x - a.x, height: end.y - a.y).standardized; needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard anchor != nil else { return }; mouseDragged(with: event); anchor = nil
        if editing {
            if let draft, hypot(draft.end.x - draft.start.x, draft.end.y - draft.start.y) >= 2 { marks.append(draft) }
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
    func showTools() {
        let tools = NSSegmentedControl(labels: ["箭头", "矩形", "马赛克"], trackingMode: .selectOne, target: self, action: #selector(toolChanged(_:)))
        tools.selectedSegment = 0
        let stack = NSStackView(views: [tools]); stack.spacing = 5
        for (i, title) in ["撤销", "复制图片", "贴图", "OCR 复制", "翻译", "取消"].enumerated() {
            let button = NSButton(title: title, target: self, action: #selector(clicked(_:))); button.tag = i
            if i == 0 { undoButton = button; button.isEnabled = false }; stack.addArrangedSubview(button)
        }
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8); stack.wantsLayer = true
        stack.appearance = NSAppearance(named: .darkAqua); stack.layer?.backgroundColor = NSColor(white: 0.14, alpha: 0.97).cgColor; stack.layer?.cornerRadius = 8
        addSubview(stack); let size = stack.fittingSize
        let x = max(0, min(bounds.width - size.width, selection.maxX - size.width))
        let below = selection.minY - size.height - 5
        let y = below >= 0 ? below : min(bounds.height - size.height, selection.maxY + 5)
        stack.frame = CGRect(origin: CGPoint(x: x, y: y), size: size); bar = stack
    }
    @objc func toolChanged(_ sender: NSSegmentedControl) { tool = CaptureRaster.Tool(rawValue: sender.selectedSegment) ?? .arrow }
    @objc func clicked(_ sender: NSButton) {
        if sender.tag == 0 { undo(); return }; if sender.tag == 5 { onFinish?(nil); return }
        guard let preview else { onError?(); return }
        switch sender.tag { case 1: onFinish?(.copy(preview)); case 2: onFinish?(.pin(preview)); case 3: onFinish?(.ocr(preview)); case 4: onFinish?(.translate(preview)); default: break }
    }
    func undo() { if !marks.isEmpty { marks.removeLast(); refreshPreview() } }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onFinish?(nil) }
        else if editing && event.keyCode == 6 && event.modifierFlags.contains(.command) { undo() }
        else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { onFinish?(nil) }
}
