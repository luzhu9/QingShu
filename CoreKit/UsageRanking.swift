import Foundation

/// Tuning bounds for usage-based ranking and persistent storage caps.
public struct UsageLimits: Equatable, Sendable {
    public var halfLifeSeconds: TimeInterval
    public var maxItems: Int
    public var maxQueries: Int
    public var maxEntriesPerQuery: Int
    public var maxPrefixLength: Int
    public var maxQueryLength: Int

    public init(halfLifeSeconds: TimeInterval = 14 * 86_400,
                maxItems: Int = 500,
                maxQueries: Int = 500,
                maxEntriesPerQuery: Int = 6,
                maxPrefixLength: Int = 24,
                maxQueryLength: Int = 64) {
        self.halfLifeSeconds = halfLifeSeconds
        self.maxItems = maxItems
        self.maxQueries = maxQueries
        self.maxEntriesPerQuery = maxEntriesPerQuery
        self.maxPrefixLength = maxPrefixLength
        self.maxQueryLength = maxQueryLength
    }

    public static let `default` = UsageLimits()
}

/// Decayed launch frequency and recency state for a single item identity.
public struct UsageItemRecord: Codable, Equatable, Sendable {
    public var count: Int
    public var decayedScore: Double
    public var lastUsedAt: Date

    public init(count: Int, decayedScore: Double, lastUsedAt: Date) {
        self.count = count
        self.decayedScore = decayedScore
        self.lastUsedAt = lastUsedAt
    }
}

/// Decayed query-to-selection association state for a (normalizedQuery, itemID) pair.
public struct UsageQueryRecord: Codable, Equatable, Sendable {
    public var count: Int
    public var decayedScore: Double
    public var lastUsedAt: Date

    public init(count: Int, decayedScore: Double, lastUsedAt: Date) {
        self.count = count
        self.decayedScore = decayedScore
        self.lastUsedAt = lastUsedAt
    }
}

/// Pure local usage ranking model combining exponential-decay frecency and query-to-selection learning.
///
/// Scoring design & tier invariants:
/// - `LauncherSearch.score` separates match quality into strict tiers:
///   - Exact:        100_000
///   - Prefix:       49_500 .. 49_999 (intra-tier spread <= 500, gap to Exact = 50_001)
///   - Substring:    19_500 .. 20_000 (intra-tier spread <= 500, gap to Prefix = 29_500)
///   - Abbreviation:  2_000 .. 10_000 (gap to Substring = 9_500)
///   - One-edit Typo:   910 ..  1_100 (gap to Substring >= 18_400)
/// - `FileSearchMatcher.score` uses the same 100_000 / 50_000 / 20_000 tier bases plus up to ~3_150
///   combined file tie-breakers (recency 0..1_800, office ext +250, stem +200, pinyin -400).
///
/// - Therefore `UsageHistory` caps total bonus at `maxTotalBonus = 9_000` (< 9_500):
///   1. `maxFrecencyBonus = 3_000`: `min(3_000, round(log2(1 + w) * 750))` using 14-day half-life decayed weight `w`.
///      Even 1 recent launch (`w = 1` -> +750) overcomes the 500-pt name-length spread within a tier.
///   2. `maxQueryBonus = 6_000`: `min(6_000, round(6_000 * (1 - exp(-qw))))` where exact query selection adds
///      `exactQueryWeight = 1.0` (+3_793 on first hit) and shorter prefixes add `prefixQueryWeight = 0.65` (+2_868).
///      Combined with `frecencyBonus` (>= +750 -> total >= +3_618), a query-learned item ranks #1 within its
///      prefix or substring tier even over an unlearned shorter-named item with max frecency (+3_000 + 500).
///   3. Because `maxTotalBonus = 9_000 < 9_500`:
///      - An abbreviation (max 10_000 + 9_000 = 19_000) or typo (max 1_100 + 9_000 = 10_100) NEVER beats Substring (>= 19_500),
///        Prefix (>= 49_500), or Exact (100_000).
///      - A substring (max 20_000 + 9_000 = 29_000) NEVER beats Prefix (>= 49_500).
///      - A prefix (max 49_999 + 9_000 = 58_999) NEVER beats Exact (100_000).
public struct UsageHistory: Codable, Equatable, Sendable {
    public static let maxFrecencyBonus = 3_000
    public static let maxQueryBonus = 6_000
    public static let maxTotalBonus = 9_000
    public static let exactQueryWeight = 1.0
    public static let prefixQueryWeight = 0.65

