import AppKit
import CoreKit
import ServiceManagement

@MainActor
struct UpdateControls {
    var supported: Bool = false
    var automaticallyChecks: () -> Bool = { false }
    var setAutomaticallyChecks: (Bool) -> Void = { _ in }
    var checkNow: () -> Void = {}
}

@MainActor
final class SettingsPanel: NSPanel, NSSearchFieldDelegate {
    enum Page: String, CaseIterable {
        case general, launcher, shortcuts, permissions, about
        case modApps, modFiles, modSystem, modCapture, modWindow

        var title: String {
            switch self {
            case .general: "通用"
            case .launcher: "启动器"
            case .shortcuts: "快捷键"
            case .permissions: "权限与状态"
            case .about: "关于"
            case .modApps: "应用搜索"
            case .modFiles: "文件搜索"
            case .modSystem: "系统设置与命令"
            case .modCapture: "截图与 OCR"
            case .modWindow: "窗口布局"
            }
        }

        var iconStyle: EntryIconStyle {
            switch self {
            case .general: .slate("gearshape.fill")
            case .launcher: .blue("magnifyingglass")
            case .shortcuts: .indigo("command")
            case .permissions: .green("checkmark.shield.fill")
            case .about: .teal("info.circle.fill")
            case .modApps: .blue("square.grid.2x2.fill")
            case .modFiles: .teal("doc.text.magnifyingglass")
            case .modSystem: .orange("slider.horizontal.3")
            case .modCapture: .green("camera.viewfinder")
            case .modWindow: .indigo("macwindow.on.rectangle")
            }
        }

        var tag: String? {
            switch self {
            case .modWindow: nil
            default: nil
            }
        }

        var isModule: Bool {
            switch self {
            case .modApps, .modFiles, .modSystem, .modCapture, .modWindow: true
            default: false
            }
        }
    }

    private let read: () -> (Configuration, String)
    private let change: (Configuration) -> Bool
    private let suspend: (Bool) -> Void
    private let retry: () -> Void
    private let health: () -> HotkeyHealth
    private let configURL: URL
    private let usageCount: () -> Int
    private let clearUsage: () -> Void
    private let updates: UpdateControls
    private var lastHealth: HotkeyHealth?
    private var healthTimer: Timer?

    private let sidebarSearch = NSSearchField()
    private let sidebarStack = NSStackView()
    private let detailTitle = NSTextField(labelWithString: "")
    private let detailScroll = NSScrollView()
    private let detailContainer = NSStackView()
    private var sidebarRows: [Page: SidebarItemView] = [:]
    private var moduleDivider = HairlineView()
    private var moduleHeader = NSTextField(labelWithString: "模块与扩展")

    private var selectedPage: Page = .general
    private var recording = false
    private let mods: [Modifier] = [.option, .command, .control, .shift]
    private let names: [Modifier: String] = [.option: "Option", .command: "Command", .control: "Control", .shift: "Shift"]
    private let symbols: [Modifier: String] = [.control: "⌃", .option: "⌥", .shift: "⇧", .command: "⌘"]
    private var recordingCommand = "launcher.open"

    // Exposed for live updates while recording
    private weak var activeHotkeyButton: NSButton?
    private weak var activeHotkeyHint: NSTextField?
    /// Modifiers seen during this recording; flagsChanged always reaches us even when the final key is taken elsewhere.
    private var recordingSeen = Set<Modifier>()
    /// Models offered by a local Magpie gateway; empty when none answered, nil before the first check.
    private var magpieModels: [String]?
    private var magpieChecking = false
    /// One-line note under a shortcut row after a change: conflicts, duplicates.
    private var notices: [String: (text: String, warning: Bool)] = [:]

    init(read: @escaping () -> (Configuration, String),
         change: @escaping (Configuration) -> Bool,
         suspend: @escaping (Bool) -> Void,
         retry: @escaping () -> Void,
         health: @escaping () -> HotkeyHealth = { .noBindings },
         configURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("QingShu/config.json"),
         usageCount: @escaping () -> Int = { 0 },
         clearUsage: @escaping () -> Void = {},
         updates: UpdateControls = UpdateControls()) {
        self.read = read
        self.change = change
        self.suspend = suspend
        self.retry = retry
        self.health = health
        self.configURL = configURL
        self.usageCount = usageCount
        self.clearUsage = clearUsage
        self.updates = updates

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 610),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        title = "轻枢设置"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false

