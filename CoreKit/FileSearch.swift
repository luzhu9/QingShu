import Foundation

public struct FileSearchResult: Equatable, Sendable {
    public let path: String
    public let name: String
    public let parentDisplay: String
    public let isDirectory: Bool
    public let modifiedAt: Date?
    public let score: Int

    public init(path: String,
                name: String,
                parentDisplay: String,
                isDirectory: Bool,
                modifiedAt: Date?,
                score: Int) {
        self.path = path
        self.name = name
        self.parentDisplay = parentDisplay
        self.isDirectory = isDirectory
        self.modifiedAt = modifiedAt
        self.score = score
    }
}

public enum FileSearchMatcher {
    private static let ignoredDirNames: Set<String> = [
        "node_modules", ".git", ".svn", ".hg", ".build", ".swiftpm",
        "DerivedData", "Pods", "__pycache__", ".venv", "venv",
        ".Trash", "Caches", ".cache", "site-packages"
    ]

    private static let officeExtensions: Set<String> = [
        "xlsx", "xls", "xlsm", "xlsb", "csv", "numbers",
        "docx", "doc", "pages", "pptx", "ppt", "key", "pdf", "md", "txt"
    ]

    private static let tokenSeparators = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: ".-_/\\,、:：;；()（）[]【】"))

    /// Avoid noisy single-ASCII file lookups; trigger immediately for CJK or >= 2 chars.
    public static func shouldQuery(_ rawQuery: String) -> Bool {
        let q = LauncherSearch.normalized(rawQuery)
        guard !q.isEmpty else { return false }
        if q.count >= 2 { return true }
        return q.unicodeScalars.contains { $0.value > 0x7f }
    }

    public static func tokens(for rawQuery: String) -> [String] {
        let q = LauncherSearch.normalized(rawQuery)
        guard !q.isEmpty else { return [] }
        let parts = q.components(separatedBy: tokenSeparators).filter { !$0.isEmpty }
        return parts.isEmpty ? [q] : parts
    }

    /// Build a safe CoreServices MDQuery predicate for filename matching.
    public static func spotlightPredicate(for rawQuery: String) -> String? {
        guard shouldQuery(rawQuery) else { return nil }
        let parts = tokens(for: rawQuery)
        guard !parts.isEmpty else { return nil }
        let clauses = parts.map { token -> String in
            let escaped = escapeSpotlightLiteral(token)
            return "kMDItemFSName == '*\(escaped)*'cd"
        }
        return (clauses + ["kMDItemContentType != 'com.apple.application-bundle'"]).joined(separator: " && ")
    }

    public static func escapeSpotlightLiteral(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.count)
        for ch in value {
            switch ch {
            case "\\", "'", "\"", "*", "?":
                out.append("\\")
                out.append(ch)
            default:
                out.append(ch)
            }
        }
        return out
    }

    public static func shouldIgnore(path: String,
                                    homePath: String,
                                    showHidden: Bool,
                                    allowLibrary: Bool = false,
                                    scopeRoot: String? = nil) -> Bool {
        let url = URL(fileURLWithPath: path)
        let filename = url.lastPathComponent
        if filename.isEmpty || filename == ".DS_Store" { return true }
        // Ignore Microsoft Office / WPS temporary lock files (e.g. ~$月报.xlsx)
        if filename.hasPrefix("~$") || filename.hasPrefix(".~") { return true }
        if url.pathExtension.lowercased() == "app" { return true }

        let base = scopeRoot ?? homePath
        let normalizedBase = base.hasSuffix("/") ? base : base + "/"
        let relative: String
        if path.hasPrefix(normalizedBase) {
            relative = String(path.dropFirst(normalizedBase.count))
        } else {
            relative = path
        }

        let components = relative.split(separator: "/")
        if scopeRoot == nil && !allowLibrary, let first = components.first, first == "Library" {
            return true
        }
        for comp in components {
            let s = String(comp)
            if ignoredDirNames.contains(s) { return true }
            if !showHidden && s.hasPrefix(".") { return true }
            if s.lowercased().hasSuffix(".app") { return true }
        }
        return false
    }

    public static func abbreviatedParent(of path: String, homePath: String) -> String {
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
        let cleanHome = homePath.hasSuffix("/") ? String(homePath.dropLast()) : homePath
        if parent == cleanHome { return "~" }
        if parent.hasPrefix(cleanHome + "/") {
            return "~" + parent.dropFirst(cleanHome.count)
        }
        return parent
    }

    /// Score a candidate file/folder against a normalized query and its tokens.
    /// Avoids loose scattered-character subsequences (which create noise across thousands of files),
    /// favoring exact/prefix/substring, pinyin & initials, multi-token, and mild typo tolerance.
    public static func score(query: String,
                             tokens: [String],
                             filename: String,
                             keys: [String],
                             isDirectory: Bool,
                             modifiedAt: Date?,
                             now: Date = Date()) -> Int? {
        guard !query.isEmpty, !filename.isEmpty else { return nil }
        let normName = LauncherSearch.normalized(filename)
        let stem = LauncherSearch.normalized(URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent)

        var base: Int?

        // 1. Direct filename / stem match (exact, prefix, substring; plus typo for >= 4 ASCII chars)
        if let s = strictFileScore(query: query, in: normName) {
            base = max(base ?? Int.min, s)
        }
        if stem != normName, let s = strictFileScore(query: query, in: stem) {
            base = max(base ?? Int.min, s + 200)
        }

        // 2. Pinyin / initials keys match (e.g. "ygjk" or "youguan" -> "油罐解库需求11.12.xlsx")
        for key in keys {
            if let s = strictFileScore(query: query, in: key) {
                base = max(base ?? Int.min, s - 400)
            }
        }

        // 3. Multi-token match (e.g. "11.12" -> ["11", "12"] matching "2026-11-12", or "yb xlsx")
        if tokens.count >= 2 {
            var allMatched = true
            var inOrder = true
            var cursor = normName.startIndex
            var tokenScore = 14_000
            for token in tokens {
                if let range = normName.range(of: token) {
                    if range.lowerBound < cursor { inOrder = false }
                    else { cursor = range.upperBound }
                    tokenScore += 600
                } else if keys.contains(where: { $0.contains(token) }) {
                    inOrder = false
                    tokenScore += 300
                } else {
                    allMatched = false
                    break
                }
            }
            if allMatched {
                if inOrder { tokenScore += 2_000 }
                base = max(base ?? Int.min, tokenScore)
            }
        }

        guard var total = base else { return nil }

        // 4. Recency boost (recently edited files bubble up among similar matches)
        if let mod = modifiedAt {
            let age = max(0, now.timeIntervalSince(mod))
            if age < 86_400 { total += 1_800 }
            else if age < 7 * 86_400 { total += 1_200 }
            else if age < 30 * 86_400 { total += 700 }
            else if age < 180 * 86_400 { total += 300 }
        }

        // 5. Subtle boost for office documents & spreadsheets on close ties
        let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
        if !isDirectory && officeExtensions.contains(ext) {
            total += 250
        }

        return total
    }

    private static func strictFileScore(query: String, in candidate: String) -> Int? {
        guard !candidate.isEmpty else { return nil }
        if candidate == query { return 100_000 }
        if candidate.hasPrefix(query) { return 50_000 - min(candidate.count, 500) }
        if let match = candidate.range(of: query) {
            return 20_000 - min(candidate.distance(from: candidate.startIndex, to: match.lowerBound), 500)
        }
        // Allow LauncherSearch's one-edit typo score only when >= 4 ASCII chars (skip scattered subsequences >= 2000)
        if query.utf8.count >= 4,
           let s = LauncherSearch.score(query: query, in: candidate),
           s < 2_000 {
            return s
        }
        return nil
    }
}
