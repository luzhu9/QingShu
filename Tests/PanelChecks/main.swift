// In-process AppKit smoke check: sends events to these test panels only. No AX permission.
import AppKit
import CoreKit

func tick(_ t: Double) { RunLoop.current.run(until: Date().addingTimeInterval(t)) }
@MainActor func views<T: NSView>(_ root: NSView, _: T.Type) -> [T] {
    ([root].compactMap { $0 as? T }) + root.subviews.flatMap { views($0, T.self) }
}
@MainActor func key(_ code: UInt16, chars: String, mods: NSEvent.ModifierFlags = [], into panel: NSPanel) {
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
    panel.sendEvent(event)
}
@MainActor func capture(_ view: NSView, to path: String) {
    tick(0.12)
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: rep)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let app = NSApplication.shared; app.setActivationPolicy(.accessory); app.finishLaunching()
Theme.applyAppearance(.dark)

// Create local fixture directory inside .build/ui-check/file-fixtures (no deletions)
let fixtureRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent(".build/ui-check/file-fixtures")
let fm = FileManager.default
try! fm.createDirectory(at: fixtureRoot.appendingPathComponent("2026-11-12"), withIntermediateDirectories: true)
try! fm.createDirectory(at: fixtureRoot.appendingPathComponent("工作报表"), withIntermediateDirectories: true)
for rel in [
    "油罐解库需求11.12.xlsx",
    "~$油罐解库需求11.12.xlsx",
    "工作报表/2026销售月报11.12.xlsx",
    "工作报表/2025-11-12.csv",
    "工作报表/季度汇报.pptx"
] {
    let url = fixtureRoot.appendingPathComponent(rel)
    if !fm.fileExists(atPath: url.path) {
        try! Data("fixture".utf8).write(to: url)
    }
}

let manager = PanelManager()
var ran: [String] = []; weak var panel: LauncherPanel?