        configureLayout()
        selectPage(.general)
        startHealthWatch()
    }

    // While the guide matters, re-check once a second so granting in System Settings turns it green here.
    private func startHealthWatch() {
        healthTimer?.invalidate()
        healthTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollHealth() }
        }
    }

    private func pollHealth() {
        guard isVisible, !recording else { return }
        let before = health()
        if before == .needsPermission || before == .needsRelaunch { retry() }
        let now = health()
        if now != lastHealth { refreshUI() }
    }

    private func configureLayout() {
        let root = NSView()
        contentView = root

        // Left translucent sidebar
        let sidebar = NSVisualEffectView()
        sidebar.material = .sidebar
        sidebar.blendingMode = .behindWindow
        sidebar.state = .active

        sidebarSearch.placeholderString = "搜索设置…"
        sidebarSearch.controlSize = .regular
        sidebarSearch.delegate = self

        let brand = makeBrandHeader()

        let sidebarScroll = NSScrollView()
        sidebarScroll.hasVerticalScroller = true
        sidebarScroll.autohidesScrollers = true
        sidebarScroll.drawsBackground = false
        sidebarScroll.scrollerStyle = .overlay

        let sidebarDoc = FlippedView()
        sidebarDoc.translatesAutoresizingMaskIntoConstraints = false
        sidebarStack.orientation = .vertical
        sidebarStack.alignment = .leading
        sidebarStack.spacing = 2
        sidebarStack.translatesAutoresizingMaskIntoConstraints = false
        sidebarDoc.addSubview(sidebarStack)
        sidebarScroll.documentView = sidebarDoc

        moduleHeader.font = .systemFont(ofSize: 11, weight: .semibold)
        moduleHeader.textColor = .tertiaryLabelColor

        let primaryPages = Page.allCases.filter { !$0.isModule }
        let modulePages = Page.allCases.filter { $0.isModule }

        for page in primaryPages {
            let row = makeSidebarRow(page)
            sidebarRows[page] = row
            sidebarStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: sidebarStack.widthAnchor).isActive = true
        }

        let dividerWrap = NSView()
        dividerWrap.translatesAutoresizingMaskIntoConstraints = false
        moduleDivider.translatesAutoresizingMaskIntoConstraints = false
        dividerWrap.addSubview(moduleDivider)
        NSLayoutConstraint.activate([
            dividerWrap.heightAnchor.constraint(equalToConstant: 14),
            moduleDivider.leadingAnchor.constraint(equalTo: dividerWrap.leadingAnchor, constant: 8),
            moduleDivider.trailingAnchor.constraint(equalTo: dividerWrap.trailingAnchor, constant: -8),
            moduleDivider.centerYAnchor.constraint(equalTo: dividerWrap.centerYAnchor),
            moduleDivider.heightAnchor.constraint(equalToConstant: 1)
        ])
        sidebarStack.addArrangedSubview(dividerWrap)
        dividerWrap.widthAnchor.constraint(equalTo: sidebarStack.widthAnchor).isActive = true

        let headerWrap = NSView()
        headerWrap.translatesAutoresizingMaskIntoConstraints = false
        moduleHeader.translatesAutoresizingMaskIntoConstraints = false
        headerWrap.addSubview(moduleHeader)
        NSLayoutConstraint.activate([
            headerWrap.heightAnchor.constraint(equalToConstant: 20),
            moduleHeader.leadingAnchor.constraint(equalTo: headerWrap.leadingAnchor, constant: 10),
            moduleHeader.centerYAnchor.constraint(equalTo: headerWrap.centerYAnchor)
        ])
        sidebarStack.addArrangedSubview(headerWrap)
        headerWrap.widthAnchor.constraint(equalTo: sidebarStack.widthAnchor).isActive = true

        for page in modulePages {
            let row = makeSidebarRow(page)
            sidebarRows[page] = row
            sidebarStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: sidebarStack.widthAnchor).isActive = true
        }

        for v in [sidebarSearch, brand, sidebarScroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            sidebar.addSubview(v)
        }

        NSLayoutConstraint.activate([
            sidebarSearch.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 42),
            sidebarSearch.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            sidebarSearch.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),

            brand.topAnchor.constraint(equalTo: sidebarSearch.bottomAnchor, constant: 12),
            brand.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            brand.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),

            sidebarScroll.topAnchor.constraint(equalTo: brand.bottomAnchor, constant: 10),
            sidebarScroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 8),
            sidebarScroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -8),
            sidebarScroll.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -10),

            sidebarStack.topAnchor.constraint(equalTo: sidebarDoc.topAnchor),
            sidebarStack.leadingAnchor.constraint(equalTo: sidebarDoc.leadingAnchor),
            sidebarStack.trailingAnchor.constraint(equalTo: sidebarDoc.trailingAnchor),
            sidebarStack.bottomAnchor.constraint(equalTo: sidebarDoc.bottomAnchor),
            sidebarDoc.topAnchor.constraint(equalTo: sidebarScroll.contentView.topAnchor),
            sidebarDoc.leadingAnchor.constraint(equalTo: sidebarScroll.contentView.leadingAnchor),
            sidebarDoc.trailingAnchor.constraint(equalTo: sidebarScroll.contentView.trailingAnchor)
        ])

        // Vertical separator
        let vLine = HairlineView()

        // Right detail surface
        let detailSurface = DetailBackgroundView()
        detailTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        detailTitle.textColor = .labelColor

        let headerHairline = HairlineView()

        detailScroll.hasVerticalScroller = true
        detailScroll.autohidesScrollers = true
        detailScroll.drawsBackground = false
        detailScroll.scrollerStyle = .overlay

        let detailDoc = FlippedView()
        detailDoc.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.orientation = .vertical
        detailContainer.alignment = .leading
        detailContainer.spacing = 16
        detailContainer.translatesAutoresizingMaskIntoConstraints = false
        detailDoc.addSubview(detailContainer)
        detailScroll.documentView = detailDoc

        for v in [vLine, detailTitle, headerHairline, detailScroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            detailSurface.addSubview(v)
        }

        for v in [sidebar, detailSurface] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 780),
            root.heightAnchor.constraint(greaterThanOrEqualToConstant: 610),

            sidebar.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 224),

            detailSurface.topAnchor.constraint(equalTo: root.topAnchor),
            detailSurface.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            detailSurface.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            detailSurface.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            detailSurface.widthAnchor.constraint(greaterThanOrEqualToConstant: 556),

            vLine.topAnchor.constraint(equalTo: detailSurface.topAnchor),
            vLine.bottomAnchor.constraint(equalTo: detailSurface.bottomAnchor),
            vLine.leadingAnchor.constraint(equalTo: detailSurface.leadingAnchor),
            vLine.widthAnchor.constraint(equalToConstant: 1),

            detailTitle.topAnchor.constraint(equalTo: detailSurface.topAnchor, constant: 18),
            detailTitle.leadingAnchor.constraint(equalTo: detailSurface.leadingAnchor, constant: 24),

            headerHairline.topAnchor.constraint(equalTo: detailSurface.topAnchor, constant: 48),
            headerHairline.leadingAnchor.constraint(equalTo: detailSurface.leadingAnchor),
            headerHairline.trailingAnchor.constraint(equalTo: detailSurface.trailingAnchor),
            headerHairline.heightAnchor.constraint(equalToConstant: 1),

            detailScroll.topAnchor.constraint(equalTo: headerHairline.bottomAnchor),
            detailScroll.leadingAnchor.constraint(equalTo: detailSurface.leadingAnchor),
            detailScroll.trailingAnchor.constraint(equalTo: detailSurface.trailingAnchor),
            detailScroll.bottomAnchor.constraint(equalTo: detailSurface.bottomAnchor),

            detailContainer.topAnchor.constraint(equalTo: detailDoc.topAnchor, constant: 20),
            detailContainer.leadingAnchor.constraint(equalTo: detailDoc.leadingAnchor, constant: 24),
            detailContainer.trailingAnchor.constraint(equalTo: detailDoc.trailingAnchor, constant: -24),
            detailContainer.bottomAnchor.constraint(equalTo: detailDoc.bottomAnchor, constant: -24),
            detailDoc.topAnchor.constraint(equalTo: detailScroll.contentView.topAnchor),
            detailDoc.leadingAnchor.constraint(equalTo: detailScroll.contentView.leadingAnchor),
            detailDoc.trailingAnchor.constraint(equalTo: detailScroll.contentView.trailingAnchor)
        ])
    }

    private func makeBrandHeader() -> NSView {
        let wrap = NSView()
        let icon = NSImageView()
        icon.image = Theme.badgeImage(for: .teal("sparkle.magnifyingglass"), size: 30)
        let title = NSTextField(labelWithString: "轻枢")
        title.font = .systemFont(ofSize: 13.5, weight: .semibold)
        title.textColor = .labelColor
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.0"
        let sub = NSTextField(labelWithString: "v\(version) · 原生微内核")
        sub.font = .systemFont(ofSize: 11)
        sub.textColor = .secondaryLabelColor

        let textStack = NSStackView(views: [title, sub])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1

        for v in [icon, textStack] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(v)
        }
        NSLayoutConstraint.activate([
            wrap.heightAnchor.constraint(equalToConstant: 36),
            icon.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 30),
            icon.heightAnchor.constraint(equalToConstant: 30),
            textStack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            textStack.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: wrap.trailingAnchor)
        ])
        return wrap
    }

    private func makeSidebarRow(_ page: Page) -> SidebarItemView {
        let item = SidebarItemView(
            title: page.title,
            icon: Theme.badgeImage(for: page.iconStyle, size: 19),
            tag: page.tag
        )
        item.onSelect = { [weak self] in self?.selectPage(page) }
        return item
    }

    func controlTextDidChange(_ obj: Notification) {
        let q = LauncherSearch.normalized(sidebarSearch.stringValue)
        var anyModule = false
        for page in Page.allCases {
            let keys = LauncherSearch.keys(for: [page.title])
            let visible = q.isEmpty || keys.contains { LauncherSearch.score(query: q, in: $0) != nil }
            sidebarRows[page]?.isHidden = !visible
            if page.isModule && visible { anyModule = true }
        }
        moduleDivider.superview?.isHidden = !anyModule
        moduleHeader.superview?.isHidden = !anyModule
    }

    func selectPage(_ page: Page) {
        endRecording()
        selectedPage = page
        for (p, row) in sidebarRows { row.isSelected = (p == page) }
        detailTitle.stringValue = page.title
        rebuildDetail()
    }

    func refreshUI() {
        rebuildDetail()
    }

    private func rebuildDetail() {
        activeHotkeyButton = nil
        activeHotkeyHint = nil
        for view in detailContainer.arrangedSubviews {
            detailContainer.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let (config, status) = read()
        lastHealth = health()
        switch selectedPage {
        case .general: buildGeneralPage(config: config, status: status)
        case .launcher: buildLauncherPage(config: config)
        case .shortcuts: buildShortcutsPage(config: config, status: status)
        case .permissions: buildPermissionsPage(status: status)
        case .modApps: buildAppsModulePage(config: config)
        case .modFiles: buildFilesModulePage(config: config)
        case .modSystem: buildSystemModulePage(config: config)
        case .modCapture: buildCapturePage(config)
        case .modWindow: buildWindowPage(config)
        case .about: buildAboutPage()
        }
    }

    // MARK: - Pages

    private func buildGeneralPage(config: Configuration, status: String) {
        if let health = lastHealth, health == .needsPermission || health == .needsRelaunch {
            buildHotkeyGuide(health)
        }
        let appearanceSeg = NSSegmentedControl(labels: ["跟随系统", "深色", "浅色"], trackingMode: .selectOne, target: self, action: #selector(changeAppearance(_:)))
        appearanceSeg.selectedSegment = AppearancePreference.allCases.firstIndex(of: config.appearance) ?? 0
        addSectionHeader("外观")
        addCard([makeControlRow(title: "主题外观", subtitle: "控制启动器、轮盘与设置窗口的明暗风格", control: appearanceSeg)])

        addSectionHeader("启动")
        addCard([makeToggleRow(title: "登录时自动打开", subtitle: loginItemHint, isOn: SMAppService.mainApp.status == .enabled) { [weak self] on in
            do {
                if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                // 系统要求用户确认时（显示为「需要批准」），打开登录项设置让用户点一下。
                if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
            self?.rebuildDetail()
        }])

        addSectionHeader("运行状态")
        addCard([makeStatusSummaryRow(status: status)])
    }

    private func buildLauncherPage(config: Configuration) {
        addCard([
            makeToggleRow(
                title: "启用启动器",
                subtitle: "关闭后停用快捷键并释放启动器模块",
                isOn: config.enabled["launcher"] != false
            ) { [weak self] on in
                self?.mutate { $0.enabled["launcher"] = on }
            },
            makeHotkeyRow(title: "打开启动器", config: config),
            makeToggleRow(
                title: "失去焦点时自动关闭",
                subtitle: "点击窗口外部或切回其他应用时收起启动器",
                isOn: config.dismissOnBlur
            ) { [weak self] on in
                self?.mutate { $0.dismissOnBlur = on }
            }
        ])

        addSectionHeader("窗口")
        addCard([makeWindowModeRow(current: config.launcherMode)])

        addSectionHeader("搜索内容")
        addCard([
            makeToggleRow(
                title: "自动同时搜索本地文件",
                subtitle: "输入关键词后在结果下方自动展示「文件」分组（支持 Excel、文档、文件夹及拼音）",
                isOn: config.enabled["fileSearch"] != false
            ) { [weak self] on in
                self?.mutate { $0.enabled["fileSearch"] = on }
            },
            makeToggleRow(
                title: "在结果中显示系统设置",
                subtitle: "直接搜索并跳转网络、蓝牙、声音、隐私等系统设置面板",
                isOn: config.includeSystemSettings
            ) { [weak self] on in
                self?.mutate { $0.includeSystemSettings = on }
            },
            makeToggleRow(
                title: "在结果中显示内置系统命令",
                subtitle: "支持清空剪贴板、关闭显示器、打开配置等快捷命令",
                isOn: config.includeSystemCommands
            ) { [weak self] on in
                self?.mutate { $0.includeSystemCommands = on }
            },
            makeInfoRow(
                title: "中文拼音与错字容错",
                subtitle: "自动支持全拼（weixin）、首字母（wx）与单字容错（weixim / YAC→YAB）",
                trailing: "本地离线"
            ),
            makeInfoRow(
                title: "快捷计算",
                subtitle: "直接输入算式（如 128*9、200*15%、(12+8)/4）即时计算，回车复制结果",
                trailing: "本地离线"
            )
        ])

        addSectionHeader("使用习惯")
        let count = usageCount()
        let clearUsageBtn = ClosureButton(title: "清除使用记录") { [weak self] in
            self?.confirmClearUsage()
        }
        clearUsageBtn.controlSize = .small
        clearUsageBtn.isEnabled = count > 0
        addCard([
            makeControlRow(
                title: "按使用习惯排序",
                subtitle: count > 0
                    ? "已记录 \(count) 个常用条目与搜索词偏好，仅保存在本机，不上传。"
                    : "会根据打开频率与搜索词自动优化排序，仅保存在本机，不上传。",
                control: clearUsageBtn
            )
        ])

        addSectionHeader("索引策略")
        addCard([
            makeInfoRow(
                title: "应用扫描目录",
                subtitle: "/Applications、/System/Applications、~/Applications 与 Finder",
                trailing: "按需扫描"
            ),
            makeInfoRow(
                title: "本地文件引擎",
                subtitle: "Spotlight 系统索引（主目录全盘秒搜）+ 常用目录轻量拼音索引，关闭即释放",
                trailing: "双引擎"
            ),
            makeInfoRow(
                title: "内存回收",
                subtitle: "启动器关闭后立即释放窗口对象、图标缓存与临时索引",
                trailing: "已启用"
            )
        ])
    }

    private func buildShortcutsPage(config: Configuration, status: String) {
        addCard([
            makeHotkeyRow(title: "打开启动器", config: config),
            makeStatusSummaryRow(status: status)
        ])

        addSectionHeader("截图与 OCR")
        addCard(CaptureCommands.all.map { makeHotkeyRow(title: $0.title, config: config, command: $0.id) })
        addSectionHeader("窗口布局")
        addCard(WindowCommands.all.map { makeHotkeyRow(title: $0.title, config: config, command: $0.id) })
        addSectionHeader("启动器内置快捷键")
        addCard([
            makeShortcutRefRow("执行当前选中项 / 打开文件", keys: ["↩"]),
            makeShortcutRefRow("打开当前项的操作菜单", keys: ["⌘", "K"]),
            makeShortcutRefRow("在访达中显示应用或文件", keys: ["⌘", "↩"]),
            makeShortcutRefRow("复制选中的文件（可粘贴发送）", keys: ["⌘", "⇧", "C"]),
            makeShortcutRefRow("打开轻枢设置", keys: ["⌘", ","]),
            makeShortcutRefRow("上下切换候选结果", keys: ["↑", "↓"]),
            makeShortcutRefRow("关闭启动器", keys: ["Esc"])
        ])
    }

    private func buildPermissionsPage(status: String) {
        buildHotkeyGuide(lastHealth ?? .noBindings)
        addSectionHeader("按需权限")
        addCard([
            makeInfoRow(title: "启动器和组合键快捷键", subtitle: "如 ⌥Space。用系统快捷键注册，不需要任何权限。", trailing: "无需权限"),
            makePermissionRow(
                title: PermissionCenter.controlTitle,
                subtitle: "只在用窗口布局、划词或「连按修饰键」快捷键时需要。",
                granted: PermissionCenter.accessibilityGranted,
                action: #selector(openAX)
            ),
            makePermissionRow(
                title: "屏幕录制",
                subtitle: "只在截取屏幕时需要。识别剪贴板图片不需要。",
                granted: PermissionCenter.screenCaptureGranted,
                action: #selector(openScreenCapture)
            )
        ])

    }

    private func views(in root: NSView) -> [NSTextField] {
        ((root as? NSTextField).map { [$0] } ?? []) + root.subviews.flatMap { views(in: $0) }
    }


    // MARK: - Hotkey permission guide

    private func buildHotkeyGuide(_ health: HotkeyHealth) {
        let copy = PermissionCenter.runningCopy
        let pane = PermissionCenter.controlTitle
        // A view can only live in one row, so build fresh buttons each time.
        let locateButtons: () -> [NSView] = { [weak self] in
            let reveal = ClosureButton(title: "在访达中显示") { PermissionCenter.revealRunningCopy() }
            let copyPath = ClosureButton(title: "拷贝路径") { [weak self] in
                PermissionCenter.copyRunningPath(); self?.flash(title: "已拷贝路径")
            }
            for b in [reveal, copyPath] { b.controlSize = .small }
            return copy.exists ? [reveal, copyPath] : [copyPath]
        }
        let identity = makeStepRow(
            badge: nil, title: "当前运行的这一份轻枢",
            subtitle: copy.summary, detail: copy.path,
            buttons: locateButtons())

        switch health {
        case .running:
            addCard([makeHeadlineRow(ok: true, title: "快捷键已生效",
                                     subtitle: "你设置的快捷键都可以用了。"),
                     identity])
            return
        case .noBindings:
            addCard([makeInfoRow(title: "还没有设置全局快捷键",
                                 subtitle: "在「快捷键」页录制一个后，这里会告诉你是否需要授权。", trailing: "无需权限"),
                     identity])
            return
        case .recording:
            addCard([makeInfoRow(title: "正在录制快捷键", subtitle: "录制期间暂停监听，结束后自动恢复。", trailing: "已暂停")])
            return
        case .needsRelaunch:
            let relaunch = ClosureButton(title: "重开轻枢") { PermissionCenter.relaunch() }
            addCard([makeHeadlineRow(ok: false, title: "已授权，还差重开一次",
                                     subtitle: "macOS 已允许这份轻枢，但需要退出后重新打开才能开始监听快捷键。",
                                     trailing: relaunch),
                     identity])
            return
        case .needsPermission:
            break
        }

        if !copy.exists {
            let quit = ClosureButton(title: "退出轻枢") { NSApp.terminate(nil) }
            addCard([makeHeadlineRow(ok: false, title: "这份轻枢的文件已被移动或删除",
                                     subtitle: "正在运行的是旧位置上的轻枢，无法给它授权。请先退出，再从新位置双击打开轻枢，然后回到这里按步骤操作。",
                                     trailing: quit),
                     identity])
            return
        }

        let open = ClosureButton(title: "打开系统设置") { PermissionCenter.openAccessibility() }
        let relaunch = ClosureButton(title: "重开轻枢") { PermissionCenter.relaunch() }
        for b in [open, relaunch] { b.controlSize = .small }
        open.keyEquivalent = "\r"
        guard copy.isAdhoc else {
            // Stable signature: macOS recognises every update as the same app, so two steps are enough.
            addCard([
                makeHeadlineRow(ok: false, title: "连按修饰键的快捷键还没生效",
                                subtitle: "组合键（如 ⌥Space）已经可以用；「连按修饰键」手势和窗口布局还需要「\(pane)」权限。授权一次即可，以后更新不用再授权。"),
                makeStepRow(badge: "1", title: "打开系统设置",
                            subtitle: "会直接跳到 隐私与安全性 → \(pane)。", detail: nil, buttons: [open]),
                makeStepRow(badge: "2", title: "打开「轻枢」右侧的开关",
                            subtitle: "如果开关已经开着却没变绿，把它关掉再打开；仍不行就选中它点「−」删掉，回到这里重新点「打开系统设置」。系统提示需要重开时，点「重开轻枢」。",
                            detail: nil, buttons: [relaunch])
            ])
            return
        }
        addCard([
            makeHeadlineRow(ok: false, title: "连按修饰键的快捷键还没生效",
                            subtitle: "组合键（如 ⌥Space）已经可以用；「连按修饰键」手势还需要「\(pane)」权限。这是测试版签名，系统按每次编译单独记授权，按下面 4 步操作。"),
            makeStepRow(badge: "1", title: "打开系统设置",
                        subtitle: "会直接跳到 隐私与安全性 → \(pane)。", detail: nil, buttons: [open]),
            makeStepRow(badge: "2", title: "删掉列表里所有「轻枢」",
                        subtitle: "列表里的「轻枢」可能是旧编译的，即使开着也不作数。逐个选中后点下方的「−」，全部删掉。",
                        detail: nil, buttons: []),
            makeStepRow(badge: "3", title: "点「＋」，添加下面这一份",
                        subtitle: "在弹出的选择窗口里按 ⌘⇧G，粘贴路径后回车；也可以点「在访达中显示」，把选中的轻枢直接拖进列表。",
                        detail: copy.path, buttons: locateButtons()),
            makeStepRow(badge: "4", title: "打开它右侧的开关",
                        subtitle: "回到这里就能看到结果。如果系统提示需要退出重开，或开关已打开但这里一直没变绿，点「重开轻枢」。",
                        detail: nil, buttons: [relaunch])
        ])
        addSectionHeader("核对信息")
        addCard([identity])
    }

    private func flash(title: String) {
        let old = detailTitle.stringValue
        detailTitle.stringValue = title
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            if self?.detailTitle.stringValue == title { self?.detailTitle.stringValue = old }
        }
    }

    private func makeStatusDot(ok: Bool, size: CGFloat = 8) -> NSView {
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = size / 2
        dot.layer?.backgroundColor = (ok ? Theme.statusGreen : Theme.statusAmber).cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: size), dot.heightAnchor.constraint(equalToConstant: size)])
        return dot
    }

    private func makeHeadlineRow(ok: Bool, title: String, subtitle: String, trailing: NSView? = nil) -> NSView {
        let row = NSView()
        let dot = makeStatusDot(ok: ok, size: 10)
        let titleField = NSTextField(labelWithString: title)
        titleField.font = .systemFont(ofSize: 15, weight: .semibold)
        titleField.textColor = ok ? Theme.statusGreen : Theme.statusAmber
        let sub = NSTextField(wrappingLabelWithString: subtitle)
        sub.font = .systemFont(ofSize: 12)
        sub.textColor = .secondaryLabelColor
        let text = NSStackView(views: [titleField, sub])
        text.orientation = .vertical; text.alignment = .leading; text.spacing = 3
        var views: [NSView] = [dot, text]
        if let trailing { trailing.setContentHuggingPriority(.required, for: .horizontal); views.append(trailing) }
        for v in views { v.translatesAutoresizingMaskIntoConstraints = false; row.addSubview(v) }
        var constraints = [
            dot.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            dot.centerYAnchor.constraint(equalTo: titleField.centerYAnchor),
            text.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 10),
            text.topAnchor.constraint(equalTo: row.topAnchor, constant: 14),
            text.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -14)
        ]
        if let trailing {
            constraints += [trailing.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
                            trailing.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                            text.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -16)]
        } else {
            constraints.append(text.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor, constant: -16))
        }
        NSLayoutConstraint.activate(constraints)
        return row
    }

    /// Numbered step: badge, title, explanation, optional selectable monospaced detail, buttons underneath.
    private func makeStepRow(badge: String?, title: String, subtitle: String, detail: String?, buttons: [NSView]) -> NSView {
        let row = NSView()
        let titleField = NSTextField(labelWithString: title)
        titleField.font = .systemFont(ofSize: 13.5, weight: .medium)
        let sub = NSTextField(wrappingLabelWithString: subtitle)
        sub.font = .systemFont(ofSize: 11.5)
        sub.textColor = .secondaryLabelColor
        let text = NSStackView(views: [titleField, sub])
        text.orientation = .vertical; text.alignment = .leading; text.spacing = 3
        if let detail {
            let path = NSTextField(wrappingLabelWithString: detail)
            path.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
            path.textColor = .labelColor
            path.isSelectable = true
            text.addArrangedSubview(path)
            text.setCustomSpacing(6, after: sub)
        }
        if !buttons.isEmpty {
            let bar = NSStackView(views: buttons)
            bar.spacing = 8
            text.addArrangedSubview(bar)
            text.setCustomSpacing(8, after: text.arrangedSubviews[text.arrangedSubviews.count - 2])
        }
        text.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(text)
        var leading = row.leadingAnchor, inset: CGFloat = 16
        if let badge {
            let circle = NSTextField(labelWithString: badge)
            circle.font = .systemFont(ofSize: 11, weight: .bold)
            circle.alignment = .center
            circle.textColor = .white
            circle.translatesAutoresizingMaskIntoConstraints = false
            let holder = NSView(); holder.translatesAutoresizingMaskIntoConstraints = false
            holder.wantsLayer = true; holder.layer?.backgroundColor = Theme.accent.cgColor; holder.layer?.cornerRadius = 10
            holder.addSubview(circle); row.addSubview(holder)
            NSLayoutConstraint.activate([
                holder.widthAnchor.constraint(equalToConstant: 20), holder.heightAnchor.constraint(equalToConstant: 20),
                holder.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
                holder.centerYAnchor.constraint(equalTo: titleField.centerYAnchor),
                circle.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
                circle.centerYAnchor.constraint(equalTo: holder.centerYAnchor)
            ])
            leading = holder.trailingAnchor; inset = 10
        }
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leading, constant: inset),
            text.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor, constant: -16),
            text.topAnchor.constraint(equalTo: row.topAnchor, constant: 12),
            text.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -12)
        ])
        return row
    }

    private func buildAppsModulePage(config: Configuration) {
        addCard([
            makeInfoRow(
                title: "本地应用搜索",
                subtitle: "读取访达真实图标与本地化名称，支持英文名与中文名双语检索。随启动器开关一起启用或关闭。",
                trailing: config.enabled["launcher"] != false ? "已启用" : "已关闭"
            ),
            makeInfoRow(
                title: "中文输入法兼容",
                subtitle: "识别 markedText 组合状态，候选词未上屏时按回车仅上屏不误触发",
                trailing: "已验证"
            )
        ])
    }

    private func buildFilesModulePage(config: Configuration) {
        addCard([
            makeToggleRow(
                title: "启用本地文件搜索",
                subtitle: "输入后自动与结果同屏展示「文件」分组；支持文件名、日期片段（如 11.12）、后缀与中文拼音",
                isOn: config.enabled["fileSearch"] != false
            ) { [weak self] on in
                self?.mutate { $0.enabled["fileSearch"] = on }
            },
            makeToggleRow(
                title: "包含隐藏文件与目录",
                subtitle: "默认跳过 .git、node_modules、Office 临时锁文件（~$）与系统缓存",
                isOn: config.fileSearchShowHidden
            ) { [weak self] on in
                self?.mutate { $0.fileSearchShowHidden = on }
            }
        ])

        addSectionHeader("搜索目录范围")

        let addBtn = ClosureButton(title: "添加文件夹…") { [weak self] in
            self?.pickSearchFolder()
        }
        addBtn.controlSize = .small

        let resetBtn = ClosureButton(title: "恢复默认") { [weak self] in
            self?.mutate { $0.fileSearchFolders = [] }
        }
        resetBtn.controlSize = .small
        resetBtn.isEnabled = !config.fileSearchFolders.isEmpty

        let actions = NSStackView(views: [addBtn, resetBtn])
        actions.spacing = 6
        actions.alignment = .centerY

        var scopeRows: [NSView] = [
            makeControlRow(
                title: config.fileSearchFolders.isEmpty ? "当前使用默认范围" : "已指定 \(config.fileSearchFolders.count) 个目录",
                subtitle: config.fileSearchFolders.isEmpty
                    ? "Spotlight 覆盖主目录（~），同时对 桌面 / 文稿 / 下载 开启轻量拼音增强"
                    : "仅在以下目录内搜索并建立轻量拼音索引",
                control: actions
            )
        ]

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for folder in config.fileSearchFolders {
            let display = folder.hasPrefix(home) ? "~" + folder.dropFirst(home.count) : folder
            let removeBtn = ClosureButton(title: "移除") { [weak self] in
                self?.mutate { $0.fileSearchFolders.removeAll { $0 == folder } }
            }
            removeBtn.controlSize = .small
            scopeRows.append(makeControlRow(title: URL(fileURLWithPath: folder).lastPathComponent, subtitle: display, control: removeBtn))
        }
        addCard(scopeRows)

        addSectionHeader("办公文件快捷动作")
        addCard([
            makeShortcutRefRow("直接打开表格 / 文档 / 文件夹", keys: ["↩"]),
            makeShortcutRefRow("在访达中定位所在文件夹", keys: ["⌘", "↩"]),
            makeShortcutRefRow("复制文件本身（可直接粘贴发微信 / 邮件）", keys: ["⌘", "⇧", "C"]),
            makeShortcutRefRow("更多操作（复制路径、打开所在文件夹）", keys: ["⌘", "K"])
        ])
    }

    private func pickSearchFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "添加到搜索范围"
        panel.beginSheetModal(for: self) { [weak self] response in
            guard response == .OK else { return }
            let paths = panel.urls.map(\.path)
            Task { @MainActor [weak self] in
                self?.mutate { config in
                    for p in paths where !config.fileSearchFolders.contains(p) {
                        config.fileSearchFolders.append(p)
                    }
                }
            }
        }
    }

    private func buildSystemModulePage(config: Configuration) {
        addCard([
            makeToggleRow(
                title: "系统设置快捷入口",
                subtitle: "包含通用、外观、Wi-Fi、蓝牙、声音、显示器、键盘、隐私等 16 项",
                isOn: config.includeSystemSettings
            ) { [weak self] on in
                self?.mutate { $0.includeSystemSettings = on }
            },
            makeToggleRow(
                title: "内置系统命令",
                subtitle: "清空剪贴板、熄屏、打开轻枢设置、打开配置文件等",
                isOn: config.includeSystemCommands
            ) { [weak self] on in
                self?.mutate { $0.includeSystemCommands = on }
            }
        ])
    }

    /// One page, top to bottom: switch → wheel → direct shortcuts → layout options → permission.
    private func buildWindowPage(_ config: Configuration) {
        addCard([makeToggleRow(title: "启用窗口布局", subtitle: "关闭后轮盘和下面所有窗口快捷键都停用。", isOn: config.enabled["window"] != false) { [weak self] on in self?.mutate { $0.enabled["window"] = on } }])

        addSectionHeader("轮盘")
        let gestureHint: String
        switch config.bindings[WindowCommands.wheel] {
        case let .doubleTap(mod): gestureHint = "轻点一次 \(names[mod]!)，第二次按住并移动指针，松开即应用，Esc 取消。"
        case .chord: gestureHint = "按下后移动指针或用 Tab 选择，点击或回车应用，Esc 取消。"
        case nil: gestureHint = "未设置快捷键时，可从菜单栏或启动器打开。推荐「连按两下 ⌥」，可按住拖选。"
        }
        addCard([makeHotkeyRow(title: "打开轮盘", config: config, command: WindowCommands.wheel),
                 makeInfoRow(title: "怎么用", subtitle: gestureHint, trailing: ""),
                 makeInfoRow(title: "九种布局", subtitle: "上下左右是半屏，斜向是四个角，中心是最大化。选中时会预览落点。", trailing: "")])

        addSectionHeader("半屏快捷键")
        addNoteText("不打开轮盘，直接把前台窗口移到对应位置。连按同一个键可以切换宽度（见下方「连按切换宽度」）。")
        addCard([WindowTile.left, .right, .top, .bottom].map { makeHotkeyRow(title: $0.title, config: config, command: $0.commandID) })

        addSectionHeader("四角快捷键")
        addCard([WindowTile.upperLeft, .upperRight, .lowerLeft, .lowerRight].map { makeHotkeyRow(title: $0.title, config: config, command: $0.commandID) })

        addSectionHeader("最大化、居中与恢复")
        addCard([makeHotkeyRow(title: WindowTile.maximize.title, config: config, command: WindowTile.maximize.commandID),
                 makeHotkeyRow(title: "窗口居中", config: config, command: WindowCommands.center),
                 makeHotkeyRow(title: "恢复原大小", config: config, command: WindowCommands.restore)])
        addNoteText("「窗口居中」保持当前大小。「恢复原大小」把窗口放回第一次被轻枢排列之前的位置和大小。")

        addSectionHeader("布局效果")
        let value = NSTextField(labelWithString: "\(Int(config.windowGap)) pt")
        value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium); value.textColor = .secondaryLabelColor
        let slider = ClosureSlider(value: config.windowGap, range: 0...20, ticks: 11) { [weak self] v in
            value.stringValue = "\(Int(v)) pt"
            self?.mutate { $0.windowGap = v }
        } live: { v in value.stringValue = "\(Int(v)) pt" }
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: 150).isActive = true
        let gapControl = NSStackView(views: [slider, value]); gapControl.spacing = 8
        value.widthAnchor.constraint(equalToConstant: 38).isActive = true
        addCard([makeControlRow(title: "窗口间距", subtitle: "窗口之间、窗口与屏幕边缘留出的空隙。0 为紧贴。", control: gapControl),
                 makeToggleRow(title: "连按切换宽度", subtitle: "连按同一个半屏快捷键，宽度在 1/2 → 1/3 → 2/3 之间切换。", isOn: config.windowCycle) { [weak self] on in self?.mutate { $0.windowCycle = on } }])

        addSectionHeader("权限")
        addCard([makePermissionRow(title: PermissionCenter.controlTitle, subtitle: "移动和调整窗口需要这个权限，不读取窗口内容，也不需要屏幕录制。", granted: PermissionCenter.accessibilityGranted, action: #selector(openAX))])
    }

    private func buildCapturePage(_ config: Configuration) {
        addCard([makeToggleRow(title: "启用截图与 OCR", subtitle: "从菜单栏或启动器调用。快捷键可单独设置。", isOn: config.enabled["capture"] != false) { [weak self] enabled in
            self?.mutate { $0.enabled["capture"] = enabled }
        }])
        buildTranslateSection(config)
        addSectionHeader("快捷键")
        addCard(CaptureCommands.all.map { makeHotkeyRow(title: $0.title, config: config, command: $0.id) })
    }

    /// Translation: Magpie is picked up automatically; a custom AI endpoint or the system translator covers everyone else.
    private func buildTranslateSection(_ config: Configuration) {
        if magpieModels == nil && !magpieChecking { recheckMagpie() }
        let custom = config.gatewayEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let status: String
        if !custom.isEmpty { status = "自定义接口：\(URL(string: custom)?.host ?? custom) · \(config.gatewayModel.isEmpty ? "未填模型" : config.gatewayModel)" }
        else if magpieChecking { status = "正在检测本机 Magpie…" }
        else if magpieModels?.isEmpty == false { status = "本机 Magpie 网关，已自动接入，无需设置。" }
        else if SystemTranslator.isAvailable { status = "系统自带翻译（离线）。打开 Magpie 或填写下面的 AI 接口后，还能用「解释选中文字」。" }
        else { status = "还没有可用的翻译方式：打开 Magpie，或填写下面的 AI 接口。" }
        let recheck = ClosureButton(title: "重新检测") { [weak self] in self?.recheckMagpie() }
        recheck.controlSize = .small
        var rows: [NSView] = [makeControlRow(title: "翻译方式", subtitle: status, control: recheck)]
        if custom.isEmpty, let models = magpieModels, !models.isEmpty {
            let popup = NSPopUpButton(); popup.addItems(withTitles: models)
            let current = models.contains(config.gatewayModel) ? config.gatewayModel : MagpieGateway.preferred(models)
            popup.selectItem(withTitle: current); popup.target = self; popup.action = #selector(pickMagpieModel(_:))
            popup.widthAnchor.constraint(equalToConstant: 265).isActive = true
            rows.append(makeControlRow(title: "模型", subtitle: "默认选了快一点、便宜一点的模型，翻译够用。", control: popup))
        }
        addSectionHeader("翻译")
        addCard(rows)

        addSectionHeader("自定义 AI 接口（可选）")
        let endpoint = NSTextField(string: config.gatewayEndpoint)
        endpoint.placeholderString = "https://api.openai.com/v1/chat/completions"
        let model = NSTextField(string: custom.isEmpty ? "" : config.gatewayModel)
        model.placeholderString = "例如 gpt-4o-mini、deepseek-chat"
        let key = NSSecureTextField(string: "")
        key.placeholderString = custom.isEmpty || GatewayKey.read(for: custom) == nil ? "API Key，保存在钥匙串里" : "已保存，留空不修改"
        for field in [endpoint, model, key] { field.widthAnchor.constraint(equalToConstant: 265).isActive = true }
        let save = ClosureButton(title: "保存") { [weak self, weak endpoint, weak model, weak key] in
            guard let endpoint, let model, let key, (endpoint.currentEditor() as? NSTextView)?.hasMarkedText() != true,
                  (model.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            let url = endpoint.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !url.isEmpty, !key.stringValue.isEmpty { GatewayKey.save(key.stringValue, for: url) }
            self?.mutate { $0.gatewayEndpoint = url; $0.gatewayModel = model.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        let clear = ClosureButton(title: "不用了") { [weak self] in
            if !custom.isEmpty { GatewayKey.save("", for: custom) }
            self?.mutate { $0.gatewayEndpoint = ""; $0.gatewayModel = "" }
        }
        clear.isEnabled = !custom.isEmpty
        let buttons = NSStackView(views: [clear, save]); buttons.spacing = 8
        addCard([makeControlRow(title: "接口地址", subtitle: "没有 Magpie 时用。兼容 OpenAI Chat Completions 的服务都可以。", control: endpoint),
                 makeControlRow(title: "模型", subtitle: nil, control: model),
                 makeControlRow(title: "API Key", subtitle: "只存在这台 Mac 的钥匙串里，不写进配置文件。", control: key),
                 makeControlRow(title: "", subtitle: "填了就优先用它；点「不用了」回到 Magpie 或系统翻译。只会发送你选中或识别出的文字。", control: buttons)])
    }

    private func recheckMagpie() {
        magpieChecking = true
        Task { [weak self] in
            let models = await MagpieGateway.models()
            guard let self else { return }
            self.magpieModels = models ?? []; self.magpieChecking = false
            if self.selectedPage == .modCapture { self.refreshUI() }
        }
    }

    @objc private func pickMagpieModel(_ sender: NSPopUpButton) {
        guard let title = sender.titleOfSelectedItem else { return }
        mutate { $0.gatewayModel = title }
    }

    private func buildPlannedModulePage(badge: String, heading: String, summary: String, highlights: [(String, String)]) {
        let hero = SurfaceCardView()
        let tag = PillTagView(badge)
        let titleLabel = NSTextField(labelWithString: heading)
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textColor = .labelColor
        let body = NSTextField(wrappingLabelWithString: summary)
        body.font = .systemFont(ofSize: 13)
        body.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [tag, titleLabel, body])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        hero.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: hero.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: hero.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: hero.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: hero.trailingAnchor, constant: -16)
        ])
        addFullWidth(hero)

        addSectionHeader("架构设计")
        addCard(highlights.map { makeInfoRow(title: $0.0, subtitle: $0.1, trailing: "规划中") })
    }

    private func buildAboutPage() {
        let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let buildNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let versionText = buildNumber.map { "v\(shortVersion) (\($0))" } ?? "v\(shortVersion)"

        addSectionHeader("版本与更新")
        var versionRows: [NSView] = [
            makeInfoRow(title: "当前版本", subtitle: "纯原生 Swift / AppKit 微内核效率工具", trailing: versionText)
        ]
        if updates.supported {
            let checkBtn = ClosureButton(title: "检查更新") { [weak self] in
                self?.updates.checkNow()
            }
            versionRows.append(makeControlRow(title: "检查更新", subtitle: "从 GitHub Releases 获取新版本", control: checkBtn))
            versionRows.append(makeToggleRow(
                title: "自动检查更新",
                subtitle: "在后台定期检查新版本",
                isOn: updates.automaticallyChecks()
            ) { [weak self] on in
                self?.updates.setAutomaticallyChecks(on)
            })
        } else {
            versionRows.append(makeInfoRow(title: "应用更新", subtitle: "自己编译的版本，请用 git pull 后运行安装脚本更新", trailing: "自编译"))
        }
        addCard(versionRows)

        let revealBtn = NSButton(title: "在访达中显示", target: self, action: #selector(revealConfig))
        revealBtn.bezelStyle = .rounded

        addSectionHeader("配置")
        addCard([
            makeInfoRow(title: "配置文件", subtitle: configURL.path, trailing: "JSON"),
            makeControlRow(title: "本地配置目录", subtitle: "跨平台标准 JSON 格式，随时备份或迁移", control: revealBtn)
        ])
    }

    // MARK: - Card & Row Builders

    private func addFullWidth(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: detailContainer.widthAnchor).isActive = true
    }

    private func addSectionHeader(_ text: String) {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12.5, weight: .semibold)
        label.textColor = .secondaryLabelColor
        addFullWidth(label)
    }

    /// Small grey explanation under a section header or card.
    private func addNoteText(_ text: String) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11.5); label.textColor = .tertiaryLabelColor
        addFullWidth(label)
    }

    private func addCard(_ rows: [NSView]) {
        let card = SurfaceCardView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor)
        ])

        for (index, row) in rows.enumerated() {
            if index > 0 {
                let wrap = NSView()
                let line = HairlineView()
                line.translatesAutoresizingMaskIntoConstraints = false
                wrap.translatesAutoresizingMaskIntoConstraints = false
                wrap.addSubview(line)
                NSLayoutConstraint.activate([
                    wrap.heightAnchor.constraint(equalToConstant: 1),
                    line.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 16),
                    line.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -16),
                    line.topAnchor.constraint(equalTo: wrap.topAnchor),
                    line.bottomAnchor.constraint(equalTo: wrap.bottomAnchor)
                ])
                stack.addArrangedSubview(wrap)
                wrap.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            row.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        addFullWidth(card)
    }

    private func makeRowBase(title: String, subtitle: String?, trailing: NSView) -> NSView {
        let row = NSView()
        let titleField = NSTextField(labelWithString: title)
        titleField.font = .systemFont(ofSize: 13.5, weight: .medium)
        titleField.textColor = .labelColor

        let leftStack = NSStackView(views: [titleField])
        leftStack.orientation = .vertical
        leftStack.alignment = .leading
        leftStack.spacing = 2

        if let subtitle, !subtitle.isEmpty {
            let sub = NSTextField(wrappingLabelWithString: subtitle)
            sub.font = .systemFont(ofSize: 11.5)
            sub.textColor = .secondaryLabelColor
            leftStack.addArrangedSubview(sub)
        }

        trailing.setContentHuggingPriority(.required, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)

        for v in [leftStack, trailing] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(v)
        }
        NSLayoutConstraint.activate([
            leftStack.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            leftStack.topAnchor.constraint(equalTo: row.topAnchor, constant: 12),
            leftStack.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -12),
            leftStack.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -16),

            trailing.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            trailing.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private var loginItemHint: String {
        switch SMAppService.mainApp.status {
        case .requiresApproval: "需要在系统设置的「登录项」里允许轻枢。"
        case .enabled: "开机登录后轻枢会在菜单栏自动出现。"
        default: "开机登录后自动在菜单栏启动，不需要额外权限。"
        }
    }

    private func makeToggleRow(title: String, subtitle: String?, isOn: Bool, onChange: @escaping (Bool) -> Void) -> NSView {
        let toggle = ClosureSwitch(isOn: isOn, onChange: onChange)
        toggle.controlSize = .small
        return makeRowBase(title: title, subtitle: subtitle, trailing: toggle)
    }

    private func makeControlRow(title: String, subtitle: String?, control: NSView) -> NSView {
        makeRowBase(title: title, subtitle: subtitle, trailing: control)
    }

    private func makeInfoRow(title: String, subtitle: String?, trailing: String) -> NSView {
        let label = NSTextField(labelWithString: trailing)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabelColor
        return makeRowBase(title: title, subtitle: subtitle, trailing: label)
    }

    private func makeShortcutRefRow(_ title: String, keys: [String]) -> NSView {
        let stack = NSStackView(views: keys.map { KeycapView($0) })
        stack.spacing = 4
        stack.alignment = .centerY
        return makeRowBase(title: title, subtitle: nil, trailing: stack)
    }

    private func makePermissionRow(title: String, subtitle: String, granted: Bool, action: Selector) -> NSView {
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = (granted ? Theme.statusGreen : Theme.statusAmber).cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8)])

        let stateLabel = NSTextField(labelWithString: granted ? "已授权" : "本 App 未获授权")
        stateLabel.font = .systemFont(ofSize: 12, weight: .medium)
        stateLabel.textColor = granted ? Theme.statusGreen : Theme.statusAmber

        let button = NSButton(title: "前往设置…", target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small

        let right = NSStackView(views: [dot, stateLabel, button])
        right.spacing = 8
        right.alignment = .centerY
        return makeRowBase(title: title, subtitle: subtitle, trailing: right)
    }

    private func makeStatusSummaryRow(status: String) -> NSView {
        let refreshBtn = NSButton(title: "重新检测", target: self, action: #selector(check))
        refreshBtn.bezelStyle = .rounded
        refreshBtn.controlSize = .small
        return makeRowBase(title: "当前热键引擎", subtitle: status, trailing: refreshBtn)
    }

    private func makeHotkeyRow(title: String, config: Configuration, command: String = "launcher.open") -> NSView {
        let current = config.bindings[command]
        let isRecording = recording && recordingCommand == command

        let pill = ShortcutPill(hotkey: current, recording: isRecording)
        pill.identifier = .init(command)
        pill.target = self; pill.action = #selector(toggleRecordChord(_:))
        pill.setAccessibilityIdentifier("hotkey-record-button")
        if isRecording { activeHotkeyButton = pill }

        let more = NSButton(image: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "更多快捷键选项")!, target: self, action: #selector(showShortcutMenu(_:)))
        more.identifier = .init(command); more.bezelStyle = .rounded; more.controlSize = .small
        more.toolTip = "推荐组合、连按修饰键、清除"

        let controls = NSStackView(views: [pill, more])
        controls.spacing = 6; controls.alignment = .centerY

        let hint: String
        if isRecording { hint = "按下想要的组合键，例如 ⌥1、⌃⌥K。按 Esc 取消。" }
        else if let notice = notices[command] { hint = notice.text }
        else if case let .doubleTap(m)? = current { hint = "快速连按两下 \(ShortcutKit.name(m))。" + (command == "window.wheel" ? "第二下按住可拖选布局。" : "") }
        else { hint = "" }
        let row = makeRowBase(title: title, subtitle: hint, trailing: controls)
        if let label = views(in: row).first(where: { $0.stringValue == hint && !hint.isEmpty }) {
            if isRecording { activeHotkeyHint = label }
            if let notice = notices[command], !isRecording { label.textColor = notice.warning ? Theme.statusAmber : .secondaryLabelColor }
        }
        return row
    }

    private func makeWindowModeRow(current: LauncherWindowMode) -> NSView {
        let row = NSView()
        let titleField = NSTextField(labelWithString: "窗口模式")
        titleField.font = .systemFont(ofSize: 13.5, weight: .medium)
        titleField.textColor = .labelColor
        let sub = NSTextField(wrappingLabelWithString: "选择打开启动器时的默认展示形态")
        sub.font = .systemFont(ofSize: 11.5)
        sub.textColor = .secondaryLabelColor

        let leftStack = NSStackView(views: [titleField, sub])
        leftStack.orientation = .vertical
        leftStack.alignment = .leading
        leftStack.spacing = 2

        let compactCard = ModePreviewCard(mode: .compact, title: "紧凑模式", selected: current == .compact) { [weak self] in
            self?.mutate { $0.launcherMode = .compact }
        }
        let expandedCard = ModePreviewCard(mode: .expanded, title: "展开模式", selected: current == .expanded) { [weak self] in
            self?.mutate { $0.launcherMode = .expanded }
        }

        let cards = NSStackView(views: [compactCard, expandedCard])
        cards.spacing = 12
        cards.alignment = .top

        for v in [leftStack, cards] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(v)
        }
        NSLayoutConstraint.activate([
            leftStack.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            leftStack.topAnchor.constraint(equalTo: row.topAnchor, constant: 14),
            leftStack.trailingAnchor.constraint(lessThanOrEqualTo: cards.leadingAnchor, constant: -16),

            cards.topAnchor.constraint(equalTo: row.topAnchor, constant: 14),
            cards.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -14),
            cards.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16)
        ])
        return row
    }

    // MARK: - Actions & Hotkey Recording

    private func mutate(_ block: (inout Configuration) -> Void) {
        endRecording()
        var c = read().0
        block(&c)
        _ = change(c)
        refreshUI()
    }



    @objc private func changeAppearance(_ sender: NSSegmentedControl) {
        let all = AppearancePreference.allCases
        guard all.indices.contains(sender.selectedSegment) else { return }
        let pref = all[sender.selectedSegment]
        Theme.applyAppearance(pref)
        mutate { $0.appearance = pref }
    }

    @objc private func toggleRecordChord(_ sender: NSButton) {
        guard let command = sender.identifier?.rawValue else { return }
        if recording && recordingCommand == command { endRecording(); refreshUI(); return }
        startRecording(command)
    }

    private func startRecording(_ command: String) {
        endRecording()
        notices[command] = nil
        recordingCommand = command
        recording = true
        recordingSeen = []
        suspend(true)
        refreshUI()
    }

    private static let commandTitles: [String: String] = {
        var t = ["launcher.open": "打开启动器"]
        for c in CaptureCommands.all + WindowCommands.all { t[c.id] = c.title }
        return t
    }()

    /// Save a shortcut picked from the menu or recorded, with a friendly note instead of an error dialog.
    private func assign(_ hotkey: Hotkey?, to command: String, probeOtherApps: Bool) {
        var config = read().0
        if let hotkey, let other = config.bindings.first(where: { $0.key != command && $0.value == hotkey })?.key {
            notices[command] = (text: "\(ShortcutKit.text(hotkey)) 已用于「\(Self.commandTitles[other] ?? other)」，换一个吧。", warning: true)
            refreshUI(); return
        }
        config.bindings[command] = hotkey
        if let hotkey, let system = ShortcutKit.systemConflict(hotkey) {
            notices[command] = (text: "⚠︎ 与系统的「\(system)」相同，按下时可能触发系统功能。建议换一个。", warning: true)
        } else if let hotkey, probeOtherApps, ShortcutKit.takenByOtherApp(hotkey) {
            notices[command] = (text: "⚠︎ 这个组合可能已被其他 App 使用，如果按下没反应，请换一个。", warning: true)
        } else {
            notices[command] = nil
        }
        _ = change(config)
        refreshUI()
    }

    @objc private func showShortcutMenu(_ sender: NSButton) {
        guard let command = sender.identifier?.rawValue else { return }
        endRecording()
        let menu = shortcutMenu(for: command)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    /// Recommended combos with conflict marks, double-tap gestures, record and clear.
    func shortcutMenu(for command: String) -> NSMenu {
        let config = read().0, current = config.bindings[command]
        let menu = NSMenu(); menu.autoenablesItems = false
        func add(_ title: String, _ hotkey: Hotkey?, note: String? = nil, image: String? = nil) {
            let item = NSMenuItem(title: title, action: #selector(pickShortcut(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = ShortcutChoice(command: command, hotkey: hotkey)
            if let note { item.toolTip = note; item.attributedTitle = Self.menuTitle(title, note: note) }
            if let image { item.image = NSImage(systemSymbolName: image, accessibilityDescription: nil) }
            if let hotkey, hotkey == current { item.state = .on }
            menu.addItem(item)
        }
        let suggestions = ShortcutKit.suggestions(for: command).filter { if case .doubleTap = $0.hotkey { false } else { true } }
        if !suggestions.isEmpty {
            menu.addItem(.sectionHeader(title: "推荐组合"))
            for s in suggestions {
                var note = s.note
                if let other = config.bindings.first(where: { $0.key != command && $0.value == s.hotkey })?.key {
                    note = "已用于「\(Self.commandTitles[other] ?? other)」"
                } else if let system = ShortcutKit.systemConflict(s.hotkey) {
                    note = "⚠︎ 与系统「\(system)」冲突"
                } else if s.hotkey != current, !config.bindings.values.contains(s.hotkey), ShortcutKit.takenByOtherApp(s.hotkey) {
                    note = "⚠︎ 可能已被其他 App 使用"
                }
                add(ShortcutKit.text(s.hotkey), s.hotkey, note: note)
            }
        }
        menu.addItem(.sectionHeader(title: "连按修饰键"))
        for m in ShortcutKit.order {
            add(ShortcutKit.text(.doubleTap(m)), .doubleTap(m), note: command == "window.wheel" && (m == .option || m == .control) ? "推荐" : nil)
        }
        menu.addItem(.separator())
        let record = NSMenuItem(title: "录制新的组合键…", action: #selector(recordFromMenu(_:)), keyEquivalent: "")
        record.target = self; record.representedObject = command; record.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)
        menu.addItem(record)
        add("清除快捷键", nil, image: "xmark.circle")
        menu.items.last?.isEnabled = current != nil
        return menu
    }

    private static func menuTitle(_ title: String, note: String) -> NSAttributedString {
        let text = NSMutableAttributedString(string: title, attributes: [.font: NSFont.menuFont(ofSize: 0)])
        let warning = note.hasPrefix("⚠︎") || note.hasPrefix("已用于")
        text.append(NSAttributedString(string: "   " + note, attributes: [
            .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: warning ? Theme.statusAmber : NSColor.secondaryLabelColor
        ]))
        return text
    }

    @objc private func pickShortcut(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? ShortcutChoice else { return }
        assign(choice.hotkey, to: choice.command, probeOtherApps: false)
    }

    @objc private func recordFromMenu(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? String else { return }
        startRecording(command)
    }



    @objc private func openAX() { PermissionCenter.openAccessibility() }
    @objc private func openScreenCapture() { PermissionCenter.openScreenCapture() }
    @objc private func check() { endRecording(); retry(); refreshUI() }

    private func confirmClearUsage() {
        let alert = NSAlert()
        alert.messageText = "清除使用记录？"
        alert.informativeText = "将清空所有条目的打开频率与搜索词排序偏好，不影响其他设置。"
        alert.addButton(withTitle: "清除")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: self) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.clearUsage()
                self.rebuildDetail()
                self.flash(title: "已清除使用记录")
            }
        }
    }
    @objc private func revealConfig() {
        if FileManager.default.fileExists(atPath: configURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([configURL])
        } else {
            NSWorkspace.shared.open(configURL.deletingLastPathComponent())
        }
    }

    private func endRecording() {
        if recording {
            recording = false
            suspend(false)
        }
    }

    override func becomeKey() {
        super.becomeKey()
        if !recording && (selectedPage == .permissions || selectedPage == .modWindow) { retry(); refreshUI() }
    }

    override func resignKey() {
        super.resignKey()
        if recording { endRecording(); refreshUI() }
    }

    override func close() {
        healthTimer?.invalidate(); healthTimer = nil
        endRecording()
        super.close()
    }

    override func sendEvent(_ event: NSEvent) {
        if recording, event.type == .flagsChanged { showRecordingModifiers(event.modifierFlags); return }
        guard recording, event.type == .keyDown else { super.sendEvent(event); return }
        if event.keyCode == 53 {
            endRecording()
            refreshUI()
            return
        }
        var m = Set<Modifier>()
        let flags = event.modifierFlags
        if flags.contains(.option) { m.insert(.option) }
        if flags.contains(.shift) { m.insert(.shift) }
        if flags.contains(.control) { m.insert(.control) }
        if flags.contains(.command) { m.insert(.command) }
        guard !m.isEmpty else {
            activeHotkeyHint?.stringValue = "要同时按住 ⌘、⌥、⌃、⇧ 中至少一个，再按这个键。"
            return
        }
        let command = recordingCommand
        // Probe other apps now, while QingShu's own shortcuts are still paused.
        let hotkey = Hotkey.chord(key: event.keyCode, modifiers: m)
        let taken = ShortcutKit.takenByOtherApp(hotkey)
        recording = false
        assign(hotkey, to: command, probeOtherApps: false)
        if taken, notices[command] == nil {
            notices[command] = (text: "⚠︎ 这个组合可能已被其他 App 使用，如果按下没反应，请换一个。", warning: true)
        }
        suspend(false)
        refreshUI()
    }
}

