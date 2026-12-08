import AppKit
import CoreKit
import Sparkle

@MainActor final class MenuBarApp: NSObject, NSApplicationDelegate, NSMenuDelegate, SPUStandardUserDriverDelegate {
    private static let appSupportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("QingShu")
    private static var hasUpdateFeed: Bool {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String else { return false }
        return !feed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var item: NSStatusItem?, hotkeyWarning: NSMenuItem?, updateMenuItem: NSMenuItem?
    private let panels = PanelManager(), hub = HotkeyHub(), registry = ModuleRegistry()
    private let store = ConfigStore(url: appSupportDir.appendingPathComponent("config.json"))
    private let usageStore = UsageStore(url: appSupportDir.appendingPathComponent("usage.json"))
    private var config = Configuration(), loadError: String?, recording = false
    private var updaterController: SPUStandardUpdaterController?

    private weak var windowLoop: WindowLoop?
    private var invokingHold = false
    private var launcherSource: NSRunningApplication?
    private var commandSource: NSRunningApplication?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do { config = try store.load() } catch { loadError = error.localizedDescription }
        Theme.applyAppearance(config.appearance)
        if Self.hasUpdateFeed {
            updaterController = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
        }

        registry.register(ModuleDescriptor(id: "launcher", title: "启动器", permissions: [.globalHotkeys], commands: [.init("launcher.open", "打开启动器")], settingsCommand: "core.settings")) { [weak self] in
            ModuleActions(dispatch: { [weak self] _ in self?.showLauncher() }, onStop: { [weak self] in self?.panels.close("launcher") })
        }
        hub.cancelHold = { [weak self] in self?.windowLoop?.cancelGesture() }
        registry.register(ModuleDescriptor(id: "window", title: "窗口布局", permissions: [.accessibility], commands: WindowCommands.all, settingsCommand: "core.settings")) { [weak self] in
            let module = WindowLoop(source: { [weak self] in
                (self?.commandSource ?? NSWorkspace.shared.frontmostApplication)?.processIdentifier ?? 0
            }, settings: { [weak self] in self?.config ?? Configuration() })
            self?.windowLoop = module
            return ModuleActions(dispatch: { [weak self] command in module.held = self?.invokingHold == true; module.perform(command) }, onStop: { module.stop() })
        }
        registry.register(ModuleDescriptor(id: "capture", title: "截图与 OCR", permissions: [.screenCapture, .accessibility], commands: CaptureCommands.all, settingsCommand: "core.settings")) { [weak self] in
            CaptureModule(settings: { [weak self] in self?.config ?? Configuration() }, sourcePID: { [weak self] in
                let app = self?.commandSource ?? NSWorkspace.shared.frontmostApplication
                return app?.isTerminated == false ? app!.processIdentifier : 0
            })
        }
        registry.register(ModuleDescriptor(id: "fileSearch", title: "本地文件搜索", permissions: [], commands: [], settingsCommand: "core.settings")) {
            ModuleActions { _ in }
        }
        registry.register(ModuleDescriptor(
            id: "core",
            title: "轻枢",
            permissions: [],
            commands: [
                .init("core.settings", "打开轻枢设置"),
                .init("core.reveal", "在访达中显示轻枢"),
                .init("core.config", "在访达中显示配置文件"),
                .init("core.quit", "退出轻枢")
            ]
        )) { [weak self] in
            ModuleActions { [weak self] command in
                guard let self else { return }
                switch command {
                case "core.settings": self.showSettings()
                case "core.reveal": NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                case "core.config":
                    if FileManager.default.fileExists(atPath: self.store.url.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([self.store.url])
                    } else {
                        NSWorkspace.shared.open(self.store.url.deletingLastPathComponent())
                    }
                case "core.quit": NSApp.terminate(nil)
                default: break
                }
            }
        }
        registry.register(ModuleDescriptor(
            id: "system",
            title: "系统操作",
            permissions: [],
            commands: [
                .init("system.clearClipboard", "清空剪贴板"),
                .init("system.sleepDisplay", "关闭显示器")
            ]
        )) {
            ModuleActions { command in
                switch command {
                case "system.clearClipboard":
                    NSPasteboard.general.clearContents()
                case "system.sleepDisplay":
                    let task = Process()
                    task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
                    task.arguments = ["displaysleepnow"]
                    try? task.run()
                default: break
                }
            }
        }

        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength); item = status
        if let url = Bundle.main.url(forResource: "MenuMark", withExtension: "png"), let image = NSImage(contentsOf: url) {
            image.size = NSSize(width: 19, height: 19); image.isTemplate = true; status.button?.image = image
        } else { status.button?.title = "枢" }
        status.button?.toolTip = "轻枢"; status.button?.setAccessibilityLabel("轻枢")
        apply()
        if CommandLine.arguments.contains("--check-updates"), updaterController != nil {
            checkForUpdates()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { if !registry.run("launcher.open") { showSettings() } }; return true
    }
    func applicationDidBecomeActive(_ notification: Notification) { if item != nil { syncHotkeys() } }
    func applicationWillTerminate(_ notification: Notification) {
        hub.stop()
        usageStore.flush()
    }

