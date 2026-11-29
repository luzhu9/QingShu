import Foundation

public enum LauncherSearch {
    public static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Build once per name, not on every keystroke. Han-to-Latin uses system ICU locally.
    public static func keys(for names: [String]) -> [String] {
        var keys = Set<String>()
        for name in names {
            keys.insert(normalized(name))
            guard name.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }),
                  let pinyin = name.applyingTransform(.mandarinToLatin, reverse: false) else { continue }
            let words = normalized(pinyin).split { !$0.isLetter && !$0.isNumber }
            keys.insert(words.joined()); keys.insert(String(words.compactMap(\.first)))
        }
        return keys.filter { !$0.isEmpty }.sorted()
    }

    /// Exact, prefix, substring, ordered abbreviation, then one-edit spelling fallback.
    public static func score(query: String, in candidate: String) -> Int? {
        if query.isEmpty { return 0 }; guard !candidate.isEmpty else { return nil }
        if candidate == query { return 100_000 }
        if candidate.hasPrefix(query) { return 50_000 - min(candidate.count, 500) }
        if let match = candidate.range(of: query) {
            return 20_000 - min(candidate.distance(from: candidate.startIndex, to: match.lowerBound), 500)
        }
        var cursor = candidate.startIndex, start = 0, offset = 0
        for (n, letter) in query.enumerated() {
            while cursor < candidate.endIndex, candidate[cursor] != letter { candidate.formIndex(after: &cursor); offset += 1 }
            guard cursor < candidate.endIndex else { return typoScore(query, candidate) }
            if n == 0 { start = offset }; candidate.formIndex(after: &cursor); offset += 1
        }
        return 10_000 - min((offset - start) * 4 + start, 8_000)
    }

    private static func typoScore(_ query: String, _ name: String) -> Int? {
        let n = query.utf8.count
        guard (3...48).contains(n), query.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) }) else { return nil }
        let q = Array(query.utf8), prefix = Array(name.utf8.prefix(n + 1))
        // Short queries otherwise return almost every three-letter app. For YAC vs YAB
        // require YA to agree, and do not accept YA alone as an approximate prefix.
        if n == 3 && q.prefix(2) != prefix.prefix(2) { return nil }
        for k in [n, n + 1, n - 1] where k <= prefix.count && (n > 3 || k >= n) {
            let c = prefix.prefix(k)
            let first = (0..<min(n, k)).first { q[$0] != c[$0] } ?? min(n, k)
            let match: Bool
            if n == k {
                match = q.dropFirst(first + 1).elementsEqual(c.dropFirst(first + 1)) ||
                    (first + 1 < n && q[first] == c[first + 1] && q[first + 1] == c[first] && q.dropFirst(first + 2).elementsEqual(c.dropFirst(first + 2)))
            } else if n < k { match = q.dropFirst(first).elementsEqual(c.dropFirst(first + 1)) }
            else { match = q.dropFirst(first + 1).elementsEqual(c.dropFirst(first)) }
            if match { return 1_000 + (name.utf8.count == k ? 100 : 0) - min(name.utf8.count, 90) }
        }
        return nil
    }
}