extension SettingsPanel {
    /// Live feedback while recording, so a combo swallowed by another app does not look like a dead button.
    fileprivate func showRecordingModifiers(_ flags: NSEvent.ModifierFlags) {
        var held = Set<Modifier>()
        if flags.contains(.control) { held.insert(.control) }
        if flags.contains(.option) { held.insert(.option) }
        if flags.contains(.shift) { held.insert(.shift) }
        if flags.contains(.command) { held.insert(.command) }
        if !held.isEmpty {
            recordingSeen.formUnion(held)
            (activeHotkeyButton as? ShortcutPill)?.showLive(ShortcutKit.order.filter(held.contains).map(ShortcutKit.symbol))
            activeHotkeyHint?.stringValue = "继续按住，再按一个普通键（字母、数字、空格等）。"
        } else if !recordingSeen.isEmpty {
            (activeHotkeyButton as? ShortcutPill)?.showLive([])
            activeHotkeyHint?.stringValue = "没收到后面那个键：这个组合可能已被系统或其他 App（如 Raycast、输入法切换）占用，请换一个。只想用修饰键的话，点 ⌄ 选「连按修饰键」。"
        }
    }
}

// MARK: - Supporting Controls

/// Menu payload: which command gets which shortcut (nil clears it).
private final class ShortcutChoice: NSObject {
    let command: String, hotkey: Hotkey?
    init(command: String, hotkey: Hotkey?) { self.command = command; self.hotkey = hotkey }
}