@MainActor func checkSearch() {
    let p = panel!, view = p.contentView!, field = views(view, NSTextField.self).first { $0.isEditable }!
    p.makeFirstResponder(field); let editor = field.currentEditor() as! NSTextView
    let table = views(view, NSTableView.self)[0]; let end = Date().addingTimeInterval(8)
    let bar = p.frame
    precondition(!p.styleMask.contains(.titled) && bar.height <= 64 && table.numberOfRows == 0, "initial frame \(bar), rows \(table.numberOfRows)")

    func type(_ query: String) {
        field.stringValue = query
        p.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: field))
        p.contentView?.layoutSubtreeIfNeeded()
    }

    // An empty intermediate snapshot is not a completed file query.
    let noHit = "测试无匹配" + UUID().uuidString
    type(noHit); type("ygjk"); type(noHit)
    let status = views(view, NSTextField.self).first { !$0.isHidden && $0.stringValue == "正在搜索文件…" }
    precondition(status != nil && table.numberOfRows == 0, "pending query reported no matches")
    while status!.stringValue == "正在搜索文件…" && Date() < end { tick(0.02) }
    precondition(!status!.isHidden && status!.stringValue.hasPrefix("没有匹配项") && table.numberOfRows == 0, "empty search never settled or stale results appeared")
    type(noHit); type(""); tick(0.1)
    precondition(p.frame.height == bar.height && table.numberOfRows == 0, "cancelled search reopened the results")

    // 1. Check unified Results + Files section for "11.12"
    type("11.12")
    while table.numberOfRows < 5 && Date() < end { tick(0.1) }
    // Verify section headers ("结果", "文件") and real file hits (excluding ~$ lock file)
    var titles: [String] = []
    for row in 0..<table.numberOfRows {
        if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) {
            titles += views(cell, NSTextField.self).map(\.stringValue).filter { !$0.isEmpty }
        }
    }
    precondition(titles.contains("结果"), "missing Results section header: \(titles)")
    precondition(titles.contains("文件"), "missing Files section header: \(titles)")
    precondition(titles.contains("油罐解库需求11.12.xlsx"), "missing xlsx hit: \(titles)")
    precondition(titles.contains("2026-11-12"), "missing date folder hit: \(titles)")
    precondition(!titles.contains("~$油罐解库需求11.12.xlsx"), "Office temp lock file should be ignored")

    // Verify keyboard navigation skips section header row cleanly
    let initialSelected = table.selectedRow
    precondition(initialSelected == 1, "first selectable row should be row 1 (after header 0), got \(initialSelected)")
    key(125, chars: "", into: p) // Down arrow
    let nextSelected = table.selectedRow
    precondition(nextSelected > initialSelected, "down arrow should move past section header")

    if let path = ProcessInfo.processInfo.environment["QINGSHU_PANEL_PREVIEW"] {
        capture(view, to: path)
    }

    // 2. Check Chinese pinyin initials search for local Excel file ("ygjk" -> 油罐解库需求11.12.xlsx)
    type("ygjk")
    tick(0.15)
    var pinyinTitles: [String] = []
    for row in 0..<table.numberOfRows {
        if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) {
            pinyinTitles += views(cell, NSTextField.self).map(\.stringValue).filter { !$0.isEmpty }
        }
    }
    precondition(pinyinTitles.contains("油罐解库需求11.12.xlsx"), "pinyin initials did not match local xlsx: \(pinyinTitles)")

    // 3. Check native app icon
    type("Finder")
    while table.numberOfRows < 2 && Date() < end { tick(0.1) }
    let appCell = table.view(atColumn: 0, row: 1, makeIfNecessary: true)!
    precondition(views(appCell, NSImageView.self).contains { $0.image != nil && $0.image!.isTemplate == false }, "missing native app icon")

    // 4. Empty collapses bar
    type("")
    precondition(abs(p.frame.height - bar.height) < 1 && table.numberOfRows == 0)

    // 5. Marked-text IME Return must NOT execute prematurely
    type("测试轻枢设置")
    precondition(table.numberOfRows == 2) // 1 header + 1 entry
    editor.setMarkedText("测试轻枢设置", selectedRange: NSRange(location: 6, length: 0), replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    precondition(editor.hasMarkedText()); key(36, chars: "\r", into: p); precondition(ran.isEmpty && p.isVisible)
    editor.unmarkText(); key(36, chars: "\r", into: p); precondition(ran == ["verify"] && !p.isVisible)
}

autoreleasepool {
    manager.show("test") {
        let cmds = [
            ("verify", "测试轻枢设置"),
            ("core.settings", "11.12 快速核对命令"),
            ("system.clearClipboard", "清空剪贴板")
        ]
        let opts = LauncherPanel.Options(
            mode: .compact,
            dismissOnBlur: false,
            includeSystemSettings: true,
            includeSystemCommands: true,
            includeFiles: true,
            fileSearchFolders: [fixtureRoot.path],
            fileSearchShowHidden: false
        )
        let p = LauncherPanel(commands: cmds, options: opts) { ran.append($0) }; panel = p; return p
    }
    tick(0.25); checkSearch()
}; tick(0.2); precondition(panel == nil, "launcher retained after closing")