    private static let maxStoredItemWeight = 100.0
    private static let maxStoredQueryWeight = 12.0

    public var version: Int = 1
    public var items: [String: UsageItemRecord] = [:]
    public var queries: [String: [String: UsageQueryRecord]] = [:]

    public init() {}

    public var itemCount: Int { items.count }
    public var isEmpty: Bool { items.isEmpty && queries.isEmpty }

    public mutating func clear() {
        items.removeAll()
        queries.removeAll()
    }

    public static func fileIdentity(for path: String) -> String {
        "file:\(URL(fileURLWithPath: path).standardizedFileURL.path)"
    }

    public static func decay(_ score: Double, from: Date, to: Date, halfLife: TimeInterval) -> Double {
        guard score > 0, score.isFinite else { return 0 }
        guard halfLife > 0 else { return score }
        let elapsed = max(0, to.timeIntervalSince(from))
        return score * pow(0.5, elapsed / halfLife)
    }

    public mutating func record(id: String,
                                query: String = "",
                                now: Date = Date(),
                                limits: UsageLimits = .default) {
        guard !id.isEmpty else { return }

        if limits.maxItems > 0 {
            let prev = items[id]
            let decayed = prev.map { Self.decay($0.decayedScore, from: $0.lastUsedAt, to: now, halfLife: limits.halfLifeSeconds) } ?? 0
            let nextScore = min(Self.maxStoredItemWeight, decayed + 1.0)
            items[id] = UsageItemRecord(
                count: (prev?.count ?? 0) + 1,
                decayedScore: nextScore,
                lastUsedAt: now
            )
            evictItemsIfNeeded(now: now, limits: limits)
        } else {
            items.removeAll()
        }

        let q = LauncherSearch.normalized(query)
        guard !q.isEmpty, limits.maxQueries > 0, limits.maxEntriesPerQuery > 0 else { return }

        let chars = Array(q)
        let maxPrefix = min(chars.count, max(0, limits.maxPrefixLength))
        var targets: [(key: String, increment: Double)] = []
        targets.reserveCapacity(maxPrefix + 1)

        if maxPrefix >= 1 {
            for len in 1...maxPrefix {
                let prefixKey = String(chars[0..<len])
                let inc = (len == chars.count) ? Self.exactQueryWeight : Self.prefixQueryWeight
                targets.append((prefixKey, inc))
            }
        }
        if chars.count > maxPrefix, chars.count <= limits.maxQueryLength {
            targets.append((q, Self.exactQueryWeight))
        }

        for target in targets {
            var bucket = queries[target.key] ?? [:]
            let prev = bucket[id]
            let decayed = prev.map { Self.decay($0.decayedScore, from: $0.lastUsedAt, to: now, halfLife: limits.halfLifeSeconds) } ?? 0
            let nextScore = min(Self.maxStoredQueryWeight, decayed + target.increment)
            bucket[id] = UsageQueryRecord(
                count: (prev?.count ?? 0) + 1,
                decayedScore: nextScore,
                lastUsedAt: now
            )
            if bucket.count > limits.maxEntriesPerQuery {
                evictQueryEntries(&bucket, now: now, limits: limits)
            }
            queries[target.key] = bucket
        }

        evictQueriesIfNeeded(now: now, limits: limits)
    }

    public func frecencyWeight(for id: String, now: Date = Date(), limits: UsageLimits = .default) -> Double {
        guard let rec = items[id] else { return 0 }
        return Self.decay(rec.decayedScore, from: rec.lastUsedAt, to: now, halfLife: limits.halfLifeSeconds)
    }

    public func frecencyBonus(for id: String, now: Date = Date(), limits: UsageLimits = .default) -> Int {
        Self.frecencyBonus(fromWeight: frecencyWeight(for: id, now: now, limits: limits))
    }

    public func queryWeight(for id: String,
                            normalizedQuery q: String,
                            now: Date = Date(),
                            limits: UsageLimits = .default) -> Double {
        guard !q.isEmpty, let rec = queries[q]?[id] else { return 0 }
        return Self.decay(rec.decayedScore, from: rec.lastUsedAt, to: now, halfLife: limits.halfLifeSeconds)
    }

    public func queryWeight(for id: String,
                            query: String,
                            now: Date = Date(),
                            limits: UsageLimits = .default) -> Double {
        queryWeight(for: id, normalizedQuery: LauncherSearch.normalized(query), now: now, limits: limits)
    }

    public func queryBonus(for id: String,
                           normalizedQuery q: String,
                           now: Date = Date(),
                           limits: UsageLimits = .default) -> Int {
        Self.queryBonus(fromWeight: queryWeight(for: id, normalizedQuery: q, now: now, limits: limits))
    }

