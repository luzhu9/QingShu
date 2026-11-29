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

var config = Configuration(), suspended = false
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
    p.selectPage(.permissions)
    precondition(labels().contains(PermissionCenter.controlTitle) && labels().contains(Bundle.main.bundleURL.path))
    precondition(views(p.contentView!, NSButton.self).contains { $0.title == "定位当前 App" })
    config.bindings["window.wheel"] = nil; p.selectPage(.general)
    let popup = views(p.contentView!, NSPopUpButton.self)[0]
    popup.selectItem(at: 1); _ = popup.sendAction(popup.action, to: popup.target); precondition(suspended)
    key(49, chars: " ", mods: [.control, .option], into: p); precondition(!suspended && config.bindings["launcher.open"] == .chord(key: 49, modifiers: [.control, .option]))
    let popup2 = views(p.contentView!, NSPopUpButton.self)[0]
    popup2.selectItem(at: 0); _ = popup2.sendAction(popup2.action, to: popup2.target); precondition(config.bindings.isEmpty)
    p.close()
}

autoreleasepool {
    manager.show("settings") {
        let p = SettingsPanel(read: { (config, "未监听键盘。菜单栏入口不需要任何权限。") }, change: { config = $0; return true }, suspend: { suspended = $0 }, retry: {}); settings = p; return p
    }
    checkSettings()
}; tick(0.2); precondition(settings == nil, "settings retained after closing")

print("PASS: unified launcher + Files section, pinyin xlsx match, lock-file filter, marked-text Return, settings & panel release")