/// The shortcut shown as keycaps; click to record. Recording shows held modifiers live.
@MainActor
final class ShortcutPill: NSButton {
    private let stack = NSStackView()
    private let recordingNow: Bool
    init(hotkey: Hotkey?, recording: Bool) {
        recordingNow = recording
        super.init(frame: .zero)
        title = ""; isBordered = false; wantsLayer = true
        stack.spacing = 3; stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor), stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            heightAnchor.constraint(equalToConstant: 28), widthAnchor.constraint(greaterThanOrEqualToConstant: 92)
        ])
        if recording { showLive([]) }
        else if let hotkey {
            if case .doubleTap = hotkey { stack.addArrangedSubview(Self.caption("连按")) }
            for cap in ShortcutKit.keycaps(hotkey) { stack.addArrangedSubview(KeycapView(cap)) }
            setAccessibilityLabel(ShortcutKit.text(hotkey))
        } else {
            stack.addArrangedSubview(Self.icon("record.circle"))
            stack.addArrangedSubview(Self.caption("录制快捷键"))
            setAccessibilityLabel("录制快捷键")
        }
        toolTip = recording ? "按 Esc 取消" : "点击重新录制"
    }
    required init?(coder: NSCoder) { nil }

    /// While recording: held modifiers as keycaps followed by a waiting hint.
    func showLive(_ symbols: [String]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for s in symbols { stack.addArrangedSubview(KeycapView(s)) }
        stack.addArrangedSubview(Self.caption(symbols.isEmpty ? "请按下组合键…" : "＋ 再按一个键"))
        setAccessibilityLabel(symbols.isEmpty ? "正在录制" : symbols.joined())
    }

    private static func caption(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .medium); label.textColor = .secondaryLabelColor
        return label
    }
    private static func icon(_ name: String) -> NSImageView {
        let view = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: nil)!)
        view.contentTintColor = .secondaryLabelColor; view.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        return view
    }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 7
        layer?.backgroundColor = Theme.searchFieldFill.cgColor
        layer?.borderWidth = recordingNow ? 1.5 : 0.75
        layer?.borderColor = (recordingNow ? Theme.accent : Theme.keycapBorder).cgColor
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

