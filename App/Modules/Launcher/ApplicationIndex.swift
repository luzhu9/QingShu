import Foundation
import CoreKit

struct LauncherEntry: Sendable {
    enum Action: Sendable {
        case app(URL)
        case file(URL, isDirectory: Bool, modifiedAt: Date?)
        case systemSetting(URL)
        case command(String)
        case calculation(CalculationResult)
    }

    let title: String
    let subtitle: String?
    let keys: [String]
    let action: Action
    let iconStyle: EntryIconStyle?
    let badge: String?

    var kind: String {
        switch action {
        case .app: return "应用"
        case .file: return ""
        case .systemSetting: return "系统设置"
        case .command: return "命令"
        case .calculation: return "计算结果"
        }
    }

    var primaryActionLabel: String {
        switch action {
        case .app: return "打开应用"
        case .file(_, let isDir, _): return isDir ? "打开文件夹" : "打开文件"
        case .systemSetting: return "打开设置"
        case .command: return "执行命令"
        case .calculation: return "复制结果"
        }
    }

    var identity: String {
        switch action {
        case .app(let url): return "app:\(url.path)"
        case .file(let url, _, _): return "file:\(url.path)"
        case .systemSetting(let url): return "pref:\(url.absoluteString)"
        case .command(let id): return "cmd:\(id)"
        case .calculation: return "calc:result"
        }
    }

    init(_ title: String,
         subtitle: String? = nil,
         aliases: [String] = [],
         action: Action,
         iconStyle: EntryIconStyle? = nil,
         badge: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.keys = LauncherSearch.keys(for: [title] + aliases)
        self.action = action
        self.iconStyle = iconStyle
        self.badge = badge
    }

    init(file: FileSearchResult) {
        self.title = file.name
        self.subtitle = file.parentDisplay
        self.keys = []
        self.action = .file(URL(fileURLWithPath: file.path).standardizedFileURL, isDirectory: file.isDirectory, modifiedAt: file.modifiedAt)
        self.iconStyle = nil
        self.badge = nil
    }

    init(calculation: CalculationResult) {
        self.title = "= \(calculation.formatted)"
        self.subtitle = calculation.expression
        self.keys = []
        self.action = .calculation(calculation)
        self.iconStyle = .orange("plus.forwardslash.minus")
        self.badge = nil
    }
}

