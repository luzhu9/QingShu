import AppKit
import CoreKit
import QuartzCore

struct LauncherAction {
    enum Section: String, Equatable, Sendable {
        case item = "当前项操作"
        case settings = "轻枢设置"
    }

    let title: String
    let symbol: String
    let shortcut: String?
    let section: Section
    let isDestructive: Bool
    let searchKeys: [String]
    let handler: @MainActor () -> Void

    init(title: String,
         symbol: String,
         shortcut: String? = nil,
         section: Section = .item,
         isDestructive: Bool = false,
         handler: @escaping @MainActor () -> Void) {
        self.title = title
        self.symbol = symbol
        self.shortcut = shortcut
        self.section = section
        self.isDestructive = isDestructive
        self.searchKeys = LauncherSearch.keys(for: [title])
        self.handler = handler
    }

    var shortcutKeys: [String] {
        guard let shortcut, !shortcut.isEmpty else { return [] }
        return shortcut.map(String.init)
    }
}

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
    private let actionsOverlay = ActionsOverlayView()
    private lazy var bodyHeight = body.heightAnchor.constraint(equalToConstant: 0)
    private lazy var overlayBottomConstraint = actionsOverlay.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -6)
    private lazy var overlayHeightConstraint = actionsOverlay.heightAnchor.constraint(equalToConstant: 0)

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
    private var overlayReservedExtra: CGFloat = 0
    private var overlayEntryIdentity: String?
    private var swallowingDismissClick = false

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
        resetActionsOverlayState()
        swallowingDismissClick = false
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
        swallowingDismissClick = false
        if options.dismissOnBlur && isVisible && attachedSheet == nil {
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
        footer.onActions = { [weak self] in
            self?.toggleActionsOverlay()
        }

        actionsOverlay.isHidden = true
        actionsOverlay.setAccessibilityIdentifier("actions-overlay")
        actionsOverlay.onActivate = { [weak self] action in
            self?.runOverlayAction(action)
        }
        actionsOverlay.onHeightChange = { [weak self] height in
            self?.overlayHeightConstraint.constant = height
        }

        for v in [header, body, actionsOverlay] as [NSView] {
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

            actionsOverlay.widthAnchor.constraint(equalToConstant: 300),
            actionsOverlay.trailingAnchor.constraint(equalTo: glass.trailingAnchor, constant: -10),
            overlayBottomConstraint,
            overlayHeightConstraint,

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

    func controlTextDidChange(_ obj: Notification) {
        if isActionsOverlayVisible {
            dismissActionsOverlay(restoreFocus: false)
        }
        refresh()
    }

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

        if isActionsOverlayVisible && selectedEntry()?.identity != overlayEntryIdentity {
            dismissActionsOverlay(restoreFocus: false)
        }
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
            extra = max(12 + Self.entryRowHeight + Self.footerHeight, overlayReservedExtra)
        } else {
            var contentHeight: CGFloat = 0
            for row in displayRows {
                switch row {
                case .header: contentHeight += Self.headerRowHeight + Self.rowSpacing
                case .entry: contentHeight += Self.entryRowHeight + Self.rowSpacing
                }
            }
            let scrollHeight = min(Self.maxScrollHeight, max(Self.entryRowHeight + 8, contentHeight + 4))
            extra = max(9 + scrollHeight + Self.footerHeight, overlayReservedExtra)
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
        switch event.type {
        case .leftMouseDown:
            swallowingDismissClick = false
            if isActionsOverlayVisible {
                let point = glass.convert(event.locationInWindow, from: nil)
                if !actionsOverlay.frame.contains(point) {
                    dismissActionsOverlay()
                    swallowingDismissClick = true
                    return
                }
            }
        case .leftMouseUp:
            if swallowingDismissClick {
                swallowingDismissClick = false
                return
            }
        case .rightMouseDown:
            if isActionsOverlayVisible {
                let point = glass.convert(event.locationInWindow, from: nil)
                if !actionsOverlay.frame.contains(point) {
                    dismissActionsOverlay()
                    return
                }
            }
        case .keyDown where attachedSheet == nil:
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            let activeField = isActionsOverlayVisible ? actionsOverlay.searchField : search
            let hasMarked = (activeField.currentEditor() as? NSTextView)?.hasMarkedText() == true
                || (firstResponder as? NSTextView)?.hasMarkedText() == true

            if mods == [.command] {
                switch event.keyCode {
                case 40: // ⌘K
                    toggleActionsOverlay()
                    return
                case 43: // ⌘,
                    openSettings()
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

            if isActionsOverlayVisible {
                if mods == [.control], !hasMarked {
                    switch event.keyCode {
                    case 45: // ⌃N
                        actionsOverlay.moveSelection(delta: 1); return
                    case 35: // ⌃P
                        actionsOverlay.moveSelection(delta: -1); return
                    default: break
                    }
                }
                if mods.isEmpty, !hasMarked {
                    switch event.keyCode {
                    case 36, 76: // Return / keypad Enter
                        if !event.isARepeat, let action = actionsOverlay.selectedAction {
                            runOverlayAction(action)
                        }
                        return
                    case 125: actionsOverlay.moveSelection(delta: 1); return
                    case 126: actionsOverlay.moveSelection(delta: -1); return
                    case 53: dismissActionsOverlay(); return
                    default: break
                    }
                }
                super.sendEvent(event)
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
        default:
            break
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

    var isActionsOverlayVisible: Bool { !actionsOverlay.isHidden }
    var visibleOverlayActionTitles: [String] { actionsOverlay.visibleActionTitles }

    func actions(for entry: LauncherEntry) -> [LauncherAction] {
        let primarySymbol = switch entry.action {
        case .app: "arrow.up.forward.app"
        case .file(_, let isDirectory, _): isDirectory ? "folder" : "doc.text"
        case .systemSetting: "gearshape"
        case .command: "play"
        case .calculation: "doc.on.doc"
        }
        var items: [LauncherAction] = [
            LauncherAction(title: entry.primaryActionLabel, symbol: primarySymbol, shortcut: "↩") { [weak self] in
                self?.execute(entry)
            }
        ]

        switch entry.action {
        case .app(let url):
            items.append(LauncherAction(title: "在访达中显示", symbol: "folder", shortcut: "⌘↩") { [weak self] in
                self?.revealInFinder(entry)
            })
            items.append(LauncherAction(title: "复制应用路径", symbol: "doc.on.clipboard") { [weak self] in
                self?.copyTextAndClose(url.path)
            })
            if runningApp(for: url) != nil {
                items.append(LauncherAction(title: "退出 \(entry.title)", symbol: "xmark.circle", isDestructive: true) { [weak self] in
                    self?.quitApp(at: url)
                })
            }
        case .file(let url, let isDirectory, _):
            items.append(LauncherAction(title: "在访达中显示", symbol: "folder", shortcut: "⌘↩") { [weak self] in
                self?.revealInFinder(entry)
            })
            items.append(LauncherAction(title: "复制文件（可直接粘贴发送）", symbol: "doc.on.doc", shortcut: "⌘⇧C") { [weak self] in
                self?.copyFileObject(entry)
            })
            items.append(LauncherAction(title: "复制文件路径", symbol: "doc.on.clipboard") { [weak self] in
                self?.copyTextAndClose(url.path)
            })
            if !isDirectory {
                items.append(LauncherAction(title: "打开所在文件夹", symbol: "arrow.up.right.square") { [weak self] in
                    self?.openParentFolder(of: url)
                })
            }
        case .systemSetting, .command:
            break
        case .calculation(let calc):
            if calc.formatted != calc.copyText {
                items.append(LauncherAction(title: "复制带千分位结果（\(calc.formatted)）", symbol: "number") { [weak self] in
                    self?.copyTextAndClose(calc.formatted)
                })
            }
            items.append(LauncherAction(title: "复制完整算式", symbol: "equal.square") { [weak self] in
                self?.copyTextAndClose("\(calc.expression) = \(calc.copyText)")
            })
        }

        items.append(LauncherAction(title: "打开轻枢设置", symbol: "gearshape", shortcut: "⌘,", section: .settings) { [weak self] in
            self?.openSettings()
        })
        return items
    }

    private func toggleActionsOverlay() {
        if isActionsOverlayVisible {
            dismissActionsOverlay()
        } else {
            presentActionsOverlay()
        }
    }

    private func presentActionsOverlay() {
        guard let entry = selectedEntry() else { return }
        overlayEntryIdentity = entry.identity
        let height = actionsOverlay.configure(actions: actions(for: entry))
        overlayHeightConstraint.constant = height
        overlayReservedExtra = Self.footerHeight + 6 + height + 10
        table.hoverEnabled = false
        resizeForResults()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        overlayBottomConstraint.constant = reduceMotion ? -6 : -2
        actionsOverlay.alphaValue = 0
        actionsOverlay.isHidden = false
        glass.layoutSubtreeIfNeeded()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            actionsOverlay.animator().alphaValue = 1
            if !reduceMotion {
                overlayBottomConstraint.animator().constant = -6
            }
        }
        makeFirstResponder(actionsOverlay.searchField)
    }

    private func resetActionsOverlayState() {
        actionsOverlay.layer?.removeAllAnimations()
        actionsOverlay.isHidden = true
        actionsOverlay.alphaValue = 1
        overlayBottomConstraint.constant = -6
        overlayEntryIdentity = nil
        overlayReservedExtra = 0
        table.hoverEnabled = true
        actionsOverlay.clear()
    }

    private func dismissActionsOverlay(restoreFocus: Bool = true) {
        guard isActionsOverlayVisible else { return }
        resetActionsOverlayState()
        resizeForResults()
        if restoreFocus {
            makeFirstResponder(search)
            (search.currentEditor() as? NSTextView)?.selectedRange = NSRange(location: search.stringValue.utf16.count, length: 0)
        }
    }

    private func runOverlayAction(_ action: LauncherAction) {
        dismissActionsOverlay(restoreFocus: false)
        action.handler()
    }

    private func revealSelectedInFinder() {
        guard let item = selectedEntry() else { return }
        revealInFinder(item)
    }

    private func revealInFinder(_ item: LauncherEntry) {
        switch item.action {
        case .app(let url), .file(let url, _, _):
            recordUsage(for: item)
            close()
            NSWorkspace.shared.activateFileViewerSelecting([url])
        default:
            execute(item)
        }
    }

    private func copySelectedFileObject() {
        guard let item = selectedEntry() else { return }
        copyFileObject(item)
    }

    private func copyFileObject(_ item: LauncherEntry) {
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

    private func runningApp(for url: URL) -> NSRunningApplication? {
        let target = url.standardizedFileURL
        return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == target }
    }

    private func openParentFolder(of url: URL) {
        close()
        NSWorkspace.shared.open(url.deletingLastPathComponent())
    }

    private func copyTextAndClose(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        close()
    }

    private func quitApp(at url: URL) {
        runningApp(for: url)?.terminate()
        close()
    }

    private func openSettings() {
        let perform = runCommand
        close()
        perform("core.settings")
    }

    private func recordUsage(for entry: LauncherEntry, query: String? = nil) {
        if case .calculation = entry.action { return }
        usageStore?.record(id: entry.identity, query: query ?? search.stringValue)
    }

    private func execute(_ index: Int) {
        guard let result = entry(at: index) else { return }
        execute(result)
    }

    private func execute(_ result: LauncherEntry) {
        guard !launching else { return }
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
            copyTextAndClose(calc.copyText)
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
    var hoverEnabled = true {
        didSet {
            if !hoverEnabled { setHovered(-1) }
        }
    }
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
        guard hoverEnabled else { return }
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
    var onActions: (() -> Void)?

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
            self?.onActions?()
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

@MainActor
private final class ActionsOverlayView: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private enum OverlayRow {
        case header(String, showDivider: Bool)
        case action(LauncherAction)
    }

    private static let searchHeight: CGFloat = 36
    private static let headerHeight: CGFloat = 22
    private static let dividerHeaderHeight: CGFloat = 28
    private static let rowHeight: CGFloat = 32
    private static let rowSpacing: CGFloat = 2
    private static let listPadding: CGFloat = 4
    private static let maxListHeight: CGFloat = 8 * (rowHeight + rowSpacing)

    var onActivate: ((LauncherAction) -> Void)?
    var onHeightChange: ((CGFloat) -> Void)?

    let searchField = NSTextField()

    private let clipView = NSView()
    private let blur = NSVisualEffectView()
    private let tintView = NSView()
    private let scroll = NSScrollView()
    private let table = OverlayTableView()
    private let emptyLabel = NSTextField(labelWithString: "没有匹配的操作")

    private var allActions: [LauncherAction] = []
    private var displayRows: [OverlayRow] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.32
        layer?.shadowRadius = 16
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        clipView.wantsLayer = true
        clipView.layer?.cornerRadius = 12
        clipView.layer?.masksToBounds = true
        clipView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(clipView)
        NSLayoutConstraint.activate([
            clipView.leadingAnchor.constraint(equalTo: leadingAnchor),
            clipView.trailingAnchor.constraint(equalTo: trailingAnchor),
            clipView.topAnchor.constraint(equalTo: topAnchor),
            clipView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active

        tintView.wantsLayer = true

        let searchContainer = NSView()
        let searchIcon = NSImageView()
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12.5, weight: .regular))
        searchIcon.contentTintColor = .tertiaryLabelColor
        searchIcon.imageScaling = .scaleProportionallyDown
        searchIcon.setAccessibilityElement(false)

        searchField.placeholderString = "搜索操作…"
        searchField.setAccessibilityLabel("搜索操作")
        searchField.font = .systemFont(ofSize: 13, weight: .regular)
        searchField.textColor = .labelColor
        searchField.isBezeled = false
        searchField.focusRingType = .none
        searchField.drawsBackground = false
        searchField.lineBreakMode = .byTruncatingTail
        searchField.delegate = self

        for v in [searchIcon, searchField] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            searchContainer.addSubview(v)
        }
        NSLayoutConstraint.activate([
            searchIcon.leadingAnchor.constraint(equalTo: searchContainer.leadingAnchor, constant: 12),
            searchIcon.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 16),
            searchIcon.heightAnchor.constraint(equalToConstant: 16),

            searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 7),
            searchField.trailingAnchor.constraint(equalTo: searchContainer.trailingAnchor, constant: -12),
            searchField.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor)
        ])

        let hairline = HairlineView()

        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false

        table.headerView = nil
        table.style = .plain
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = NSSize(width: 0, height: Self.rowSpacing)
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .regular
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: .init("action"))
        column.width = 300
        column.resizingMask = [.autoresizingMask]
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.setAccessibilityLabel("操作列表")
        table.isSelectableRow = { [weak self] row in
            self?.isSelectable(row) == true
        }
        table.onHoverRow = { [weak self] row in
            self?.select(row)
        }
        table.onActivateRow = { [weak self] row in
            self?.activateRow(row)
        }
        scroll.documentView = table

        emptyLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.isHidden = true

        for v in [blur, tintView, searchContainer, hairline, scroll, emptyLabel] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            clipView.addSubview(v)
        }
        NSLayoutConstraint.activate([
            blur.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            blur.topAnchor.constraint(equalTo: clipView.topAnchor),
            blur.bottomAnchor.constraint(equalTo: clipView.bottomAnchor),

            tintView.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            tintView.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            tintView.topAnchor.constraint(equalTo: clipView.topAnchor),
            tintView.bottomAnchor.constraint(equalTo: clipView.bottomAnchor),

            searchContainer.topAnchor.constraint(equalTo: clipView.topAnchor),
            searchContainer.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            searchContainer.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            searchContainer.heightAnchor.constraint(equalToConstant: Self.searchHeight),

            hairline.topAnchor.constraint(equalTo: searchContainer.bottomAnchor),
            hairline.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1),

            scroll.topAnchor.constraint(equalTo: hairline.bottomAnchor, constant: Self.listPadding),
            scroll.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: clipView.bottomAnchor, constant: -Self.listPadding),

            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        super.updateLayer()
        layer?.cornerRadius = 12
        layer?.borderColor = Theme.hairline.cgColor
        layer?.borderWidth = 1
        tintView.layer?.backgroundColor = Theme.panelTint.cgColor
    }

    var selectedAction: LauncherAction? {
        guard displayRows.indices.contains(table.selectedRow),
              case .action(let action) = displayRows[table.selectedRow] else { return nil }
        return action
    }

    var visibleActionTitles: [String] {
        displayRows.compactMap { row in
            if case .action(let action) = row { return action.title }
            return nil
        }
    }

    @discardableResult
    func configure(actions: [LauncherAction]) -> CGFloat {
        allActions = actions
        searchField.stringValue = ""
        return rebuildRows()
    }

    func clear() {
        allActions.removeAll()
        displayRows.removeAll()
        searchField.stringValue = ""
        table.reloadData()
    }

    func controlTextDidChange(_ obj: Notification) {
        let height = rebuildRows()
        onHeightChange?(height)
    }

    func moveSelection(delta: Int) {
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

    @discardableResult
    private func rebuildRows() -> CGFloat {
        let q = LauncherSearch.normalized(searchField.stringValue)
        var rows: [OverlayRow] = []
        let sections: [LauncherAction.Section] = [.item, .settings]

        for section in sections {
            let candidates = allActions.filter { $0.section == section }
            let matched: [LauncherAction]
            if q.isEmpty {
                matched = candidates
            } else {
                matched = candidates.enumerated().compactMap { index, action -> (action: LauncherAction, score: Int, index: Int)? in
                    guard let score = action.searchKeys.compactMap({ LauncherSearch.score(query: q, in: $0) }).max() else { return nil }
                    return (action, score, index)
                }.sorted { a, b in
                    if a.score != b.score { return a.score > b.score }
                    return a.index < b.index
                }.map(\.action)
            }
            guard !matched.isEmpty else { continue }
            rows.append(.header(section.rawValue, showDivider: !rows.isEmpty))
            rows += matched.map { .action($0) }
        }

        displayRows = rows
        emptyLabel.isHidden = !displayRows.isEmpty
        table.reloadData()

        if let first = firstSelectableRow() {
            select(first)
        } else {
            table.deselectAll(nil)
        }

        let contentHeight: CGFloat = displayRows.reduce(0) { sum, row in
            switch row {
            case .header(_, let showDivider):
                return sum + (showDivider ? Self.dividerHeaderHeight : Self.headerHeight) + Self.rowSpacing
            case .action:
                return sum + Self.rowHeight + Self.rowSpacing
            }
        }
        let listHeight = displayRows.isEmpty ? 52 : min(Self.maxListHeight, max(Self.rowHeight + Self.rowSpacing, contentHeight))
        return Self.searchHeight + 1 + Self.listPadding * 2 + listHeight
    }

    private func isSelectable(_ row: Int) -> Bool {
        guard displayRows.indices.contains(row) else { return false }
        if case .action = displayRows[row] { return true }
        return false
    }

    private func firstSelectableRow() -> Int? {
        displayRows.firstIndex {
            if case .action = $0 { return true }
            return false
        }
    }

    private func select(_ row: Int) {
        guard isSelectable(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func activateRow(_ row: Int) {
        guard displayRows.indices.contains(row), case .action(let action) = displayRows[row] else { return }
        onActivate?(action)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { displayRows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard displayRows.indices.contains(row) else { return Self.rowHeight }
        switch displayRows[row] {
        case .header(_, let showDivider): return showDivider ? Self.dividerHeaderHeight : Self.headerHeight
        case .action: return Self.rowHeight
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        isSelectable(row)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard displayRows.indices.contains(row) else { return NSTableRowView() }
        switch displayRows[row] {
        case .header: return SectionTableRowView()
        case .action: return OverlayRowView()
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard displayRows.indices.contains(row) else { return nil }
        switch displayRows[row] {
        case .header(let title, let showDivider):
            let reuse = NSUserInterfaceItemIdentifier("overlay-section")
            let view = tableView.makeView(withIdentifier: reuse, owner: self) as? OverlaySectionCell ?? OverlaySectionCell()
            view.identifier = reuse
            view.setTitle(title, showDivider: showDivider)
            return view
        case .action(let action):
            let reuse = NSUserInterfaceItemIdentifier("overlay-action")
            let view = tableView.makeView(withIdentifier: reuse, owner: self) as? OverlayActionCell ?? OverlayActionCell()
            view.identifier = reuse
            view.set(action)
            return view
        }
    }
}

@MainActor
private final class OverlayTableView: NSTableView {
    var isSelectableRow: ((Int) -> Bool)?
    var onHoverRow: ((Int) -> Void)?
    var onActivateRow: ((Int) -> Void)?

    private var tracking: NSTrackingArea?
    private var pressedRow = -1

    override var acceptsFirstResponder: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let r = row(at: point)
        if r >= 0, isSelectableRow?(r) == true, r != selectedRow {
            onHoverRow?(r)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let r = row(at: point)
        if r >= 0, isSelectableRow?(r) == true {
            pressedRow = r
            onHoverRow?(r)
        } else {
            pressedRow = -1
        }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let r = row(at: point)
        let target = pressedRow
        pressedRow = -1
        if r >= 0, r == target, isSelectableRow?(r) == true {
            onActivateRow?(r)
        }
    }
}

@MainActor
private final class OverlaySectionCell: NSTableCellView {
    private let hairline = HairlineView()
    private let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .tertiaryLabelColor
        for v in [hairline, label] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            hairline.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            hairline.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            hairline.heightAnchor.constraint(equalToConstant: 1),

            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func setTitle(_ text: String, showDivider: Bool) {
        label.stringValue = text
        hairline.isHidden = !showDivider
    }
}

@MainActor
private final class OverlayRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { false }
        set { }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let rect = bounds.insetBy(dx: 6, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        Theme.rowSelection.setFill()
        path.fill()
        Theme.rowSelectionBorder.setStroke()
        path.lineWidth = 0.75
        path.stroke()
    }
}

@MainActor
private final class OverlayActionCell: NSTableCellView {
    private let glyph = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let shortcutStack = NSStackView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        glyph.imageScaling = .scaleProportionallyDown
        titleLabel.font = .systemFont(ofSize: 13, weight: .regular)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        shortcutStack.orientation = .horizontal
        shortcutStack.spacing = 3
        shortcutStack.alignment = .centerY
        shortcutStack.setContentHuggingPriority(.required, for: .horizontal)
        shortcutStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        for v in [glyph, titleLabel, shortcutStack] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            glyph.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            glyph.centerYAnchor.constraint(equalTo: centerYAnchor),
            glyph.widthAnchor.constraint(equalToConstant: 16),
            glyph.heightAnchor.constraint(equalToConstant: 16),

            titleLabel.leadingAnchor.constraint(equalTo: glyph.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: shortcutStack.leadingAnchor, constant: -8),

            shortcutStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            shortcutStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func set(_ action: LauncherAction) {
        titleLabel.stringValue = action.title
        titleLabel.textColor = action.isDestructive ? .systemRed : .labelColor

        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .regular)
        glyph.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: action.title)?
            .withSymbolConfiguration(config)
        glyph.contentTintColor = action.isDestructive ? .systemRed : .secondaryLabelColor

        for view in shortcutStack.arrangedSubviews {
            shortcutStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for key in action.shortcutKeys {
            shortcutStack.addArrangedSubview(KeycapView(key))
        }
        shortcutStack.isHidden = action.shortcutKeys.isEmpty
    }
}
