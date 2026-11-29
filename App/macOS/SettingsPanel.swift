import AppKit
import CoreKit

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
    private let configURL: URL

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

    init(read: @escaping () -> (Configuration, String),
         change: @escaping (Configuration) -> Bool,
         suspend: @escaping (Bool) -> Void,
         retry: @escaping () -> Void,
         configURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("QingShu/config.json")) {
        self.read = read
        self.change = change
        self.suspend = suspend
        self.retry = retry
        self.configURL = configURL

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
        switch selectedPage {
        case .general: buildGeneralPage(config: config, status: status)
        case .launcher: buildLauncherPage(config: config)
        case .shortcuts: buildShortcutsPage(config: config, status: status)
        case .permissions: buildPermissionsPage(status: status)
        case .modApps: buildAppsModulePage(config: config)
        case .modFiles: buildFilesModulePage(config: config)
        case .modSystem: buildSystemModulePage(config: config)
        case .modCapture: buildCapturePage(config)
        case .modWindow:
            addCard([makeToggleRow(title: "启用窗口布局", subtitle: "关闭后释放轮盘并停用它的快捷键。", isOn: config.enabled["window"] != false) { [weak self] on in self?.mutate { $0.enabled["window"] = on } },
                     makeHotkeyRow(title: "打开轮盘", config: config, command: "window.wheel")])
            let gestureHint: String
            switch config.bindings["window.wheel"] {
            case let .doubleTap(mod): gestureHint = "轻点一次 \(names[mod]!)，第二次按住并移动指针。松开应用，Esc 取消。"
            case .chord: gestureHint = "当前绑定的是组合键，按下后点击布局。若要按住选择，请在上方选择双击修饰键。"
            case nil: gestureHint = "尚未绑定。选择双击修饰键即可用按住手势；也可直接从菜单打开轮盘。"
            }
            addSectionHeader("使用轮盘")
            addCard([makeInfoRow(title: "双击修饰键", subtitle: gestureHint, trailing: "按住选择"),
                     makeInfoRow(title: "八个方向与中心", subtitle: "上下左右分半屏，斜向分四角，中心最大化并保留菜单栏和程序坞。", trailing: "9 种布局"),
                     makeInfoRow(title: "菜单或组合键打开", subtitle: "点击选区，或用 Tab 切换、回车应用。只操作调用前的目标窗口。", trailing: "点击选择"),
                     makePermissionRow(title: PermissionCenter.controlTitle, subtitle: "移动窗口需要此权限，不读取窗口内容。", granted: PermissionCenter.accessibilityGranted, action: #selector(openAX))])
        case .about: buildAboutPage()
        }
    }

    // MARK: - Pages

    private func buildGeneralPage(config: Configuration, status: String) {
        addCard([
            makeToggleRow(
                title: "启用启动器",
                subtitle: "关闭后停用快捷键并释放启动器模块",
                isOn: config.enabled["launcher"] != false
            ) { [weak self] on in
                self?.mutate { $0.enabled["launcher"] = on }
            },
            makeToggleRow(
                title: "失去焦点时自动关闭",
                subtitle: "点击窗口外部或切回其他应用时收起启动器",
                isOn: config.dismissOnBlur
            ) { [weak self] on in
                self?.mutate { $0.dismissOnBlur = on }
            },
            makeHotkeyRow(title: "启动器全局快捷键", config: config)
        ])

        addSectionHeader("外观")

        let appearanceSeg = NSSegmentedControl(labels: ["跟随系统", "深色", "浅色"], trackingMode: .selectOne, target: self, action: #selector(changeAppearance(_:)))
        appearanceSeg.selectedSegment = AppearancePreference.allCases.firstIndex(of: config.appearance) ?? 0

        let modeSection = makeWindowModeRow(current: config.launcherMode)

        addCard([
            makeControlRow(title: "主题外观", subtitle: "控制启动器与设置窗口的明暗风格", control: appearanceSeg),
            modeSection
        ])

        addSectionHeader("运行状态")
        addCard([makeStatusSummaryRow(status: status)])
    }

    private func buildLauncherPage(config: Configuration) {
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
        addCard([makeHotkeyRow(title: "打开轮盘", config: config, command: "window.wheel")])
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
        addCard([
            makePermissionRow(
                title: PermissionCenter.controlTitle,
                subtitle: "窗口布局、全局快捷键和划词使用此权限（Accessibility）。",
                granted: PermissionCenter.accessibilityGranted,
                action: #selector(openAX)
            ),
            makePermissionRow(
                title: "输入监控 (Input Monitoring)",
                subtitle: "部分 macOS 版本需要此项才能接收全局键盘事件",
                granted: PermissionCenter.inputMonitoringGranted,
                action: #selector(openInput)
            ),
            makePermissionRow(
                title: "屏幕录制 (Screen Recording)",
                subtitle: "首次截取屏幕时需要。识别剪贴板图片可直接使用。",
                granted: PermissionCenter.screenCaptureGranted,
                action: #selector(openScreenCapture)
            )
        ])

        let reveal = ClosureButton(title: "定位当前 App") { PermissionCenter.revealRunningCopy() }
        addSectionHeader("授权对象")
        addCard([makeControlRow(title: "当前运行的轻枢", subtitle: Bundle.main.bundleURL.path, control: reveal)])
        addSectionHeader("热键监听状态")
        addCard([makeStatusSummaryRow(status: status)])
    }

    private func buildAppsModulePage(config: Configuration) {
        addCard([
            makeToggleRow(
                title: "启用本地应用搜索",
                subtitle: "读取访达真实图标与本地化名称，支持英文名与中文名双语检索",
                isOn: config.enabled["launcher"] != false
            ) { [weak self] on in
                self?.mutate { $0.enabled["launcher"] = on }
            },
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

    private func buildCapturePage(_ config: Configuration) {
        addCard([makeToggleRow(title: "启用截图与 OCR", subtitle: "从菜单栏或启动器调用。快捷键可单独设置。", isOn: config.enabled["capture"] != false) { [weak self] enabled in
            self?.mutate { $0.enabled["capture"] = enabled }
        }])
        addSectionHeader("翻译网关")
        let endpoint = NSTextField(string: config.gatewayEndpoint)
        endpoint.placeholderString = "完整的 Chat Completions URL"
        let model = NSTextField(string: config.gatewayModel)
        model.placeholderString = "网关提供的模型名"
        for field in [endpoint, model] { field.widthAnchor.constraint(equalToConstant: 265).isActive = true }
        let save = ClosureButton(title: "保存网关设置") { [weak self, weak endpoint, weak model] in
            guard let endpoint, let model, (endpoint.currentEditor() as? NSTextView)?.hasMarkedText() != true, (model.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            self?.mutate {
                $0.gatewayEndpoint = endpoint.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                $0.gatewayModel = model.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        addCard([makeControlRow(title: "兼容接口地址", subtitle: nil, control: endpoint),
                 makeControlRow(title: "模型", subtitle: nil, control: model),
                 makeControlRow(title: "仅发送选中或识别的文字", subtitle: "留空仍可截图和本地 OCR。", control: save)])
        addSectionHeader("快捷键")
        addCard(CaptureCommands.all.map { makeHotkeyRow(title: $0.title, config: config, command: $0.id) })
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
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.0"
        let revealBtn = NSButton(title: "在访达中显示", target: self, action: #selector(revealConfig))
        revealBtn.bezelStyle = .rounded

        addCard([
            makeInfoRow(title: "版本", subtitle: "纯原生 Swift / AppKit 微内核效率工具", trailing: "v\(version)"),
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
        let pillTitle = isRecording ? "按下组合键…" : (current == nil ? "点击录制" : formatBinding(current))

        let recordBtn = NSButton(title: pillTitle, target: self, action: #selector(toggleRecordChord(_:)))
        recordBtn.bezelStyle = .rounded
        recordBtn.font = .systemFont(ofSize: 12.5, weight: .medium)
        recordBtn.setAccessibilityIdentifier("hotkey-record-button")
        recordBtn.identifier = .init(command)
        if isRecording { activeHotkeyButton = recordBtn }

        let popup = NSPopUpButton()
        popup.identifier = .init(command)
        popup.controlSize = .small
        popup.target = self
        popup.action = #selector(pickBindingPopup(_:))
        popup.addItems(withTitles: ["未绑定", "录制组合键…"] + mods.map { "双击 \(names[$0]!)" })
        switch current {
        case let .doubleTap(m): popup.selectItem(at: 2 + mods.firstIndex(of: m)!)
        case .chord:
            popup.addItem(withTitle: formatBinding(current))
            popup.selectItem(at: popup.numberOfItems - 1)
        case nil: popup.selectItem(at: 0)
        }

        let resetBtn = NSButton(title: "↺", target: self, action: #selector(clearHotkey(_:)))
        resetBtn.bezelStyle = .rounded
        resetBtn.controlSize = .small
        resetBtn.identifier = .init(command)
        resetBtn.toolTip = "解除绑定"
        resetBtn.isEnabled = current != nil

        let controls = NSStackView(views: [recordBtn, popup, resetBtn])
        controls.spacing = 6
        controls.alignment = .centerY

        let hintText = isRecording ? "现在请按下组合键（需含修饰键），按 Esc 取消。" : "点击按钮直接录制组合键，或从下拉框选择双击修饰键。"
        let row = makeRowBase(title: title, subtitle: hintText, trailing: controls)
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

    private func describe(_ key: UInt16) -> String {
        let known: [UInt16: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 31: "O", 32: "U",
            34: "I", 35: "P", 37: "L", 38: "J", 40: "K", 45: "N", 46: "M",
            49: "Space", 36: "↩", 48: "Tab", 51: "⌫", 123: "←", 124: "→", 125: "↓", 126: "↑"
        ]
        return known[key] ?? "Key \(key)"
    }

    private func formatBinding(_ hotkey: Hotkey?) -> String {
        switch hotkey {
        case nil: return "未绑定"
        case let .doubleTap(m): return "双击 \(names[m]!)"
        case let .chord(key, m):
            let ordered: [Modifier] = [.control, .option, .shift, .command]
            let prefix = ordered.filter(m.contains).compactMap { symbols[$0] }.joined()
            return "\(prefix) \(describe(key))"
        }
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
        if recording && recordingCommand == command {
            endRecording()
            refreshUI()
        } else {
            recordingCommand = command
            recording = true
            suspend(true)
            refreshUI()
        }
    }

    @objc private func clearHotkey(_ sender: NSButton) {
        guard let command = sender.identifier?.rawValue else { return }
        mutate { $0.bindings[command] = nil }
    }

    @objc private func pickBindingPopup(_ sender: NSPopUpButton) {
        guard let command = sender.identifier?.rawValue else { return }
        let index = sender.indexOfSelectedItem
        endRecording()
        if index == 1 {
            recordingCommand = command
            recording = true
            suspend(true)
            refreshUI()
            return
        }
        guard index >= 0 && index < mods.count + 2 else { return }
        mutate { $0.bindings[command] = index == 0 ? nil : .doubleTap(mods[index - 2]) }
    }

    @objc private func openAX() { PermissionCenter.openAccessibility() }
    @objc private func openInput() { PermissionCenter.openInputMonitoring() }
    @objc private func openScreenCapture() { PermissionCenter.openScreenCapture() }
    @objc private func check() { endRecording(); retry(); refreshUI() }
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
        endRecording()
        super.close()
    }

    override func sendEvent(_ event: NSEvent) {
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
            activeHotkeyButton?.title = "需按修饰键…"
            return
        }
        var c = read().0
        c.bindings[recordingCommand] = .chord(key: event.keyCode, modifiers: m)
        endRecording()
        _ = change(c)
        refreshUI()
    }
}

// MARK: - Supporting Controls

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