enum ApplicationIndex {
    /// One bounded local scan per opening. No Spotlight query or resident catalog.
    static func applications() -> [LauncherEntry] {
        let fm = FileManager.default
        var seen: Set<String> = []
        var entries: [LauncherEntry] = []
        func append(_ url: URL) {
            guard seen.insert(url.resolvingSymlinksInPath().path).inserted else { return }
            let raw = url.deletingPathExtension().lastPathComponent
            var title = fm.displayName(atPath: url.path)
            if title.lowercased().hasSuffix(".app") { title = String(title.dropLast(4)) }
            var aliases = [raw]
            if [raw, title].contains(where: { ["wechat", "weixin", "微信"].contains($0.lowercased()) }) {
                aliases += ["微信", "WeChat"]
            }
            entries.append(LauncherEntry(title.isEmpty ? raw : title, aliases: aliases, action: .app(url)))
        }
        let roots = [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/System/Applications"),
                     fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        for root in roots {
            guard let walk = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                           options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }) else { continue }
            for case let url as URL in walk {
                if Task.isCancelled { return [] }
                if url.pathExtension.lowercased() == "app" {
                    walk.skipDescendants()
                    if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { append(url) }
                } else if walk.level >= 3 { walk.skipDescendants() }
            }
        }
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        if fm.fileExists(atPath: finder.path) { append(finder) }
        return entries
    }

    static func systemSettings() -> [LauncherEntry] {
        let specs: [(String, [String], String, EntryIconStyle)] = [
            ("通用", ["General", "系统通用"], "x-apple.systempreferences:com.apple.systempreferences.GeneralSettings", .slate("gear")),
            ("外观", ["Appearance", "深色模式", "浅色模式", "Dark Mode"], "x-apple.systempreferences:com.apple.Appearance-Settings.extension", .indigo("circle.lefthalf.filled")),
            ("网络与 Wi-Fi", ["Wi-Fi", "Network", "WLAN", "无线局域网"], "x-apple.systempreferences:com.apple.wifi-settings-extension", .blue("wifi")),
            ("蓝牙", ["Bluetooth", "lanya"], "x-apple.systempreferences:com.apple.BluetoothSettings", .blue("wave.3.right")),
            ("声音", ["Sound", "Audio", "音量"], "x-apple.systempreferences:com.apple.Sound-Settings.extension", .red("speaker.wave.2.fill")),
            ("显示器", ["Displays", "Screen", "分辨率", "屏幕"], "x-apple.systempreferences:com.apple.Displays-Settings.extension", .blue("display")),
            ("键盘", ["Keyboard", "快捷键", "输入法"], "x-apple.systempreferences:com.apple.Keyboard-Settings.extension", .slate("keyboard")),
            ("触控板", ["Trackpad", "手势"], "x-apple.systempreferences:com.apple.Trackpad-Settings.extension", .slate("rectangle.and.hand.point.up.left.filled")),
            ("电池", ["Battery", "电源", "电量"], "x-apple.systempreferences:com.apple.Battery-Settings.extension", .green("battery.75percent")),
            ("隐私与安全性", ["Privacy", "Security", "权限"], "x-apple.systempreferences:com.apple.preference.security", .blue("hand.raised.fill")),
            ("辅助功能", ["Accessibility", "AX"], "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility", .blue("accessibility")),
            ("输入监控", ["Input Monitoring", "键盘权限"], "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent", .indigo("keyboard.badge.eye")),
            ("通知", ["Notifications", "提醒"], "x-apple.systempreferences:com.apple.Notifications-Settings.extension", .red("bell.badge.fill")),
            ("桌面与程序坞", ["Desktop", "Dock", "壁纸"], "x-apple.systempreferences:com.apple.Desktop-Settings.extension", .teal("dock.rectangle")),
            ("存储空间", ["Storage", "磁盘", "空间"], "x-apple.systempreferences:com.apple.settings.Storage", .orange("internaldrive.fill")),
            ("软件更新", ["Software Update", "系统更新", "macOS Update"], "x-apple.systempreferences:com.apple.Software-Update-Settings.extension", .slate("arrow.triangle.2.circlepath"))
        ]
        return specs.compactMap { title, aliases, urlString, icon in
            guard let url = URL(string: urlString) else { return nil }
            return LauncherEntry(title, subtitle: "系统设置", aliases: aliases, action: .systemSetting(url), iconStyle: icon)
        }
    }

    static func commandMetadata(for id: String) -> (subtitle: String, aliases: [String], icon: EntryIconStyle) {
        switch id {
        case "capture.edit", "capture.copy": return ("截图", ["Screenshot", "Capture"], .teal("camera.viewfinder"))
        case "capture.ocr", "capture.clipboardOCR": return ("本地文字识别", ["OCR", "识字"], .blue("text.viewfinder"))
        case "capture.translate", "capture.selection", "capture.explain": return ("文本模型网关", ["Translate", "翻译", "解释"], .indigo("text.bubble"))
        case "window.wheel": return ("前台窗口分屏", ["Loop", "Window Layout", "分屏", "轮盘"], .indigo("macwindow.on.rectangle"))
        case "window.maximize": return ("窗口布局", ["Maximize", "全屏", "放大"], .indigo("macwindow"))
        case "window.center": return ("窗口布局", ["Center", "居中"], .indigo("macwindow"))
        case "window.restore": return ("窗口布局", ["Restore", "还原", "撤销布局"], .indigo("arrow.uturn.backward"))
        case let id where id.hasPrefix("window."): return ("窗口布局", ["Window", "分屏", "Snap"], .indigo("rectangle.split.2x1"))
        case "core.settings":
            return ("轻枢", ["Settings", "Preferences", "偏好设置", "设置"], .teal("gearshape.fill"))
        case "core.reveal":
            return ("轻枢", ["Reveal QingShu", "Finder", "安装位置"], .blue("folder.fill"))
        case "core.config":
            return ("轻枢", ["Config JSON", "配置文件", "打开配置"], .indigo("doc.text.fill"))
        case "core.quit":
            return ("轻枢", ["Quit QingShu", "Exit", "退出"], .red("power"))
        case "system.clearClipboard":
            return ("系统操作", ["Clear Clipboard", "清空剪贴板", "清除剪贴板"], .orange("clipboard"))
        case "system.sleepDisplay":
            return ("系统操作", ["Sleep Display", "熄屏", "锁定", "Lock"], .slate("moon.fill"))
        default:
            return ("轻枢", [], .slate("command"))
        }
    }
}