    private func apply() {
        Theme.applyAppearance(config.appearance)
        registry.apply(config); syncHotkeys()
        let menu = NSMenu(); menu.autoenablesItems = false; menu.delegate = self
        let warning = menu.addItem(withTitle: "⚠︎ 连按修饰键的快捷键未生效，点此修复…", action: #selector(openHotkeyGuide), keyEquivalent: "")
        warning.target = self; hotkeyWarning = warning
        menu.addItem(.separator())
        let open = menu.addItem(withTitle: "打开启动器…", action: #selector(openLauncher), keyEquivalent: ""); open.target = self; open.isEnabled = registry.isEnabled("launcher")
        if registry.isEnabled("capture") {
            let group = menu.addItem(withTitle: "截图与 OCR", action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            for command in CaptureCommands.all {
                let entry = submenu.addItem(withTitle: command.title, action: #selector(runMenuCommand(_:)), keyEquivalent: "")
                entry.target = self; entry.representedObject = command.id
            }
            group.submenu = submenu
        }
        if registry.isEnabled("window") {
            let entry = menu.addItem(withTitle: "窗口布局轮盘…", action: #selector(runMenuCommand(_:)), keyEquivalent: "")
            entry.target = self; entry.representedObject = "window.wheel"
        }
        let settings = menu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ","); settings.target = self
        if updaterController != nil {
            let update = menu.addItem(withTitle: "检查更新…", action: #selector(checkForUpdates), keyEquivalent: ""); update.target = self; updateMenuItem = update
        } else {
            updateMenuItem = nil
        }
        menu.addItem(.separator()); let quit = menu.addItem(withTitle: "退出轻枢", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"); quit.target = NSApp
        item?.menu = menu
        updateHotkeyWarning()
    }

    func menuWillOpen(_ menu: NSMenu) {
        syncHotkeys()
        updateMenuItem?.isEnabled = updaterController?.updater.canCheckForUpdates ?? false
    }

    private func hotkeyHealth() -> HotkeyHealth {
        if recording { return .recording }
        let ids = Set(registry.commands.map(\.id))
        if ids.isDisjoint(with: config.bindings.keys) { return .noBindings }
        // Chords need no permission; only modifier gestures depend on the Accessibility tap.
        if hub.isRunning { return .running }
        return PermissionCenter.accessibilityGranted ? .needsRelaunch : .needsPermission
    }

    private func updateHotkeyWarning() {
        guard let warning = hotkeyWarning, let menu = warning.menu else { return }
        let broken = [.needsPermission, .needsRelaunch].contains(hotkeyHealth())
        warning.isHidden = !broken
        if let index = menu.items.firstIndex(of: warning), index + 1 < menu.items.count { menu.items[index + 1].isHidden = !broken }
        item?.button?.toolTip = broken ? "轻枢：连按修饰键的快捷键未生效，点开菜单查看修复步骤" : "轻枢"
    }

    @objc private func openHotkeyGuide() { showSettings(); (panels.panel("settings") as? SettingsPanel)?.selectPage(.permissions) }

    private func syncHotkeys() {
        guard !recording else { hub.stop(); return }
        let ids = Set(registry.commands.map(\.id)); let bindings = config.bindings.filter { ids.contains($0.key) }
        hub.update(bindings) { [weak self] command, hold in
            guard let self else { return }
            switch hold {
            case .ended: self.windowLoop?.releaseGesture()
            case .cancelled: self.windowLoop?.cancelGesture()
            case .began, nil:
                self.invokingHold = hold == .began; defer { self.invokingHold = false }; self.registry.run(command)
            }
        }
        updateHotkeyWarning()
    }

    @objc private func openLauncher() { registry.run("launcher.open") }

    @objc private func runMenuCommand(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { registry.run(id) }
    }

    private func showLauncher() {
        if let source = NSWorkspace.shared.frontmostApplication, source.processIdentifier != ProcessInfo.processInfo.processIdentifier { launcherSource = source }
        else { launcherSource = nil }
        panels.show("launcher") { [self] in
            let commands = registry.commands.filter { cmd in
                if cmd.id == "launcher.open" { return false }
                if !config.includeSystemCommands && cmd.id.hasPrefix("system.") { return false }
                return true
            }.map { (id: $0.id, title: $0.title) }
            let options = LauncherPanel.Options(
                mode: config.launcherMode,
                dismissOnBlur: config.dismissOnBlur,
                includeSystemSettings: config.includeSystemSettings,
                includeSystemCommands: config.includeSystemCommands,
                includeFiles: registry.isEnabled("fileSearch"),
                fileSearchFolders: config.fileSearchFolders,
                fileSearchShowHidden: config.fileSearchShowHidden
            )
            return LauncherPanel(commands: commands, options: options, usageStore: usageStore) { [weak self] id in
                guard let self else { return }
                self.commandSource = self.launcherSource
                defer { self.commandSource = nil }
                self.registry.run(id)
            }
        }
    }

    private func statusText() -> String {
        if let loadError { return "配置读取失败，已用临时默认值，未覆盖原文件。\n\(loadError)" }
        let enabledCommands = Set(registry.commands.map(\.id))
        if enabledCommands.isDisjoint(with: config.bindings.keys) { return "未监听键盘。菜单栏入口不需要任何权限。" }
        let titles = Dictionary(registry.commands.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        let taken = hub.conflictingChords.compactMap { titles[$0] }.sorted()
        let conflict = taken.isEmpty ? "" : "\n「\(taken.joined(separator: "、"))」的组合键已被其他 App 占用，请换一个，或在那个 App 里解绑。"
        if hub.isRunning { return "全局快捷键已启用。组合键快捷键不需要任何权限。" + conflict }
        return "组合键快捷键已可用；「连按修饰键」手势还需要「\(PermissionCenter.controlTitle)」权限。" + conflict
    }

    @objc private func checkForUpdates() {
        guard let updaterController else { return }
        NSApp.activate(ignoringOtherApps: true)
        updaterController.checkForUpdates(nil)
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard handleShowingUpdate else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { NSApp.activate(ignoringOtherApps: true) }
        } else {
            Task { @MainActor in NSApp.activate(ignoringOtherApps: true) }
        }
    }

    @objc private func showSettings() {
        panels.show("settings") { [self] in
            SettingsPanel(
                read: { [weak self] in (self?.config ?? Configuration(), self?.statusText() ?? "") },
                change: { [weak self] config in self?.persist(config) ?? false },
                suspend: { [weak self] suspend in self?.recording = suspend; self?.syncHotkeys() },
                retry: { [weak self] in self?.syncHotkeys() },
                health: { [weak self] in self?.hotkeyHealth() ?? .noBindings },
                configURL: store.url,
                usageCount: { [weak self] in self?.usageStore.history.itemCount ?? 0 },
                clearUsage: { [weak self] in self?.usageStore.clear() },
                updates: UpdateControls(
                    supported: updaterController != nil,
                    automaticallyChecks: { [weak self] in self?.updaterController?.updater.automaticallyChecksForUpdates ?? false },
                    setAutomaticallyChecks: { [weak self] on in self?.updaterController?.updater.automaticallyChecksForUpdates = on },
                    checkNow: { [weak self] in self?.checkForUpdates() }
                )
            )
        }
    }

    private func persist(_ updated: Configuration) -> Bool {
        do {
            if let loadError { throw NSError(domain: "QingShu", code: 1, userInfo: [NSLocalizedDescriptionKey: "为保护原配置，本次不会覆盖 \(store.url.path)。请修复 JSON 后重新启动。\n\(loadError)"]) }
            try store.save(updated); config = updated; apply(); return true
        } catch {
            let alert = NSAlert(); alert.messageText = "设置未保存"; alert.informativeText = error.localizedDescription; alert.runModal(); return false
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = MenuBarApp(); app.delegate = delegate
app.run()