    public func queryBonus(for id: String,
                           query: String,
                           now: Date = Date(),
                           limits: UsageLimits = .default) -> Int {
        queryBonus(for: id, normalizedQuery: LauncherSearch.normalized(query), now: now, limits: limits)
    }

    public func bonus(for id: String,
                      normalizedQuery q: String,
                      now: Date = Date(),
                      limits: UsageLimits = .default) -> Int {
        guard !isEmpty else { return 0 }
        let total = frecencyBonus(for: id, now: now, limits: limits)
            + queryBonus(for: id, normalizedQuery: q, now: now, limits: limits)
        return min(Self.maxTotalBonus, total)
    }

    public func bonus(for id: String,
                      query: String,
                      now: Date = Date(),
                      limits: UsageLimits = .default) -> Int {
        bonus(for: id, normalizedQuery: LauncherSearch.normalized(query), now: now, limits: limits)
    }

    /// Pre-binds the normalized query bucket and timestamp once per keystroke for hot-path scoring.
    public func scorer(forNormalizedQuery q: String,
                       now: Date = Date(),
                       limits: UsageLimits = .default) -> UsageQueryScorer {
        UsageQueryScorer(
            items: items,
            queryBucket: q.isEmpty ? nil : queries[q],
            now: now,
            halfLifeSeconds: limits.halfLifeSeconds
        )
    }

    fileprivate static func frecencyBonus(fromWeight w: Double) -> Int {
        guard w > 0 else { return 0 }
        return min(maxFrecencyBonus, Int((log2(1.0 + w) * 750.0).rounded()))
    }

    fileprivate static func queryBonus(fromWeight qw: Double) -> Int {
        guard qw > 0 else { return 0 }
        return min(maxQueryBonus, Int((Double(maxQueryBonus) * (1.0 - exp(-qw))).rounded()))
    }

    private mutating func evictItemsIfNeeded(now: Date, limits: UsageLimits) {
        let excess = items.count - limits.maxItems
        guard excess > 0 else { return }
        let ranked = items.map { key, rec in
            (
                key: key,
                weight: Self.decay(rec.decayedScore, from: rec.lastUsedAt, to: now, halfLife: limits.halfLifeSeconds),
                lastUsedAt: rec.lastUsedAt
            )
        }.sorted { a, b in
            if a.weight != b.weight { return a.weight < b.weight }
            if a.lastUsedAt != b.lastUsedAt { return a.lastUsedAt < b.lastUsedAt }
            return a.key < b.key
        }
        for entry in ranked.prefix(excess) {
            items.removeValue(forKey: entry.key)
        }
    }

    private func evictQueryEntries(_ bucket: inout [String: UsageQueryRecord], now: Date, limits: UsageLimits) {
        let excess = bucket.count - limits.maxEntriesPerQuery
        guard excess > 0 else { return }
        let ranked = bucket.map { key, rec in
            (
                key: key,
                weight: Self.decay(rec.decayedScore, from: rec.lastUsedAt, to: now, halfLife: limits.halfLifeSeconds),
                lastUsedAt: rec.lastUsedAt
            )
        }.sorted { a, b in
            if a.weight != b.weight { return a.weight < b.weight }
            if a.lastUsedAt != b.lastUsedAt { return a.lastUsedAt < b.lastUsedAt }
            return a.key < b.key
        }
        for entry in ranked.prefix(excess) {
            bucket.removeValue(forKey: entry.key)
        }
    }

    private mutating func evictQueriesIfNeeded(now: Date, limits: UsageLimits) {
        let excess = queries.count - limits.maxQueries
        guard excess > 0 else { return }
        let ranked = queries.map { qKey, bucket -> (key: String, maxWeight: Double, latestUsed: Date) in
            var maxWeight = 0.0
            var latestUsed = Date.distantPast
            for rec in bucket.values {
                let w = Self.decay(rec.decayedScore, from: rec.lastUsedAt, to: now, halfLife: limits.halfLifeSeconds)
                if w > maxWeight { maxWeight = w }
                if rec.lastUsedAt > latestUsed { latestUsed = rec.lastUsedAt }
            }
            return (qKey, maxWeight, latestUsed)
        }.sorted { a, b in
            if a.maxWeight != b.maxWeight { return a.maxWeight < b.maxWeight }
            if a.latestUsed != b.latestUsed { return a.latestUsed < b.latestUsed }
            return a.key < b.key
        }
        for entry in ranked.prefix(excess) {
            queries.removeValue(forKey: entry.key)
        }
    }
}