@MainActor
private final class ClosureButton: NSButton {
    private let onClick: () -> Void
    init(title: String, onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        target = self
        action = #selector(pressed)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func pressed() { onClick() }
}

@MainActor
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class DetailBackgroundView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Theme.settingsDetailBackground.cgColor
    }
}

@MainActor
private final class SidebarItemView: NSView {
    var onSelect: (() -> Void)?
    var isSelected = false { didSet { needsDisplay = true; updateLayer() } }
    private var hovered = false { didSet { if oldValue != hovered { updateLayer() } } }
    private var tracking: NSTrackingArea?

    init(title: String, icon: NSImage, tag: String?) {
        super.init(frame: .zero)
        wantsLayer = true
        let imageView = NSImageView(image: icon)
        imageView.imageScaling = .scaleProportionallyDown

        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail

        for v in [imageView, label] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }

        var constraints = [
            heightAnchor.constraint(equalToConstant: 30),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 19),
            imageView.heightAnchor.constraint(equalToConstant: 19),
            label.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 9),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ]

        if let tag {
            let pill = PillTagView(tag)
            pill.translatesAutoresizingMaskIntoConstraints = false
            addSubview(pill)
            constraints += [
                pill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                pill.centerYAnchor.constraint(equalTo: centerYAnchor),
                label.trailingAnchor.constraint(lessThanOrEqualTo: pill.leadingAnchor, constant: -6)
            ]
        } else {
            constraints.append(label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8))
        }
        NSLayoutConstraint.activate(constraints)
    }

    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 7
        if isSelected {
            layer?.backgroundColor = Theme.rowSelection.cgColor
        } else if hovered {
            layer?.backgroundColor = Theme.rowHover.cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onSelect?() }
    }
}