var overlayRan: [String] = []; weak var overlayPanel: LauncherPanel?
@MainActor func checkActionsOverlay() {
    let p = overlayPanel!, view = p.contentView!
    let field = views(view, NSTextField.self).first { $0.isEditable }!
    let overlayField = views(view, NSTextField.self).last { $0.isEditable }!
    precondition(field !== overlayField, "expected separate overlay search field")
    p.makeFirstResponder(field)
    let table = views(view, NSTableView.self)[0]
    let end = Date().addingTimeInterval(8)

    func typeMain(_ query: String) {
        field.stringValue = query
        p.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: field))
        p.contentView?.layoutSubtreeIfNeeded()
    }
    func typeOverlay(_ query: String) {
        overlayField.stringValue = query
        overlayField.delegate?.controlTextDidChange?(.init(name: NSControl.textDidChangeNotification, object: overlayField))
        p.contentView?.layoutSubtreeIfNeeded()
    }
    func mouse(_ type: NSEvent.EventType, at point: NSPoint) {
        let event = NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: p.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )!
        p.sendEvent(event)
    }

    // 1. File actions + search filtering + Esc dismisses overlay only
    typeMain("ygjk")
    while table.numberOfRows < 2 && Date() < end { tick(0.1) }
    key(40, chars: "k", mods: [.command], into: p)
    precondition(p.isActionsOverlayVisible, "Cmd-K should open actions overlay for file")
    precondition(
        p.visibleOverlayActionTitles == ["打开文件", "在访达中显示", "复制文件（可直接粘贴发送）", "复制文件路径", "打开所在文件夹", "打开轻枢设置"],
        "unexpected file actions: \(p.visibleOverlayActionTitles)"
    )
    typeOverlay("路径")
    precondition(p.visibleOverlayActionTitles == ["复制文件路径"], "overlay filter failed: \(p.visibleOverlayActionTitles)")
    key(53, chars: "\u{1b}", into: p)
    precondition(!p.isActionsOverlayVisible && p.isVisible, "Esc should close overlay without closing launcher")

    // 2. App actions + second Cmd-K toggles overlay closed
    typeMain("Finder")
    while table.numberOfRows < 2 && Date() < end { tick(0.1) }
    key(40, chars: "k", mods: [.command], into: p)
    precondition(p.isActionsOverlayVisible, "Cmd-K should open actions overlay for app")
    let appTitles = p.visibleOverlayActionTitles
    precondition(
        ["打开应用", "在访达中显示", "复制应用路径", "打开轻枢设置"].allSatisfy(appTitles.contains),
        "unexpected app actions: \(appTitles)"
    )
    if let quitTitle = appTitles.first(where: { $0.hasPrefix("退出 ") }) {
        let finderURL = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        let generated = p.actions(for: LauncherEntry("Finder", action: .app(finderURL)))
        precondition(generated.contains { $0.title == quitTitle && $0.isDestructive }, "quit app action should be destructive")
    }
    key(40, chars: "k", mods: [.command], into: p)
    precondition(!p.isActionsOverlayVisible && p.isVisible, "second Cmd-K should close overlay only")

    // 3. Calculation actions + outside click closes overlay only
    typeMain("1000 + 118")
    key(40, chars: "k", mods: [.command], into: p)
    precondition(p.isActionsOverlayVisible, "Cmd-K should open actions overlay for calculation")
    precondition(
        p.visibleOverlayActionTitles == ["复制结果", "复制带千分位结果（1,118）", "复制完整算式", "打开轻枢设置"],
        "unexpected calculation actions: \(p.visibleOverlayActionTitles)"
    )
    let outside = NSPoint(x: 40, y: view.bounds.height - 20)
    mouse(.leftMouseDown, at: outside)
    mouse(.leftMouseUp, at: outside)
    precondition(!p.isActionsOverlayVisible && p.isVisible, "outside click should close overlay only")

    // 4. Marked-text IME safety + navigation + Return executes selected action
    typeMain("测试轻枢设置")
    precondition(table.numberOfRows == 2)
    key(40, chars: "k", mods: [.command], into: p)
    precondition(p.isActionsOverlayVisible)
    precondition(p.visibleOverlayActionTitles == ["执行命令", "打开轻枢设置"])
    let overlayEditor = overlayField.currentEditor() as! NSTextView
    overlayEditor.setMarkedText("执行", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: overlayEditor.string.utf16.count))
    precondition(overlayEditor.hasMarkedText())
    key(36, chars: "\r", into: p)
    precondition(overlayRan.isEmpty && p.isActionsOverlayVisible && p.isVisible, "marked-text Return must not execute overlay action")
    overlayEditor.unmarkText()

    key(125, chars: "", into: p) // Down across "轻枢设置" header to "打开轻枢设置"
    key(126, chars: "", into: p) // Up back to "执行命令"
    key(36, chars: "\r", into: p)
    precondition(overlayRan == ["verify"] && !p.isActionsOverlayVisible && !p.isVisible, "Return should execute selected overlay action")
}