/// Pre-bound query scorer that avoids repeated query-bucket lookups and `URL` allocations on hot paths.
public struct UsageQueryScorer: Sendable {
    public let isEmpty: Bool
    private let items: [String: UsageItemRecord]
    private let queryBucket: [String: UsageQueryRecord]?
    private let now: Date
    private let halfLifeSeconds: TimeInterval

    fileprivate init(items: [String: UsageItemRecord],
                     queryBucket: [String: UsageQueryRecord]?,
                     now: Date,
                     halfLifeSeconds: TimeInterval) {
        self.items = items
        self.queryBucket = queryBucket
        self.now = now
        self.halfLifeSeconds = halfLifeSeconds
        self.isEmpty = items.isEmpty && (queryBucket?.isEmpty ?? true)
    }

    public func bonus(for id: String) -> Int {
        guard !isEmpty else { return 0 }
        var total = 0
        if let rec = items[id] {
            let w = UsageHistory.decay(rec.decayedScore, from: rec.lastUsedAt, to: now, halfLife: halfLifeSeconds)
            total += UsageHistory.frecencyBonus(fromWeight: w)
        }
        if let rec = queryBucket?[id] {
            let qw = UsageHistory.decay(rec.decayedScore, from: rec.lastUsedAt, to: now, halfLife: halfLifeSeconds)
            total += UsageHistory.queryBonus(fromWeight: qw)
        }
        return min(UsageHistory.maxTotalBonus, total)
    }

    public func fileBonus(forPath standardizedPath: String) -> Int {
        guard !isEmpty else { return 0 }
        return bonus(for: "file:\(standardizedPath)")
    }
}

/// Debounced, atomic JSON persistence for `UsageHistory` without blocking the main thread.
@MainActor
public final class UsageStore {
    public let url: URL
    public let limits: UsageLimits
    public private(set) var history: UsageHistory

    private let writeDelay: TimeInterval
    private let ioQueue = DispatchQueue(label: "com.qingshu.usage-store", qos: .utility)
    private var pendingSaveTask: Task<Void, Never>?
    private var dirty = false

    public init(url: URL, writeDelay: TimeInterval = 0.4, limits: UsageLimits = .default) {
        self.url = url
        self.writeDelay = max(0, writeDelay)
        self.limits = limits
        self.history = Self.load(from: url)
    }

    public func record(id: String, query: String = "", now: Date = Date()) {
        history.record(id: id, query: query, now: now, limits: limits)
        dirty = true
        scheduleSave()
    }

    public func clear() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        history.clear()
        dirty = false
        let snapshot = history
        let targetURL = url
        ioQueue.async {
            try? Self.writeAtomic(snapshot, to: targetURL)
        }
    }

    public func flush() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        if dirty {
            let snapshot = history
            let targetURL = url
            dirty = false
            ioQueue.sync {
                try? Self.writeAtomic(snapshot, to: targetURL)
            }
        } else {
            ioQueue.sync {}
        }
    }

    private func scheduleSave() {
        pendingSaveTask?.cancel()
        let delay = writeDelay
        pendingSaveTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self, self.dirty else { return }
            let snapshot = self.history
            let targetURL = self.url
            self.dirty = false
            self.pendingSaveTask = nil
            self.ioQueue.async {
                try? Self.writeAtomic(snapshot, to: targetURL)
            }
        }
    }

    nonisolated public static func load(from url: URL) -> UsageHistory {
        guard let data = try? Data(contentsOf: url) else { return UsageHistory() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard var decoded = try? decoder.decode(UsageHistory.self, from: data),
              decoded.version == 1 else {
            return UsageHistory()
        }
        decoded.items = decoded.items.filter { key, rec in
            !key.isEmpty && rec.count >= 0 && rec.decayedScore.isFinite && rec.decayedScore >= 0
        }
        var cleanQueries: [String: [String: UsageQueryRecord]] = [:]
        cleanQueries.reserveCapacity(decoded.queries.count)
        for (qKey, bucket) in decoded.queries where !qKey.isEmpty {
            let valid = bucket.filter { id, rec in
                !id.isEmpty && rec.count >= 0 && rec.decayedScore.isFinite && rec.decayedScore >= 0
            }
            if !valid.isEmpty {
                cleanQueries[qKey] = valid
            }
        }
        decoded.queries = cleanQueries
        return decoded
    }

    nonisolated public static func writeAtomic(_ history: UsageHistory, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(history)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
