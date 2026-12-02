import AppKit
import Carbon.HIToolbox
import CoreKit

/// Everything the settings UI needs to show, suggest and sanity-check shortcuts.
@MainActor enum ShortcutKit {
    static let order: [Modifier] = [.control, .option, .shift, .command]
    static func symbol(_ m: Modifier) -> String { [.control: "⌃", .option: "⌥", .shift: "⇧", .command: "⌘"][m]! }
    static func name(_ m: Modifier) -> String { [.control: "Control", .option: "Option", .shift: "Shift", .command: "Command"][m]! }

    // MARK: Key names

    private static let special: [UInt16: String] = [
        UInt16(kVK_Space): "空格", UInt16(kVK_Return): "↩", UInt16(kVK_Tab): "⇥", UInt16(kVK_Delete): "⌫",
        UInt16(kVK_ForwardDelete): "⌦", UInt16(kVK_Escape): "⎋", UInt16(kVK_LeftArrow): "←", UInt16(kVK_RightArrow): "→",
        UInt16(kVK_DownArrow): "↓", UInt16(kVK_UpArrow): "↑", UInt16(kVK_Home): "↖", UInt16(kVK_End): "↘",
        UInt16(kVK_PageUp): "⇞", UInt16(kVK_PageDown): "⇟", UInt16(kVK_ANSI_KeypadEnter): "⌤",
        UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3", UInt16(kVK_F4): "F4", UInt16(kVK_F5): "F5",
        UInt16(kVK_F6): "F6", UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8", UInt16(kVK_F9): "F9", UInt16(kVK_F10): "F10",
        UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12", UInt16(kVK_F13): "F13", UInt16(kVK_F14): "F14",
        UInt16(kVK_F15): "F15", UInt16(kVK_F16): "F16", UInt16(kVK_F17): "F17", UInt16(kVK_F18): "F18",
        UInt16(kVK_F19): "F19", UInt16(kVK_F20): "F20"
    ]
    /// US layout fallback for printable keys when the current layout cannot be read.
    private static let ansi: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W",
        14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J",
        39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 50: "`"
    ]

    static func keyName(_ code: UInt16) -> String {
        if let s = special[code] { return s }
        if let typed = translate(code) { return typed }
        return ansi[code] ?? "键\(code)"
    }

    /// What this key types on the user's own keyboard layout, ignoring any Chinese input method.
    private static func translate(_ code: UInt16) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: chars, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text.uppercased()
    }

    // MARK: Presentation

    /// Keycap labels, e.g. ["⌥", "1"] or ["⌥", "⌥"] for a double tap.
    static func keycaps(_ hotkey: Hotkey) -> [String] {
        switch hotkey {
        case let .chord(key, mods): return order.filter(mods.contains).map(symbol) + [keyName(key)]
        case let .doubleTap(m): return [symbol(m), symbol(m)]
        }
    }

    /// One-line text for menus, e.g. "⌥ 1" or "连按两下 ⌥ Option".
    static func text(_ hotkey: Hotkey) -> String {
        switch hotkey {
        case .chord: return keycaps(hotkey).joined(separator: " ")
        case let .doubleTap(m): return "连按两下 \(symbol(m)) \(name(m))"
        }
    }

    // MARK: Suggestions

    struct Suggestion { let hotkey: Hotkey; let note: String? }
    private static func chord(_ key: Int, _ mods: Modifier...) -> Hotkey { .chord(key: UInt16(key), modifiers: Set(mods)) }

    private static func arrows(_ key: Int) -> [Suggestion] {
        [.init(hotkey: chord(key, .control, .option), note: "与 Rectangle 相同"),
         .init(hotkey: chord(key, .option), note: "与 Loop 相同，会占用 ⌥ 按词移动光标")]
    }

    static func suggestions(for command: String) -> [Suggestion] {
        switch command {
        case "launcher.open": return [.init(hotkey: chord(kVK_Space, .option), note: "最常用"),
                                      .init(hotkey: chord(kVK_Space, .command), note: "聚焦搜索的位置"),
                                      .init(hotkey: chord(kVK_Space, .command, .shift), note: nil)]
        case "window.wheel": return [.init(hotkey: .doubleTap(.option), note: "可按住拖选"),
                                     .init(hotkey: .doubleTap(.control), note: "可按住拖选"),
                                     .init(hotkey: chord(kVK_ANSI_W, .control, .option), note: nil)]
        case "window.left": return arrows(kVK_LeftArrow)
        case "window.right": return arrows(kVK_RightArrow)
        case "window.top": return arrows(kVK_UpArrow)
        case "window.bottom": return arrows(kVK_DownArrow)
        case "window.upperLeft": return [.init(hotkey: chord(kVK_ANSI_U, .control, .option), note: "与 Rectangle 相同")]
        case "window.upperRight": return [.init(hotkey: chord(kVK_ANSI_I, .control, .option), note: "与 Rectangle 相同")]
        case "window.lowerLeft": return [.init(hotkey: chord(kVK_ANSI_J, .control, .option), note: "与 Rectangle 相同")]
        case "window.lowerRight": return [.init(hotkey: chord(kVK_ANSI_K, .control, .option), note: "与 Rectangle 相同")]
        case "window.maximize": return [.init(hotkey: chord(kVK_Return, .control, .option), note: "与 Rectangle 相同"),
                                        .init(hotkey: chord(kVK_Space, .option), note: "与 Loop 相同，会与启动器默认键冲突")]
        case "window.center": return [.init(hotkey: chord(kVK_ANSI_C, .control, .option), note: "与 Rectangle 相同"),
                                      .init(hotkey: chord(kVK_Return, .option), note: "与 Loop 相同")]
        case "window.restore": return [.init(hotkey: chord(kVK_Delete, .control, .option), note: "与 Rectangle 相同")]
        case "capture.edit": return [.init(hotkey: chord(kVK_ANSI_A, .control, .command), note: "与微信截图相同"),
                                     .init(hotkey: chord(kVK_ANSI_A, .option, .shift), note: nil)]
        case "capture.copy": return [.init(hotkey: chord(kVK_ANSI_1, .option), note: nil),
                                     .init(hotkey: chord(kVK_ANSI_S, .option, .shift), note: nil)]
        case "capture.ocr": return [.init(hotkey: chord(kVK_ANSI_2, .option), note: nil),
                                    .init(hotkey: chord(kVK_ANSI_O, .option, .shift), note: nil)]
        case "capture.clipboardOCR": return [.init(hotkey: chord(kVK_ANSI_V, .option, .shift), note: nil)]
        case "capture.translate": return [.init(hotkey: chord(kVK_ANSI_S, .option), note: "与 Bob 截图翻译相同"),
                                          .init(hotkey: chord(kVK_ANSI_T, .option, .shift), note: nil)]
        case "capture.selection": return [.init(hotkey: chord(kVK_ANSI_D, .option), note: "与 Bob 划词翻译相同"),
                                          .init(hotkey: chord(kVK_ANSI_D, .control, .option), note: nil)]
        case "capture.explain": return [.init(hotkey: chord(kVK_ANSI_E, .control, .option), note: nil)]
        default: return []
        }
    }

    // MARK: Conflicts

    /// Name of an enabled macOS shortcut using the same keys, read from System Settings → Keyboard Shortcuts.
    static func systemConflict(_ hotkey: Hotkey) -> String? {
        guard case let .chord(key, mods) = hotkey else { return nil }
        if mods == [.command], let common = commonCommand[key] { return common }
        guard let all = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString) as? [String: Any] else { return nil }
        let want = cocoaMask(mods)
        for (id, value) in all {
            guard let entry = value as? [String: Any], (entry["enabled"] as? Bool) == true,
                  let params = (entry["value"] as? [String: Any])?["parameters"] as? [Int], params.count >= 3,
                  params[1] == Int(key), params[2] & 0x1E0000 == want else { continue }
            return systemNames[Int(id) ?? -1] ?? "系统快捷键"
        }
        return nil
    }

    /// Another app holds these keys. Only meaningful while QingShu's own hotkeys are paused or the combo is not ours.
    static func takenByOtherApp(_ hotkey: Hotkey) -> Bool {
        guard case let .chord(key, mods) = hotkey else { return false }
        var flags: UInt32 = 0
        if mods.contains(.command) { flags |= UInt32(cmdKey) }
        if mods.contains(.option) { flags |= UInt32(optionKey) }
        if mods.contains(.control) { flags |= UInt32(controlKey) }
        if mods.contains(.shift) { flags |= UInt32(shiftKey) }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(key), flags, EventHotKeyID(signature: OSType(0x5153_5052), id: 1),
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        if let ref { UnregisterEventHotKey(ref) }
        return status == OSStatus(eventHotKeyExistsErr)
    }

    private static func cocoaMask(_ mods: Set<Modifier>) -> Int {
        var mask = 0
        if mods.contains(.shift) { mask |= 0x20000 }
        if mods.contains(.control) { mask |= 0x40000 }
        if mods.contains(.option) { mask |= 0x80000 }
        if mods.contains(.command) { mask |= 0x100000 }
        return mask
    }
    private static let systemNames: [Int: String] = [
        28: "系统截图", 29: "系统截图", 30: "系统截图", 31: "系统截图", 184: "系统截图工具",
        32: "调度中心", 33: "应用程序窗口", 36: "显示桌面", 79: "切换桌面", 80: "切换桌面", 81: "切换桌面", 82: "切换桌面",
        60: "切换输入法", 61: "切换输入法", 64: "聚焦搜索", 65: "访达搜索", 7: "键盘导航", 8: "键盘导航",
        9: "键盘导航", 10: "键盘导航", 11: "键盘导航", 12: "键盘导航", 13: "键盘导航", 27: "切换窗口",
        162: "辅助功能快捷键", 163: "通知中心", 175: "勿扰模式", 190: "快速备忘录"
    ]
    private static let commonCommand: [UInt16: String] = [
        UInt16(kVK_ANSI_C): "复制", UInt16(kVK_ANSI_V): "粘贴", UInt16(kVK_ANSI_X): "剪切", UInt16(kVK_ANSI_Z): "撤销",
        UInt16(kVK_ANSI_A): "全选", UInt16(kVK_ANSI_S): "保存", UInt16(kVK_ANSI_Q): "退出 App", UInt16(kVK_ANSI_W): "关闭窗口",
        UInt16(kVK_ANSI_F): "查找", UInt16(kVK_ANSI_N): "新建", UInt16(kVK_ANSI_O): "打开", UInt16(kVK_ANSI_P): "打印",
        UInt16(kVK_ANSI_T): "新标签页", UInt16(kVK_Tab): "切换 App", UInt16(kVK_ANSI_H): "隐藏 App", UInt16(kVK_ANSI_M): "最小化"
    ]
}