autoreleasepool {
    manager.show("overlay-test") {
        let cmds = [
            ("verify", "测试轻枢设置"),
            ("core.settings", "11.12 快速核对命令")
        ]
        let opts = LauncherPanel.Options(
            mode: .compact,
            dismissOnBlur: false,
            includeSystemSettings: true,
            includeSystemCommands: true,
            includeFiles: true,
            fileSearchFolders: [fixtureRoot.path],
            fileSearchShowHidden: false
        )
        let p = LauncherPanel(commands: cmds, options: opts) { overlayRan.append($0) }; overlayPanel = p; return p
    }
    tick(0.25); checkActionsOverlay()
}; tick(0.2); precondition(overlayPanel == nil, "launcher retained after closing overlay")

var config = Configuration(), suspended = false, health = HotkeyHealth.noBindings
weak var settings: SettingsPanel?
@MainActor func checkSettings() {
    let p = settings!
    if let path = ProcessInfo.processInfo.environment["QINGSHU_SETTINGS_PREVIEW"] {
        capture(p.contentView!, to: path)
    }
    config.bindings["window.wheel"] = .doubleTap(.shift)
    p.selectPage(.modWindow)
    func labels() -> [String] { views(p.contentView!, NSTextField.self).map(\.stringValue) }
    precondition(labels().contains { $0.contains("轻点一次 Shift") } && labels().contains(PermissionCenter.controlTitle))
    func buttons() -> [String] { views(p.contentView!, NSButton.self).map(\.title) }
    health = .needsPermission; p.selectPage(.permissions)
    precondition(labels().contains(PermissionCenter.controlTitle) && labels().contains(Bundle.main.bundleURL.path))
    precondition(labels().contains("连按修饰键的快捷键还没生效") && labels().contains("删掉列表里所有「轻枢」"))
    precondition(["打开系统设置", "在访达中显示", "拷贝路径", "重开轻枢"].allSatisfy(buttons().contains))
    if let path = ProcessInfo.processInfo.environment["QINGSHU_GUIDE_PREVIEW"] { let size = p.frame.size; p.setContentSize(NSSize(width: size.width, height: 1500)); capture(p.contentView!, to: path); p.setContentSize(size) }
    p.selectPage(.general); precondition(labels().contains("连按修饰键的快捷键还没生效"), "general page should surface the guide")
    health = .running; p.refreshUI(); precondition(!labels().contains("连按修饰键的快捷键还没生效"))
    p.selectPage(.permissions); precondition(labels().contains("快捷键已生效"))
    health = .needsRelaunch; p.refreshUI(); precondition(labels().contains("已授权，还差重开一次"))
    health = .noBindings
    config.bindings["window.wheel"] = nil; p.selectPage(.general)
    precondition(!views(p.contentView!, ShortcutPill.self).contains { $0.identifier?.rawValue == "launcher.open" }, "general page should hold no launcher controls")
    p.selectPage(.launcher)
    precondition(labels().contains("启用启动器") && labels().contains("打开启动器") && labels().contains("失去焦点时自动关闭"))
    if let path = ProcessInfo.processInfo.environment["QINGSHU_LAUNCHER_PREVIEW"] { capture(p.contentView!, to: path) }
    func pill(_ id: String) -> ShortcutPill { views(p.contentView!, ShortcutPill.self).first { $0.identifier?.rawValue == id }! }
    pill("launcher.open").performClick(nil); precondition(suspended)
    // Modifier feedback: held ⌥ shows as a keycap; releasing without a key explains a likely conflict.
    func flags(_ f: NSEvent.ModifierFlags) { p.sendEvent(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: f, timestamp: 0, windowNumber: p.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58)!) }
    flags(.option); precondition(views(p.contentView!, NSImageView.self).contains { $0.accessibilityLabel() == "⌥" } && labels().contains("＋ 再按一个键"))
    flags([]); precondition(labels().contains { $0.contains("可能已被系统或其他 App") })
    // ⌥1 is shown as ⌥ and 1, never a raw key code.
    key(18, chars: "1", mods: [.option], into: p)
    precondition(!suspended && config.bindings["launcher.open"] == .chord(key: 18, modifiers: [.option]))
    precondition(labels().contains("1") && !labels().contains { $0.hasPrefix("K1") || $0.hasPrefix("键") })
    if let path = ProcessInfo.processInfo.environment["QINGSHU_SHORTCUT_PREVIEW"] { p.selectPage(.shortcuts); capture(p.contentView!, to: path); p.selectPage(.launcher) }
    // Menu: suggestions, double taps, clear. Picking a combo already used elsewhere warns instead of saving.
    config.bindings["capture.copy"] = .chord(key: 49, modifiers: [.option]); p.refreshUI()
    let menu = p.shortcutMenu(for: "launcher.open")
    let titles = menu.items.map(\.title)
    precondition(titles.contains { $0.hasPrefix("⌥ 空格") } && titles.contains("连按两下 ⌥ Option") && titles.contains("清除快捷键"), "\(titles)")
    menu.performActionForItem(at: titles.firstIndex { $0.hasPrefix("⌥ 空格") }!)
    precondition(config.bindings["launcher.open"] == .chord(key: 18, modifiers: [.option]) && labels().contains { $0.contains("已用于「静默截图」") })
    config.bindings["capture.copy"] = nil
    let menu2 = p.shortcutMenu(for: "launcher.open")
    menu2.performActionForItem(at: menu2.items.map(\.title).firstIndex(of: "清除快捷键")!)
    precondition(config.bindings.isEmpty)
    p.selectPage(.about)
    precondition(labels().contains { $0.contains("自己编译的版本，请用 git pull 后运行安装脚本更新") }, "self-built about page should explain git pull updates")
    precondition(!buttons().contains("检查更新"), "self-built about page must not show Check for Updates button")
    p.close()
}

