import Foundation
import CoreServices
import CoreKit

/// On-demand dual-engine local file search for macOS:
/// 1) Spotlight (`MDQuery`) for instant home/custom-folder search (0 MB idle).
/// 2) Bounded local pinyin/fuzzy index for priority folders (Desktop/Documents/Downloads or custom)
///    so Chinese pinyin/initials (e.g. `ygjk`, `yuebao`) match local files immediately.
/// Allocated per LauncherPanel lifetime and fully released on `stop()`.
@MainActor
final class FileSearchEngine {
    struct Config: Sendable {
        var customFolders: [String] = []
        var showHidden: Bool = false
    }

    private struct LocalEntry: Sendable {
        let path: String
        let name: String
        let parentDisplay: String
        let isDirectory: Bool
        let modifiedAt: Date?
        let keys: [String]
    }

    private let config: Config
    private let homePath: String
    private let allowLibrary: Bool
    private var localEntries: [LocalEntry] = []
    private var indexTask: Task<Void, Never>?
    private var queryTask: Task<Void, Never>?
    private var activeQuery: String = ""
    private var generation = 0
    private var activeLimit = 18
    private var spotlightHits: [FileSearchResult] = []
    var isSearching: Bool {
        FileSearchMatcher.shouldQuery(activeQuery) && (indexTask != nil || queryTask != nil)
    }
    private var onUpdate: ((String, [FileSearchResult]) -> Void)?
    private weak var usageStore: UsageStore?

    init(config: Config,
         usageStore: UsageStore? = nil,
         onUpdate: @escaping (String, [FileSearchResult]) -> Void) {
        self.config = config
        self.homePath = URL(fileURLWithPath: FileManager.default.homeDirectoryForCurrentUser.path).standardizedFileURL.path
        self.allowLibrary = config.customFolders.contains { $0.contains("/Library") }
        self.usageStore = usageStore
        self.onUpdate = onUpdate

        let roots = Self.localScanRoots(customFolders: config.customFolders, homePath: homePath)
        let home = homePath
        let showHidden = config.showHidden
        let allowLib = allowLibrary

        indexTask = Task.detached(priority: .utility) { [weak self] in
            let entries = Self.scanLocalFolders(roots: roots, homePath: home, showHidden: showHidden, allowLibrary: allowLib)
            guard !Task.isCancelled else { return }
            await self?.didFinishLocalIndex(entries)
        }
    }

    deinit {
        indexTask?.cancel()
        queryTask?.cancel()
    }

    func stop() {
        generation += 1; activeQuery = ""; spotlightHits.removeAll()
        indexTask?.cancel()
        indexTask = nil
        queryTask?.cancel()
        queryTask = nil
        localEntries.removeAll(keepingCapacity: false)
        usageStore = nil
        onUpdate = nil
    }

    /// Triggers an immediate local-index match and an async debounced Spotlight MDQuery.
    func search(_ rawQuery: String, limit: Int = 18) -> [FileSearchResult] {
        generation += 1
        let ticket = generation
        activeLimit = limit
        spotlightHits.removeAll()
        activeQuery = rawQuery
        queryTask?.cancel()
        queryTask = nil

        guard FileSearchMatcher.shouldQuery(rawQuery) else {
            return []
        }

        let normQuery = LauncherSearch.normalized(rawQuery)
        let tokens = FileSearchMatcher.tokens(for: rawQuery)
        let scorer: UsageQueryScorer? = (usageStore?.history.isEmpty == false)
            ? usageStore?.history.scorer(forNormalizedQuery: normQuery)
            : nil
        let immediate = Self.matchLocal(entries: localEntries, query: normQuery, tokens: tokens, limit: limit, scorer: scorer)

        let scopes = config.customFolders.isEmpty ? [homePath] : config.customFolders
        let home = homePath
        let showHidden = config.showHidden
        let allowLib = allowLibrary

        queryTask = Task.detached(priority: .userInitiated) { [weak self] in
            // Tiny debounce avoids queuing redundant Spotlight queries during rapid typing
            try? await Task.sleep(nanoseconds: 45_000_000)
            guard !Task.isCancelled else { return }
            let spotlight = Self.runSpotlight(
                rawQuery: rawQuery,
                normQuery: normQuery,
                tokens: tokens,
                scopes: scopes,
                homePath: home,
                showHidden: showHidden,
                allowLibrary: allowLib
            )
            guard !Task.isCancelled else { return }
            await self?.deliverSpotlight(spotlight, generation: ticket)
        }

        return immediate
    }