@MainActor
private final class ClosureSlider: NSSlider {
    private let onCommit: (Double) -> Void, onLive: (Double) -> Void
    init(value: Double, range: ClosedRange<Double>, ticks: Int, commit: @escaping (Double) -> Void, live: @escaping (Double) -> Void) {
        onCommit = commit; onLive = live
        super.init(frame: .zero)
        minValue = range.lowerBound; maxValue = range.upperBound; doubleValue = value
        numberOfTickMarks = ticks; allowsTickMarkValuesOnly = true; controlSize = .small
        isContinuous = true; target = self; action = #selector(moved)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func moved() {
        onLive(doubleValue)
        // Save only when the drag ends, so the page doesn't rebuild under the pointer.
        if NSApp.currentEvent?.type != .leftMouseDragged { onCommit(doubleValue) }
    }
}

private final class ClosureSwitch: NSSwitch {
    private let onChange: (Bool) -> Void
    init(isOn: Bool, onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        state = isOn ? .on : .off
        target = self
        action = #selector(toggled)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func toggled() { onChange(state == .on) }
}

@MainActor
private final class ModePreviewCard: NSView {
    private let mode: LauncherWindowMode
    private let selected: Bool
    private let onClick: () -> Void
    private let preview = ModeArtworkView()
    private let captionPill = NSView()