autoreleasepool {
    manager.show("settings") {
        let p = SettingsPanel(read: { (config, "未监听键盘。菜单栏入口不需要任何权限。") }, change: { config = $0; return true }, suspend: { suspended = $0 }, retry: {}, health: { health }); settings = p; return p
    }
    checkSettings()
}; tick(0.2); precondition(settings == nil, "settings retained after closing")

var autoChecks = true, checkedUpdates = 0
weak var releaseSettings: SettingsPanel?
autoreleasepool {
    manager.show("settings-release") {
        let p = SettingsPanel(
            read: { (config, "未监听键盘。菜单栏入口不需要任何权限。") },
            change: { config = $0; return true },
            suspend: { suspended = $0 },
            retry: {},
            health: { health },
            updates: UpdateControls(
                supported: true,
                automaticallyChecks: { autoChecks },
                setAutomaticallyChecks: { autoChecks = $0 },
                checkNow: { checkedUpdates += 1 }
            )
        )
        releaseSettings = p
        return p
    }
    let p = releaseSettings!
    p.selectPage(.about)
    let aboutLabels = views(p.contentView!, NSTextField.self).map(\.stringValue)
    let aboutButtons = views(p.contentView!, NSButton.self)
    precondition(aboutLabels.contains("当前版本") && aboutLabels.contains("自动检查更新"), "release about page missing update rows")
    let checkBtn = aboutButtons.first { $0.title == "检查更新" }!
    checkBtn.performClick(nil)
    precondition(checkedUpdates == 1, "checkNow callback did not fire")
    let updateSwitch = views(p.contentView!, NSSwitch.self).last!
    precondition(updateSwitch.state == .on)
    updateSwitch.performClick(nil)
    precondition(!autoChecks, "automatic update toggle did not update binding")
    p.close()
}; tick(0.2); precondition(releaseSettings == nil, "release settings retained after closing")

print("PASS: unified launcher + Files section, pinyin xlsx match, lock-file filter, marked-text Return, actions overlay, settings & panel release")