    private func didFinishLocalIndex(_ entries: [LocalEntry]) {
        localEntries = entries
        indexTask = nil
        publishCurrentResults()
    }

    private func deliverSpotlight(_ hits: [FileSearchResult], generation ticket: Int) {
        guard generation == ticket else { return }
        queryTask = nil
        spotlightHits = hits
        publishCurrentResults()
    }

    private func publishCurrentResults() {
        guard FileSearchMatcher.shouldQuery(activeQuery) else { return }
        let normQuery = LauncherSearch.normalized(activeQuery)
        let scorer: UsageQueryScorer? = (usageStore?.history.isEmpty == false)
            ? usageStore?.history.scorer(forNormalizedQuery: normQuery)
            : nil
        let local = Self.matchLocal(
            entries: localEntries,
            query: normQuery,
            tokens: FileSearchMatcher.tokens(for: activeQuery),
            limit: activeLimit * 2,
            scorer: scorer
        )
        let merged = Self.merge(spotlight: spotlightHits, local: local, limit: activeLimit, scorer: scorer)
        onUpdate?(activeQuery, merged)
    }

    // MARK: - Helpers (nonisolated, pure background work)

    private nonisolated static func localScanRoots(customFolders: [String], homePath: String) -> [URL] {
        let fm = FileManager.default
        if !customFolders.isEmpty {
            return customFolders
                .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL }
                .filter { fm.fileExists(atPath: $0.path) }
        }
        let defaults = ["Desktop", "Documents", "Downloads"].map {
            URL(fileURLWithPath: homePath).appendingPathComponent($0).standardizedFileURL
        }
        return defaults.filter { fm.fileExists(atPath: $0.path) }
    }

    private nonisolated static func scanLocalFolders(roots: [URL],
                                                     homePath: String,
                                                     showHidden: Bool,
                                                     allowLibrary: Bool) -> [LocalEntry] {
        let fm = FileManager.default
        let maxEntries = 4_500
        let maxDepth = 5
        var seen = Set<String>()
        var results: [LocalEntry] = []
        results.reserveCapacity(512)

        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .contentModificationDateKey]
        let options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]

        for root in roots {
            guard let walk = fm.enumerator(
                at: root,
                includingPropertiesForKeys: keys,
                options: options,
                errorHandler: { _, _ in true }
            ) else { continue }

            for case let url as URL in walk {
                if Task.isCancelled || results.count >= maxEntries { return results }
                let path = url.standardizedFileURL.path

                if FileSearchMatcher.shouldIgnore(path: path, homePath: homePath, showHidden: showHidden, allowLibrary: allowLibrary, scopeRoot: root.path) {
                    if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        walk.skipDescendants()
                    }
                    continue
                }

                let values = try? url.resourceValues(forKeys: Set(keys))
                let isDir = values?.isDirectory == true && values?.isPackage != true
                if isDir && walk.level >= maxDepth {
                    walk.skipDescendants()
                }

                guard seen.insert(path).inserted else { continue }
                let name = url.lastPathComponent
                let stem = url.deletingPathExtension().lastPathComponent
                // Only compute ICU Mandarin-to-Latin pinyin for names containing CJK scalars
                let pinyinKeys: [String]
                if stem.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }) {
                    pinyinKeys = LauncherSearch.keys(for: [stem])
                } else {
                    pinyinKeys = []
                }

                results.append(LocalEntry(
                    path: path,
                    name: name,
                    parentDisplay: FileSearchMatcher.abbreviatedParent(of: path, homePath: homePath),
                    isDirectory: isDir,
                    modifiedAt: values?.contentModificationDate,
                    keys: pinyinKeys
                ))
            }
        }
        return results
    }

    private static func matchLocal(entries: [LocalEntry],
                                   query: String,
                                   tokens: [String],
                                   limit: Int,
                                   scorer: UsageQueryScorer? = nil) -> [FileSearchResult] {
        guard !entries.isEmpty else { return [] }
        let activeScorer = (scorer?.isEmpty == false) ? scorer : nil
        let now = Date()
        var matched: [FileSearchResult] = []
        for entry in entries {
            guard let s = FileSearchMatcher.score(
                query: query,
                tokens: tokens,
                filename: entry.name,
                keys: entry.keys,
                isDirectory: entry.isDirectory,
                modifiedAt: entry.modifiedAt,
                now: now
            ) else { continue }
            let boost = activeScorer?.fileBonus(forPath: entry.path) ?? 0
            matched.append(FileSearchResult(
                path: entry.path,
                name: entry.name,
                parentDisplay: entry.parentDisplay,
                isDirectory: entry.isDirectory,
                modifiedAt: entry.modifiedAt,
                score: s + boost
            ))
        }
        return rank(matched, limit: limit)
    }

    private nonisolated static func runSpotlight(rawQuery: String,
                                                 normQuery: String,
                                                 tokens: [String],
                                                 scopes: [String],
                                                 homePath: String,
                                                 showHidden: Bool,
                                                 allowLibrary: Bool) -> [FileSearchResult] {
        guard let predicate = FileSearchMatcher.spotlightPredicate(for: rawQuery) else { return [] }
        let attrs = [kMDItemPath, kMDItemFSName, kMDItemContentModificationDate, kMDItemContentType] as CFArray
        let sortAttrs = [kMDItemContentModificationDate] as CFArray
        guard let query = MDQueryCreate(kCFAllocatorDefault, predicate as CFString, attrs, sortAttrs) else { return [] }

        MDQuerySetSortOptionFlagsForAttribute(query, kMDItemContentModificationDate, kMDQueryReverseSortOrderFlag.rawValue)
        let expandedScopes = scopes.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.path }
        MDQuerySetSearchScope(query, expandedScopes as CFArray, 0)
        MDQuerySetMaxCount(query, 120)

        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        if Task.isCancelled { return [] }

        let count = MDQueryGetResultCount(query)
        let now = Date()
        var hits: [FileSearchResult] = []
        hits.reserveCapacity(min(count, 40))

        for i in 0..<count {
            if Task.isCancelled { return [] }
            guard let raw = MDQueryGetResultAtIndex(query, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let rawPath = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
            let path = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            let matchedScope = expandedScopes.first { scope in
                let prefix = scope.hasSuffix("/") ? scope : scope + "/"
                return path.hasPrefix(prefix)
            }
            let scopeRoot = (matchedScope == homePath) ? nil : matchedScope
            if FileSearchMatcher.shouldIgnore(path: path, homePath: homePath, showHidden: showHidden, allowLibrary: allowLibrary, scopeRoot: scopeRoot) {
                continue
            }
            let name = (MDItemCopyAttribute(item, kMDItemFSName) as? String) ?? URL(fileURLWithPath: path).lastPathComponent
            let modDate = MDItemCopyAttribute(item, kMDItemContentModificationDate) as? Date
            let contentType = MDItemCopyAttribute(item, kMDItemContentType) as? String
            let isDir = contentType == "public.folder"

            let score = FileSearchMatcher.score(
                query: normQuery,
                tokens: tokens,
                filename: name,
                keys: [],
                isDirectory: isDir,
                modifiedAt: modDate,
                now: now
            ) ?? 12_000

            hits.append(FileSearchResult(
                path: path,
                name: name,
                parentDisplay: FileSearchMatcher.abbreviatedParent(of: path, homePath: homePath),
                isDirectory: isDir,
                modifiedAt: modDate,
                score: score
            ))
        }
        return hits
    }

    private static func merge(spotlight: [FileSearchResult],
                              local: [FileSearchResult],
                              limit: Int,
                              scorer: UsageQueryScorer? = nil) -> [FileSearchResult] {
        let activeScorer = (scorer?.isEmpty == false) ? scorer : nil
        let boostedSpotlight: [FileSearchResult]
        if let activeScorer {
            boostedSpotlight = spotlight.map { item in
                FileSearchResult(
                    path: item.path,
                    name: item.name,
                    parentDisplay: item.parentDisplay,
                    isDirectory: item.isDirectory,
                    modifiedAt: item.modifiedAt,
                    score: item.score + activeScorer.fileBonus(forPath: item.path)
                )
            }
        } else {
            boostedSpotlight = spotlight
        }
        var bestByPath: [String: FileSearchResult] = [:]
        bestByPath.reserveCapacity(boostedSpotlight.count + local.count)
        for item in boostedSpotlight + local {
            let key = item.path
            if let existing = bestByPath[key] {
                if item.score > existing.score {
                    bestByPath[key] = item
                }
            } else {
                bestByPath[key] = item
            }
        }
        return rank(Array(bestByPath.values), limit: limit)
    }

    private static func rank(_ items: [FileSearchResult], limit: Int) -> [FileSearchResult] {
        let sorted = items.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            let ta = a.modifiedAt?.timeIntervalSince1970 ?? 0
            let tb = b.modifiedAt?.timeIntervalSince1970 ?? 0
            if ta != tb { return ta > tb }
            let cmp = a.name.localizedStandardCompare(b.name)
            return cmp == .orderedSame ? a.path < b.path : cmp == .orderedAscending
        }
        return Array(sorted.prefix(limit))
    }
}