    init(mode: LauncherWindowMode, title: String, selected: Bool, onClick: @escaping () -> Void) {
        self.mode = mode
        self.selected = selected
        self.onClick = onClick
        super.init(frame: .zero)

        preview.mode = mode
        preview.isSelected = selected
        preview.translatesAutoresizingMaskIntoConstraints = false

        captionPill.wantsLayer = true
        captionPill.layer?.cornerRadius = 10
        captionPill.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11.5, weight: selected ? .semibold : .regular)
        label.textColor = selected ? .labelColor : .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        captionPill.addSubview(label)

        addSubview(preview)
        addSubview(captionPill)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 146),
            preview.topAnchor.constraint(equalTo: topAnchor),
            preview.leadingAnchor.constraint(equalTo: leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: trailingAnchor),
            preview.heightAnchor.constraint(equalToConstant: 82),

            captionPill.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 8),
            captionPill.centerXAnchor.constraint(equalTo: centerXAnchor),
            captionPill.bottomAnchor.constraint(equalTo: bottomAnchor),
            captionPill.heightAnchor.constraint(equalToConstant: 20),
            label.leadingAnchor.constraint(equalTo: captionPill.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: captionPill.trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: captionPill.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        captionPill.layer?.backgroundColor = selected ? Theme.rowSelection.cgColor : NSColor.clear.cgColor
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }
}

