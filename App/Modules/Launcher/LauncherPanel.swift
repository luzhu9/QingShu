import AppKit
import CoreKit

@MainActor
final class LauncherPanel: NSPanel, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    struct Options: Sendable {
        var mode: LauncherWindowMode = .compact
        var dismissOnBlur: Bool = true
        var includeSystemSettings: Bool = true
        var includeSystemCommands: Bool = true
        var includeFiles: Bool = true
        var fileSearchFolders: [String] = []
        var fileSearchShowHidden: Bool = false
    }

    private enum DisplayRow {
        case header(String)
        case entry(LauncherEntry)
    }

    private let glass = LauncherGlassView()
    private let search = NSTextField()
    private let headerBadge = NSTextField(labelWithString: "")
    private let table = HoverTableView()
    private let body = NSView()
    private let footer = FooterBarView()
    private let empty = NSTextField(labelWithString: "")
    private lazy var bodyHeight = body.heightAnchor.constraint(equalToConstant: 0)

    private let icons = NSCache<NSURL, NSImage>()
    private var badgeCache: [String: NSImage] = [:]
    private static let panelWidth: CGFloat = 720
    private static let barHeight: CGFloat = 56
    private static let headerRowHeight: CGFloat = 26
    private static let entryRowHeight: CGFloat = 40
    private static let rowSpacing: CGFloat = 2
    private static let footerHeight: CGFloat = 42
    private static let maxScrollHeight: CGFloat = 382

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd HH:mm"
        return f
    }()

    private let options: Options
    private let usageStore: UsageStore?
    private let runCommand: @MainActor (String) -> Void
    private var entries: [LauncherEntry]
    private var primaryMatches: [(LauncherEntry, Int)] = []
    private var fileMatches: [LauncherEntry] = []
    private var calculationResult: CalculationResult?
    private var displayRows: [DisplayRow] = []
    private var fileEngine: FileSearchEngine?
    private var scan: Task<Void, Never>?
    private var scanning = true
    private var launching = false
    private var menuOpen = false

    init(commands: [(id: String, title: String)],
         options: Options = Options(),
         usageStore: UsageStore? = nil,
         runCommand: @escaping @MainActor (String) -> Void) {
        self.options = options
        self.usageStore = usageStore
        self.runCommand = runCommand

        var initial: [LauncherEntry] = commands.map { cmd in
            let meta = ApplicationIndex.commandMetadata(for: cmd.id)
            return LauncherEntry(cmd.title, subtitle: meta.subtitle, aliases: meta.aliases, action: .command(cmd.id), iconStyle: meta.icon)
        }
        if options.includeSystemSettings {
            initial += ApplicationIndex.systemSettings()
        }
        self.entries = initial

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.barHeight),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        icons.countLimit = 80
        title = "轻枢 · 启动器"
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false

        configureUI()
        positionOnActiveScreen()

        if options.includeFiles {
            let cfg = FileSearchEngine.Config(
                customFolders: options.fileSearchFolders,
                showHidden: options.fileSearchShowHidden
            )
            fileEngine = FileSearchEngine(
                config: cfg,
                usageStore: usageStore,
                onUpdate: { [weak self] query, files in
                    self?.didReceiveFiles(for: query, files: files)
                }
            )
        }

        refresh()

        scan = Task.detached(priority: .userInitiated) { [weak self] in
            let apps = ApplicationIndex.applications()
            guard !Task.isCancelled else { return }
            await self?.didIndex(apps)
        }
    }

    override var canBecomeKey: Bool { true }
    deinit {
        scan?.cancel()
    }

    override func close() {
        scan?.cancel()
        scan = nil
        fileEngine?.stop()
        fileEngine = nil
        fileMatches.removeAll()
        calculationResult = nil
        icons.removeAllObjects()
        badgeCache.removeAll()
        super.close()
    }

    override func resignKey() {
        super.resignKey()
        if options.dismissOnBlur && isVisible && attachedSheet == nil && !menuOpen {
            close()
        }
    }

    private func positionOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { center(); return }
        let x = round(visible.midX - Self.panelWidth * 0.5)
        let topY = round(visible.minY + visible.height * 0.78)
        let y = max(visible.minY + 40, topY - frame.height)
        setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func didIndex(_ apps: [LauncherEntry]) {
        entries += apps
        scanning = false
        refresh(keeping: selectedEntry()?.identity, triggerFiles: false)
        scan = nil
    }

    private func didReceiveFiles(for query: String, files: [FileSearchResult]) {
        guard query == search.stringValue else { return }
        let previousSelection = selectedEntry()?.identity
        fileMatches = files.map { LauncherEntry(file: $0) }
        rebuildDisplayRows(keeping: previousSelection)
    }

    private func configureUI() {
        contentView = glass

        let header = NSView()
        let glyph = NSImageView()
        glyph.image = Theme.appMarkImage()
        glyph.contentTintColor = .secondaryLabelColor
        glyph.setAccessibilityElement(false)
        glyph.imageScaling = .scaleProportionallyDown

        search.placeholderString = options.includeFiles ? "搜索应用、本地文件、系统设置或命令…" : "搜索应用、系统设置或命令…"
        search.setAccessibilityLabel("搜索应用、本地文件或命令")
        search.font = .systemFont(ofSize: 17, weight: .regular)
        search.textColor = .labelColor
        search.isBezeled = false
        search.focusRingType = .none
        search.drawsBackground = false
        search.lineBreakMode = .byTruncatingTail
        search.delegate = self

        headerBadge.stringValue = "⌘, 设置"
        headerBadge.font = .systemFont(ofSize: 11.5, weight: .medium)
        headerBadge.textColor = .tertiaryLabelColor
        headerBadge.setContentHuggingPriority(.required, for: .horizontal)

        for v in [glyph, search, headerBadge] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(v)
        }
        NSLayoutConstraint.activate([
            glyph.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 18),
            glyph.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            glyph.widthAnchor.constraint(equalToConstant: 20),
            glyph.heightAnchor.constraint(equalToConstant: 20),
            search.leadingAnchor.constraint(equalTo: glyph.trailingAnchor, constant: 12),
            search.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            search.trailingAnchor.constraint(equalTo: headerBadge.leadingAnchor, constant: -12),
            headerBadge.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -18),
            headerBadge.centerYAnchor.constraint(equalTo: header.centerYAnchor)
        ])
        initialFirstResponder = search

        let topHairline = HairlineView()

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        // The last rows can scroll up clear of the floating action pill.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: Self.footerHeight, right: 0)

        table.headerView = nil
        table.style = .plain
        table.rowHeight = Self.entryRowHeight
        table.intercellSpacing = NSSize(width: 0, height: Self.rowSpacing)
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .regular
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: .init("entry"))
        column.resizingMask = [.autoresizingMask]
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(doubleClick)
        table.setAccessibilityLabel("搜索结果")
        scroll.documentView = table

        empty.font = .systemFont(ofSize: 14)
        empty.textColor = .secondaryLabelColor

        footer.onPrimary = { [weak self] in
            guard let self else { return }
            self.execute(self.table.selectedRow)
        }
        footer.onActions = { [weak self] anchor in
            self?.presentActionsMenu(relativeTo: anchor)
        }

        for v in [header, body] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            glass.addSubview(v)
        }
        for v in [topHairline, scroll, empty, footer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(v)
        }

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: glass.topAnchor),
            header.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.barHeight),

            body.topAnchor.constraint(equalTo: header.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            bodyHeight,

            topHairline.topAnchor.constraint(equalTo: body.topAnchor),
            topHairline.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            topHairline.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            topHairline.heightAnchor.constraint(equalToConstant: 1),

            scroll.topAnchor.constraint(equalTo: topHairline.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: body.bottomAnchor),

            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),

            footer.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: Self.footerHeight)
        ])
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    private func refresh(keeping id: String? = nil, triggerFiles: Bool = true) {
        let raw = search.stringValue
        let q = LauncherSearch.normalized(raw)
        let shouldShowBody = !q.isEmpty || options.mode == .expanded
        body.isHidden = !shouldShowBody
        headerBadge.isHidden = shouldShowBody

        if !shouldShowBody {
            primaryMatches.removeAll()
            fileMatches.removeAll()
            calculationResult = nil
            displayRows.removeAll()
            if triggerFiles { _ = fileEngine?.search("") }
            table.reloadData()
            resizeForResults()
            return
        }

        if q.isEmpty {
            calculationResult = nil
            let now = Date()
            let usage = usageStore?.history
            var frequent: [(entry: LauncherEntry, weight: Double)] = []
            var frequentIDs = Set<String>()
            var frequentAppCount = 0
            if let usage, !usage.isEmpty {
                for item in entries {
                    let w = usage.frecencyWeight(for: item.identity, now: now)
                    guard w > 0 else { continue }
                    frequent.append((item, w))
                    frequentIDs.insert(item.identity)
                    if case .app = item.action { frequentAppCount += 1 }
                }
                frequent.sort { a, b in
                    if a.weight != b.weight { return a.weight > b.weight }
                    let rankA = categoryOrder(a.entry.action), rankB = categoryOrder(b.entry.action)
                    if rankA != rankB { return rankA < rankB }
                    let order = a.entry.title.localizedStandardCompare(b.entry.title)
                    return order == .orderedSame ? a.entry.identity < b.entry.identity : order == .orderedAscending
                }
            }
            let unusedCommands = entries.filter {
                if case .command = $0.action { return !frequentIDs.contains($0.identity) }
                return false
            }
            let unusedApps = entries.filter {
                if case .app = $0.action { return !frequentIDs.contains($0.identity) }
                return false
            }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            let remainingAppSlots = max(0, 24 - frequentAppCount)
            primaryMatches = (frequent.map(\.entry) + unusedCommands + Array(unusedApps.prefix(remainingAppSlots))).map { ($0, 0) }
            fileMatches.removeAll()
            if triggerFiles { _ = fileEngine?.search("") }
        } else {
            calculationResult = Calculator.evaluate(raw)
            let now = Date()
            let usage = usageStore?.history
            let scorer = (usage?.isEmpty == false) ? usage?.scorer(forNormalizedQuery: q, now: now) : nil
            primaryMatches = entries.compactMap { item -> (LauncherEntry, Int)? in
                guard let rank = item.keys.compactMap({ LauncherSearch.score(query: q, in: $0) }).max() else { return nil }
                let boost = scorer?.bonus(for: item.identity) ?? 0
                return (item, rank + boost)
            }.sorted { a, b in
                if a.1 != b.1 { return a.1 > b.1 }
                let rankA = categoryOrder(a.0.action), rankB = categoryOrder(b.0.action)
                if rankA != rankB { return rankA < rankB }
                let order = a.0.title.localizedStandardCompare(b.0.title)
                return order == .orderedSame ? a.0.identity < b.0.identity : order == .orderedAscending
            }

            if triggerFiles {
                if options.includeFiles, let engine = fileEngine {
                    let immediate = engine.search(raw)
                    fileMatches = immediate.map { LauncherEntry(file: $0) }
                } else {
                    fileMatches.removeAll()
                }
            }
        }

        rebuildDisplayRows(keeping: id)
    }

    private func rebuildDisplayRows(keeping id: String? = nil) {
        let q = LauncherSearch.normalized(search.stringValue)
        var rows: [DisplayRow] = []

        if q.isEmpty {
            if !primaryMatches.isEmpty {
                rows.append(.header("推荐"))
                rows += primaryMatches.map { .entry($0.0) }
            }
        } else {
            if let calc = calculationResult {
                rows.append(.header("计算结果"))
                rows.append(.entry(LauncherEntry(calculation: calc)))
            }
            if !primaryMatches.isEmpty {
                // When files also match, cap weak secondary app/command hits so the Files section is immediately visible.
                let visiblePrimary: [(LauncherEntry, Int)]
                if !fileMatches.isEmpty && primaryMatches.count > 6 {
                    let strong = primaryMatches.prefix { $0.1 >= 50_000 }
                    let cap = min(8, max(6, strong.count))
                    visiblePrimary = Array(primaryMatches.prefix(cap))
                } else {
                    visiblePrimary = primaryMatches
                }
                rows.append(.header("结果"))
                rows += visiblePrimary.map { .entry($0.0) }
            }
            if !fileMatches.isEmpty {
                rows.append(.header("文件"))
                rows += fileMatches.map { .entry($0) }
            }
        }

        displayRows = rows
        resizeForResults()
        table.reloadData()

        if let keep = id, let keptRow = displayRows.firstIndex(where: {
            if case .entry(let e) = $0 { return e.identity == keep }
            return false
        }) {
            select(keptRow)
        } else if let firstSelectable = firstSelectableRow() {
            select(firstSelectable)
        } else {
            updateFooter(for: nil)
        }

        empty.stringValue = fileEngine?.isSearching == true ? "正在搜索文件…" : scanning
            ? "正在读取本机应用…"
            : (options.includeFiles ? "没有匹配项，试试应用名、文件名、拼音或后缀（如 xlsx）。" : "没有匹配项，试试应用名、拼音或英文名。")
        empty.isHidden = !displayRows.isEmpty
    }

    private func categoryOrder(_ action: LauncherEntry.Action) -> Int {
        switch action {
        case .calculation: return -1
        case .app: return 0
        case .command: return 1
        case .systemSetting: return 2
        case .file: return 3
        }
    }

    private func resizeForResults() {
        let extra: CGFloat
        if body.isHidden {
            extra = 0
        } else if displayRows.isEmpty {
            extra = 12 + Self.entryRowHeight + Self.footerHeight
        } else {
            var contentHeight: CGFloat = 0
            for row in displayRows {
                switch row {
                case .header: contentHeight += Self.headerRowHeight + Self.rowSpacing
                case .entry: contentHeight += Self.entryRowHeight + Self.rowSpacing
                }
            }
            let scrollHeight = min(Self.maxScrollHeight, max(Self.entryRowHeight + 8, contentHeight + 4))
            extra = 9 + scrollHeight + Self.footerHeight
        }
        bodyHeight.constant = extra
        var f = frame
        let height = Self.barHeight + extra
        guard abs(height - f.height) > 0.5 else { return }
        f.origin.y = f.maxY - height
        f.size.height = height
        setFrame(f, display: true)
        invalidateShadow()
    }

    private func isSelectable(_ row: Int) -> Bool {
        guard displayRows.indices.contains(row) else { return false }
        if case .entry = displayRows[row] { return true }
        return false
    }

    private func firstSelectableRow() -> Int? {
        displayRows.firstIndex {
            if case .entry = $0 { return true }
            return false
        }
    }

    private func moveSelection(delta: Int) {
        guard !displayRows.isEmpty else { return }
        let idx = table.selectedRow
        if idx < 0 || idx >= displayRows.count {
            if let first = firstSelectableRow() { select(first) }
            return
        }
        let step = delta >= 0 ? 1 : -1
        var next = idx + step
        while displayRows.indices.contains(next) {
            if isSelectable(next) {
                select(next)
                return
            }
            next += step
        }
    }

    private func select(_ row: Int) {
        guard isSelectable(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        updateFooter(for: entry(at: row))
    }

    private func entry(at row: Int) -> LauncherEntry? {
        guard displayRows.indices.contains(row), case .entry(let item) = displayRows[row] else { return nil }
        return item
    }

    private func selectedEntry() -> LauncherEntry? {
        entry(at: table.selectedRow)
    }

    private func updateFooter(for entry: LauncherEntry?) {
        guard let entry else {
            footer.update(status: "按 ⌘, 打开设置", primaryTitle: "打开", enabled: false)
            return
        }
        let status: String
        switch entry.action {
        case .app(let url):
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            status = url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
        case .file(_, _, let modifiedAt):
            let parent = entry.subtitle ?? ""
            if let modifiedAt {
                status = "\(parent) · 修改于 \(Self.dateFormatter.string(from: modifiedAt))"
            } else {
                status = parent
            }
        case .systemSetting:
            status = "系统设置 · \(entry.title)"
        case .command:
            status = "\(entry.subtitle ?? "轻枢") · \(entry.title)"
        case .calculation(let calc):
            status = "\(calc.expression) = \(calc.formatted) · 回车复制 \(calc.copyText)"
        }
        footer.update(status: status, primaryTitle: entry.primaryActionLabel, enabled: true)
    }

    // Decide BEFORE AppKit offers a key to the text system. The Return used to
    // commit a candidate can clear hasMarkedText during that same dispatch.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, attachedSheet == nil {
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            let hasMarked = (search.currentEditor() as? NSTextView)?.hasMarkedText() == true

            if mods == [.command] {
                switch event.keyCode {
                case 40: // ⌘K
                    presentActionsMenu(relativeTo: footer.actionsButton)
                    return
                case 43: // ⌘,
                    let perform = runCommand
                    close()
                    perform("core.settings")
                    return
                case 36, 76: // ⌘↩ reveal in Finder
                    revealSelectedInFinder()
                    return
                default: break
                }
            }

            if mods == [.command, .shift], event.keyCode == 8 { // ⌘⇧C copy file to clipboard
                copySelectedFileObject()
                return
            }

            if mods == [.control], !hasMarked {
                switch event.keyCode {
                case 45: // ⌃N
                    moveSelection(delta: 1); return
                case 35: // ⌃P
                    moveSelection(delta: -1); return
                default: break
                }
            }

            if mods.isEmpty, !hasMarked {
                switch event.keyCode {
                case 36, 76: // Return / keypad Enter
                    if !event.isARepeat { execute(table.selectedRow) }
                    return
                case 125: moveSelection(delta: 1); return
                case 126: moveSelection(delta: -1); return
                case 53: close(); return
                default: break
                }
            }
        }
        super.sendEvent(event)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { displayRows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard displayRows.indices.contains(row) else { return Self.entryRowHeight }
        switch displayRows[row] {
        case .header: return Self.headerRowHeight
        case .entry: return Self.entryRowHeight
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        isSelectable(row)
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        rowView.subviews.compactMap { $0 as? ResultCell }.forEach { $0.showKind(rowView.isSelected) }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard displayRows.indices.contains(row) else { return NSTableRowView() }
        switch displayRows[row] {
        case .header: return SectionTableRowView()
        case .entry: return LauncherRowView()
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateFooter(for: selectedEntry())
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard displayRows.indices.contains(row) else { return nil }
        switch displayRows[row] {
        case .header(let title):
            let reuse = NSUserInterfaceItemIdentifier("launcher-section")
            let view = tableView.makeView(withIdentifier: reuse, owner: self) as? SectionHeaderCell ?? SectionHeaderCell()
            view.identifier = reuse
            view.setTitle(title)
            return view
        case .entry(let entry):
            let reuse = NSUserInterfaceItemIdentifier("launcher-entry")
            let view = tableView.makeView(withIdentifier: reuse, owner: self) as? ResultCell ?? ResultCell()
            view.identifier = reuse
            view.set(entry, image: icon(for: entry))
            return view
        }
    }

    private func icon(for entry: LauncherEntry) -> NSImage? {
        switch entry.action {
        case .app(let url), .file(let url, _, _):
            if let cached = icons.object(forKey: url as NSURL) { return cached }
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icons.setObject(icon, forKey: url as NSURL)
            return icon
        case .systemSetting, .command, .calculation:
            let style = entry.iconStyle ?? .slate("command")
            let key = entry.identity
            if let cached = badgeCache[key] { return cached }
            let rendered = Theme.badgeImage(for: style, size: 24)
            badgeCache[key] = rendered
            return rendered
        }
    }

    @objc private func doubleClick() {
        guard isSelectable(table.clickedRow) else { return }
        execute(table.clickedRow)
    }

    private func revealSelectedInFinder() {
        guard let item = selectedEntry() else { return }
        switch item.action {
        case .app(let url), .file(let url, _, _):
            recordUsage(for: item)
            close()
            NSWorkspace.shared.activateFileViewerSelecting([url])
        default:
            execute(table.selectedRow)
        }
    }

    private func copySelectedFileObject() {
        guard let item = selectedEntry() else { return }
        switch item.action {
        case .file(let url, _, _), .app(let url):
            recordUsage(for: item)
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([url as NSURL])
            close()
        default:
            break
        }
    }

    private func presentActionsMenu(relativeTo anchor: NSView) {
        guard let entry = selectedEntry() else { return }
        let menu = NSMenu(title: "操作")

        let primary = NSMenuItem(title: entry.primaryActionLabel, action: #selector(menuExecutePrimary), keyEquivalent: "\r")
        primary.target = self
        menu.addItem(primary)

        switch entry.action {
        case .app(let url):
            let reveal = NSMenuItem(title: "在访达中显示", action: #selector(menuRevealInFinder), keyEquivalent: "\r")
            reveal.keyEquivalentModifierMask = [.command]
            reveal.target = self
            menu.addItem(reveal)

            let copy = NSMenuItem(title: "复制应用路径", action: #selector(menuCopyPath), keyEquivalent: "")
            copy.target = self
            menu.addItem(copy)

            if runningApp(for: url) != nil {
                menu.addItem(.separator())
                let quit = NSMenuItem(title: "退出 \(entry.title)", action: #selector(menuQuitApp), keyEquivalent: "")
                quit.target = self
                menu.addItem(quit)
            }
        case .file(_, let isDirectory, _):
            let reveal = NSMenuItem(title: "在访达中显示", action: #selector(menuRevealInFinder), keyEquivalent: "\r")
            reveal.keyEquivalentModifierMask = [.command]
            reveal.target = self
            menu.addItem(reveal)

            let copyFile = NSMenuItem(title: "复制文件（可直接粘贴发送）", action: #selector(menuCopyFileObject), keyEquivalent: "c")
            copyFile.keyEquivalentModifierMask = [.command, .shift]
            copyFile.target = self
            menu.addItem(copyFile)

            let copyPath = NSMenuItem(title: "复制文件路径", action: #selector(menuCopyPath), keyEquivalent: "")
            copyPath.target = self
            menu.addItem(copyPath)

            if !isDirectory {
                let openFolder = NSMenuItem(title: "打开所在文件夹", action: #selector(menuOpenParentFolder), keyEquivalent: "")
                openFolder.target = self
                menu.addItem(openFolder)
            }
        case .systemSetting, .command:
            break
        case .calculation(let calc):
            if calc.formatted != calc.copyText {
                let copyFormatted = NSMenuItem(title: "复制带千分位结果（\(calc.formatted)）", action: #selector(menuCopyFormattedCalculation), keyEquivalent: "")
                copyFormatted.target = self
                menu.addItem(copyFormatted)
            }
            let copyFull = NSMenuItem(title: "复制完整算式", action: #selector(menuCopyFullCalculation), keyEquivalent: "")
            copyFull.target = self
            menu.addItem(copyFull)
        }

        menu.addItem(.separator())
        let settings = NSMenuItem(title: "打开轻枢设置", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settings.keyEquivalentModifierMask = [.command]
        settings.target = self
        menu.addItem(settings)

        menuOpen = true
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 6), in: anchor)
        menuOpen = false
    }

    private func runningApp(for url: URL) -> NSRunningApplication? {
        let target = url.standardizedFileURL
        return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == target }
    }

    @objc private func menuExecutePrimary() { execute(table.selectedRow) }
    @objc private func menuRevealInFinder() { revealSelectedInFinder() }
    @objc private func menuCopyFileObject() { copySelectedFileObject() }
    @objc private func menuOpenParentFolder() {
        guard let item = selectedEntry(), case .file(let url, _, _) = item.action else { return }
        close()
        NSWorkspace.shared.open(url.deletingLastPathComponent())
    }
    @objc private func menuCopyPath() {
        guard let item = selectedEntry() else { return }
        let path: String
        switch item.action {
        case .app(let url), .file(let url, _, _): path = url.path
        default: return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(path, forType: .string)
        close()
    }
    @objc private func menuQuitApp() {
        guard let item = selectedEntry(), case .app(let url) = item.action else { return }
        runningApp(for: url)?.terminate()
        close()
    }
    @objc private func menuOpenSettings() {
        let perform = runCommand
        close()
        perform("core.settings")
    }

    @objc private func menuCopyFormattedCalculation() {
        guard let item = selectedEntry(), case .calculation(let calc) = item.action else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(calc.formatted, forType: .string)
        close()
    }

    @objc private func menuCopyFullCalculation() {
        guard let item = selectedEntry(), case .calculation(let calc) = item.action else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString("\(calc.expression) = \(calc.copyText)", forType: .string)
        close()
    }

    private func recordUsage(for entry: LauncherEntry, query: String? = nil) {
        if case .calculation = entry.action { return }
        usageStore?.record(id: entry.identity, query: query ?? search.stringValue)
    }

    private func execute(_ index: Int) {
        guard !launching, let result = entry(at: index) else { return }
        switch result.action {
        case .command(let id):
            recordUsage(for: result)
            let perform = runCommand
            close()
            perform(id)
        case .systemSetting(let url):
            recordUsage(for: result)
            close()
            NSWorkspace.shared.open(url)
        case .file(let url, _, _):
            recordUsage(for: result)
            close()
            NSWorkspace.shared.open(url)
        case .app(let url):
            let querySnapshot = search.stringValue
            launching = true
            NSWorkspace.shared.openApplication(at: url, configuration: .init()) { [weak self] _, error in
                let message = error?.localizedDescription
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    launching = false
                    if let message {
                        let alert = NSAlert()
                        alert.messageText = "无法打开\(result.title)"
                        alert.informativeText = message
                        alert.beginSheetModal(for: self)
                    } else {
                        self.recordUsage(for: result, query: querySnapshot)
                        self.close()
                    }
                }
            }
        case .calculation(let calc):
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(calc.copyText, forType: .string)
            close()
        }
    }
}

@MainActor
private final class LauncherGlassView: NSVisualEffectView {
    private let tintView = NSView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.masksToBounds = true

        tintView.wantsLayer = true
        tintView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tintView)
        NSLayoutConstraint.activate([
            tintView.topAnchor.constraint(equalTo: topAnchor),
            tintView.bottomAnchor.constraint(equalTo: bottomAnchor),
            tintView.leadingAnchor.constraint(equalTo: leadingAnchor),
            tintView.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func updateLayer() {
        super.updateLayer()
        layer?.borderColor = Theme.panelBorder.cgColor
        layer?.borderWidth = 1
        tintView.layer?.backgroundColor = Theme.panelTint.cgColor
    }
}

@MainActor
private final class HoverTableView: NSTableView {
    private var hoveredRow = -1
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        setHovered(row(at: point))
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(-1)
    }

    private func setHovered(_ row: Int) {
        guard row != hoveredRow else { return }
        let previous = hoveredRow
        hoveredRow = row
        if previous >= 0, previous < numberOfRows, let r = rowView(atRow: previous, makeIfNecessary: false) as? LauncherRowView {
            r.isHovered = false
        }
        if row >= 0, row < numberOfRows, let r = rowView(atRow: row, makeIfNecessary: false) as? LauncherRowView {
            r.isHovered = true
        }
    }
}

@MainActor
private final class SectionTableRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawBackground(in dirtyRect: NSRect) {}
}

@MainActor
private final class SectionHeaderCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 11.5, weight: .semibold)
        label.textColor = .tertiaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -18),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])
    }

    required init?(coder: NSCoder) { nil }
    func setTitle(_ text: String) { label.stringValue = text }
}

@MainActor
private final class LauncherRowView: NSTableRowView {
    var isHovered = false { didSet { if oldValue != isHovered { needsDisplay = true } } }

    override var isEmphasized: Bool {
        get { false }
        set { }
    }

    override var isSelected: Bool {
        didSet { subviews.compactMap { $0 as? ResultCell }.forEach { $0.showKind(isSelected) } }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let rect = bounds.insetBy(dx: 8, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        Theme.rowSelection.setFill()
        path.fill()
        Theme.rowSelectionBorder.setStroke()
        path.lineWidth = 0.75
        path.stroke()
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isHovered, !isSelected else { return }
        let rect = bounds.insetBy(dx: 8, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        Theme.rowHover.setFill()
        path.fill()
    }
}

@MainActor
private final class ResultCell: NSTableCellView {
    private let glyph = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let kind = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        name.font = .systemFont(ofSize: 14, weight: .medium)
        name.textColor = .labelColor
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        subtitle.font = .systemFont(ofSize: 13, weight: .regular)
        subtitle.textColor = .tertiaryLabelColor
        subtitle.lineBreakMode = .byTruncatingMiddle
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        kind.font = .systemFont(ofSize: 12, weight: .regular)
        kind.textColor = .secondaryLabelColor
        kind.setContentHuggingPriority(.required, for: .horizontal)
        kind.setContentCompressionResistancePriority(.required, for: .horizontal)

        glyph.imageScaling = .scaleProportionallyUpOrDown
        textField = name

        for v in [glyph, name, subtitle, kind] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            glyph.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            glyph.widthAnchor.constraint(equalToConstant: 24),
            glyph.heightAnchor.constraint(equalToConstant: 24),
            glyph.centerYAnchor.constraint(equalTo: centerYAnchor),

            name.leadingAnchor.constraint(equalTo: glyph.trailingAnchor, constant: 12),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),

            subtitle.leadingAnchor.constraint(equalTo: name.trailingAnchor, constant: 8),
            subtitle.centerYAnchor.constraint(equalTo: centerYAnchor),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: kind.leadingAnchor, constant: -10),
            name.trailingAnchor.constraint(lessThanOrEqualTo: kind.leadingAnchor, constant: -10),

            kind.centerYAnchor.constraint(equalTo: centerYAnchor),
            kind.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func showKind(_ visible: Bool) { kind.isHidden = !visible || kind.stringValue.isEmpty }

    func set(_ entry: LauncherEntry, image: NSImage?) {
        name.stringValue = entry.title
        subtitle.stringValue = entry.subtitle ?? ""
        subtitle.isHidden = entry.subtitle == nil
        kind.stringValue = entry.kind
        kind.isHidden = true // revealed on the selected row only
        toolTip = switch entry.action {
        case .app(let url), .file(let url, _, _): url.path
        case .systemSetting: "系统设置 · \(entry.title)"
        case .command: entry.title
        case .calculation(let calc): "\(calc.expression) = \(calc.formatted)"
        }
        glyph.image = image
    }
}

@MainActor
private final class FooterBarView: NSView {
    var onPrimary: (() -> Void)?
    var onActions: ((NSView) -> Void)?

    private let pill = ActionPillContainer()
    private let primaryLabel = NSTextField(labelWithString: "打开")
    private let primaryArea = ClickableView()
    let actionsButton = ClickableView()

    override init(frame: NSRect) {
        super.init(frame: frame)

        primaryLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        primaryLabel.textColor = .labelColor
        let primaryStack = NSStackView(views: [primaryLabel, KeycapView("↩")])
        primaryStack.spacing = 6
        primaryStack.alignment = .centerY
        primaryStack.translatesAutoresizingMaskIntoConstraints = false
        primaryArea.addSubview(primaryStack)
        primaryArea.onClick = { [weak self] in self?.onPrimary?() }

        let sep = HairlineView()

        let actionsLabel = NSTextField(labelWithString: "操作")
        actionsLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        actionsLabel.textColor = .secondaryLabelColor
        let actionsStack = NSStackView(views: [actionsLabel, KeycapView("⌘"), KeycapView("K")])
        actionsStack.spacing = 4
        actionsStack.alignment = .centerY
        actionsStack.translatesAutoresizingMaskIntoConstraints = false
        actionsButton.addSubview(actionsStack)
        actionsButton.onClick = { [weak self] in
            guard let self else { return }
            self.onActions?(self.actionsButton)
        }

        for v in [primaryArea, sep, actionsButton] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            pill.content.addSubview(v)
        }
        pill.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pill)

        NSLayoutConstraint.activate([
            pill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            pill.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            pill.heightAnchor.constraint(equalToConstant: 32),

            primaryArea.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 14),
            primaryArea.topAnchor.constraint(equalTo: pill.topAnchor),
            primaryArea.bottomAnchor.constraint(equalTo: pill.bottomAnchor),
            primaryStack.leadingAnchor.constraint(equalTo: primaryArea.leadingAnchor),
            primaryStack.trailingAnchor.constraint(equalTo: primaryArea.trailingAnchor),
            primaryStack.centerYAnchor.constraint(equalTo: primaryArea.centerYAnchor),

            sep.leadingAnchor.constraint(equalTo: primaryArea.trailingAnchor, constant: 12),
            sep.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            sep.widthAnchor.constraint(equalToConstant: 1),
            sep.heightAnchor.constraint(equalToConstant: 14),

            actionsButton.leadingAnchor.constraint(equalTo: sep.trailingAnchor, constant: 12),
            actionsButton.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -10),
            actionsButton.topAnchor.constraint(equalTo: pill.topAnchor),
            actionsButton.bottomAnchor.constraint(equalTo: pill.bottomAnchor),
            actionsStack.leadingAnchor.constraint(equalTo: actionsButton.leadingAnchor),
            actionsStack.trailingAnchor.constraint(equalTo: actionsButton.trailingAnchor),
            actionsStack.centerYAnchor.constraint(equalTo: actionsButton.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    /// Only the pill takes clicks; the rest of the strip lets the list underneath stay clickable.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    func update(status text: String, primaryTitle: String, enabled: Bool) {
        // The selected row already shows what will run; keep the detail as a hover hint only.
        pill.toolTip = text
        primaryLabel.stringValue = primaryTitle
        pill.alphaValue = enabled ? 1.0 : 0.45
    }
}

@MainActor
private final class ActionPillContainer: NSView {
    private let blur = NSVisualEffectView()
    /// Children go here so they draw above the frosted background.
    let content = NSView()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        blur.material = .hudWindow
        blur.blendingMode = .withinWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 16
        blur.layer?.masksToBounds = true
        for v in [blur, content] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: leadingAnchor), v.trailingAnchor.constraint(equalTo: trailingAnchor),
                                         v.topAnchor.constraint(equalTo: topAnchor), v.bottomAnchor.constraint(equalTo: bottomAnchor)])
        }
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.28
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -2)
    }
    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 16
        layer?.borderColor = Theme.pillBorder.cgColor
        layer?.borderWidth = 0.75
    }
}

@MainActor
private final class ClickableView: NSView {
    var onClick: (() -> Void)?
    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if bounds.contains(p) { onClick?() }
    }
}