@MainActor
private final class ModeArtworkView: NSView {
    var mode: LauncherWindowMode = .compact
    var isSelected = false

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 1.5, dy: 1.5)
        let bg = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        let start = mode == .compact
            ? NSColor(srgbRed: 0.22, green: 0.26, blue: 0.72, alpha: 1)
            : NSColor(srgbRed: 0.28, green: 0.30, blue: 0.36, alpha: 1)
        let end = mode == .compact
            ? NSColor(srgbRed: 0.08, green: 0.14, blue: 0.42, alpha: 1)
            : NSColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 1)
        NSGradient(starting: start, ending: end)?.draw(in: bg, angle: -45)

        if mode == .compact {
            let bar = NSRect(x: rect.minX + 16, y: rect.midY - 8, width: rect.width - 32, height: 16)
            let p = NSBezierPath(roundedRect: bar, xRadius: 6, yRadius: 6)
            NSColor(white: 0.08, alpha: 0.72).setFill()
            p.fill()
            NSColor(white: 1, alpha: 0.18).setStroke()
            p.lineWidth = 0.75
            p.stroke()
            let dot = NSBezierPath(ovalIn: NSRect(x: bar.minX + 6, y: bar.midY - 2.5, width: 5, height: 5))
            NSColor(white: 1, alpha: 0.45).setFill()
            dot.fill()
        } else {
            let panel = NSRect(x: rect.minX + 16, y: rect.minY + 12, width: rect.width - 32, height: rect.height - 24)
            let p = NSBezierPath(roundedRect: panel, xRadius: 7, yRadius: 7)
            NSColor(white: 0.08, alpha: 0.78).setFill()
            p.fill()
            NSColor(white: 1, alpha: 0.18).setStroke()
            p.lineWidth = 0.75
            p.stroke()
            for row in 0..<3 {
                let y = panel.maxY - 22 - CGFloat(row) * 11
                let r = NSRect(x: panel.minX + 7, y: y, width: panel.width - 14, height: 7)
                let rp = NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3)
                NSColor(white: 1, alpha: row == 0 ? 0.16 : 0.07).setFill()
                rp.fill()
            }
        }

        if isSelected {
            Theme.accent.setStroke()
            bg.lineWidth = 2
            bg.stroke()
        } else {
            NSColor(white: 1, alpha: 0.12).setStroke()
            bg.lineWidth = 1
            bg.stroke()
        }
    }
}
