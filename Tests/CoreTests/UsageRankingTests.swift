import Foundation
import CoreKit

@MainActor
func testUsageRanking() {
    let baseTime = Date(timeIntervalSince1970: 1_700_000_000)

    // 1. Frecency accumulation, monotonicity, and cap
    var history = UsageHistory()
    precondition(history.isEmpty)
    precondition(history.frecencyBonus(for: "app:/Applications/Safari.app", now: baseTime) == 0)

    history.record(id: "app:/Applications/Safari.app", now: baseTime)
    let oneLaunchBonus = history.frecencyBonus(for: "app:/Applications/Safari.app", now: baseTime)
    precondition(oneLaunchBonus > 0 && oneLaunchBonus <= UsageHistory.maxFrecencyBonus)

    history.record(id: "app:/Applications/Safari.app", now: baseTime)
    let twoLaunchBonus = history.frecencyBonus(for: "app:/Applications/Safari.app", now: baseTime)
    precondition(twoLaunchBonus > oneLaunchBonus)

    for _ in 0..<40 {
        history.record(id: "app:/Applications/Safari.app", now: baseTime)
    }
    precondition(history.frecencyBonus(for: "app:/Applications/Safari.app", now: baseTime) == UsageHistory.maxFrecencyBonus)

    // 2. Exponential 14-day half-life decay & clock skew guard
    var decayHistory = UsageHistory()
    decayHistory.record(id: "app:/Applications/Notes.app", now: baseTime)
    let w0 = decayHistory.frecencyWeight(for: "app:/Applications/Notes.app", now: baseTime)
    let w14 = decayHistory.frecencyWeight(for: "app:/Applications/Notes.app", now: baseTime.addingTimeInterval(14 * 86_400))
    let w28 = decayHistory.frecencyWeight(for: "app:/Applications/Notes.app", now: baseTime.addingTimeInterval(28 * 86_400))
    precondition(abs(w0 - 1.0) < 1e-9)
    precondition(abs(w14 - 0.5) < 1e-6)
    precondition(abs(w28 - 0.25) < 1e-6)

    let bonus0 = decayHistory.frecencyBonus(for: "app:/Applications/Notes.app", now: baseTime)
    let bonus14 = decayHistory.frecencyBonus(for: "app:/Applications/Notes.app", now: baseTime.addingTimeInterval(14 * 86_400))
    precondition(bonus14 < bonus0 && bonus14 > 0)

    // Backward clock skew stays bounded and finite
    let wBack = decayHistory.frecencyWeight(for: "app:/Applications/Notes.app", now: baseTime.addingTimeInterval(-3_600))
    precondition(wBack.isFinite && abs(wBack - 1.0) < 1e-9)

    // Stale burst + 1 recent open must not outweigh recent heavy usage
    var staleVsFresh = UsageHistory()
    let seventyDaysAgo = baseTime.addingTimeInterval(-70 * 86_400)
    for _ in 0..<20 {
        staleVsFresh.record(id: "app:/Applications/OldBurst.app", now: seventyDaysAgo)
        staleVsFresh.record(id: "app:/Applications/FreshHeavy.app", now: baseTime)
    }
    staleVsFresh.record(id: "app:/Applications/OldBurst.app", now: baseTime)
    precondition(staleVsFresh.frecencyWeight(for: "app:/Applications/FreshHeavy.app", now: baseTime)
        > staleVsFresh.frecencyWeight(for: "app:/Applications/OldBurst.app", now: baseTime))

    // 3. Query-to-selection learning across full query and shorter prefixes
    var qHistory = UsageHistory()
    let safariID = "app:/Applications/Safari.app"
    qHistory.record(id: safariID, query: "  ＳＡＦ  ", now: baseTime)
    precondition(qHistory.queryWeight(for: safariID, query: "saf", now: baseTime) > 0)
    precondition(qHistory.queryWeight(for: safariID, query: "sa", now: baseTime) > 0)
    precondition(qHistory.queryWeight(for: safariID, query: "s", now: baseTime) > 0)
    precondition(qHistory.queryWeight(for: safariID, query: "sar", now: baseTime) == 0)
    precondition(qHistory.queryBonus(for: safariID, query: "saf", now: baseTime)
        > qHistory.queryBonus(for: safariID, query: "sa", now: baseTime))

    // 4. Tier invariants with LauncherSearch.score
    var tierHistory = UsageHistory()
    for _ in 0..<50 {
        tierHistory.record(id: "app:/HeavyAbbrev.app", query: "vsc", now: baseTime)
        tierHistory.record(id: "app:/HeavyTypo.app", query: "weixim", now: baseTime)
        tierHistory.record(id: "app:/HeavySub.app", query: "saf", now: baseTime)
        tierHistory.record(id: "app:/HeavyPref.app", query: "saf", now: baseTime)
        tierHistory.record(id: "app:/HeavyUnlearnedPref.app", query: "other", now: baseTime)
    }
    tierHistory.record(id: "app:/SafariTech.app", query: "saf", now: baseTime)
    tierHistory.record(id: "app:/MySafariSub.app", query: "saf", now: baseTime)

    // Abbreviation ("vsc" -> "Visual Studio Code") cannot beat substring ("my vsc tool")
    let abbrevBase = LauncherSearch.score(query: "vsc", in: "visual studio code")!
    let subBase = LauncherSearch.score(query: "vsc", in: "my vsc tool")!
    precondition(abbrevBase + UsageHistory.maxTotalBonus < subBase)

    // One-edit typo ("weixim" -> "weixin") cannot beat substring ("my weixim note")
    let typoBase = LauncherSearch.score(query: "weixim", in: "weixin")!
    let typoSubBase = LauncherSearch.score(query: "weixim", in: "my weixim note")!
    precondition(typoBase + UsageHistory.maxTotalBonus < typoSubBase)

    // Substring cannot beat prefix; prefix cannot beat exact
    let maxSubScore = LauncherSearch.score(query: "saf", in: "saf")?.advanced(by: 0) ?? 0
    let prefixBase = LauncherSearch.score(query: "saf", in: "safari")!
    let subSafari = LauncherSearch.score(query: "saf", in: "my safari")!
    precondition(maxSubScore == 100_000)
    precondition(prefixBase + UsageHistory.maxTotalBonus < maxSubScore)
    precondition(subSafari + UsageHistory.maxTotalBonus < prefixBase)

    // Within prefix tier, 1-time learned item beats shorter unlearned item with max frecency (exact & prefix queries)
    let learnedPrefScore = LauncherSearch.score(query: "sa", in: "safari technology preview")!
        + tierHistory.bonus(for: "app:/SafariTech.app", query: "sa", now: baseTime)
    let unlearnedPrefScore = LauncherSearch.score(query: "sa", in: "saba")!
        + tierHistory.bonus(for: "app:/HeavyUnlearnedPref.app", query: "sa", now: baseTime)
    precondition(learnedPrefScore > unlearnedPrefScore)

    let learnedExactPrefScore = LauncherSearch.score(query: "saf", in: "safari technology preview")!
        + tierHistory.bonus(for: "app:/SafariTech.app", query: "saf", now: baseTime)
    let unlearnedExactPrefScore = LauncherSearch.score(query: "saf", in: "safe")!
        + tierHistory.bonus(for: "app:/HeavyUnlearnedPref.app", query: "saf", now: baseTime)
    precondition(learnedExactPrefScore > unlearnedExactPrefScore)

    // Within substring tier, 1-time learned item beats earlier substring with max frecency
    let learnedSubScore = LauncherSearch.score(query: "sa", in: "my app safari")!
        + tierHistory.bonus(for: "app:/MySafariSub.app", query: "sa", now: baseTime)
    let unlearnedSubScore = LauncherSearch.score(query: "sa", in: "xsafari")!
        + tierHistory.bonus(for: "app:/HeavyUnlearnedPref.app", query: "sa", now: baseTime)
    precondition(learnedSubScore > unlearnedSubScore)

    // 5. File search integration & identity standardization
    precondition(UsageHistory.fileIdentity(for: "/tmp/../tmp/report.xlsx") == "file:/tmp/report.xlsx")
    var fileHistory = UsageHistory()
    let learnedFile = "/Users/demo/Docs/销售月报汇总.xlsx"
    let unlearnedFile = "/Users/demo/Docs/销售月报.xlsx"
    fileHistory.record(id: UsageHistory.fileIdentity(for: learnedFile), query: "月报", now: baseTime)

    let learnedFileScore = FileSearchMatcher.score(
        query: "月报", tokens: ["月报"], filename: "销售月报汇总.xlsx", keys: [], isDirectory: false, modifiedAt: baseTime, now: baseTime
    )! + fileHistory.bonus(for: UsageHistory.fileIdentity(for: learnedFile), query: "月报", now: baseTime)
    let unlearnedFileScore = FileSearchMatcher.score(
        query: "月报", tokens: ["月报"], filename: "销售月报.xlsx", keys: [], isDirectory: false, modifiedAt: baseTime, now: baseTime
    )! + fileHistory.bonus(for: UsageHistory.fileIdentity(for: unlearnedFile), query: "月报", now: baseTime)
    precondition(learnedFileScore > unlearnedFileScore)

    let exactFileScore = FileSearchMatcher.score(
        query: "月报.xlsx", tokens: ["月报", "xlsx"], filename: "月报.xlsx", keys: [], isDirectory: false, modifiedAt: baseTime, now: baseTime
    )!
    let boostedSubFileScore = FileSearchMatcher.score(
        query: "月报.xlsx", tokens: ["月报", "xlsx"], filename: "2026月报.xlsx.bak", keys: [], isDirectory: false, modifiedAt: baseTime, now: baseTime
    )! + UsageHistory.maxTotalBonus
    precondition(exactFileScore > boostedSubFileScore)

    // Hot-path scorer equivalence & empty fast-path
    let emptyScorer = UsageHistory().scorer(forNormalizedQuery: "月报", now: baseTime)
    precondition(emptyScorer.isEmpty)
    precondition(emptyScorer.fileBonus(forPath: learnedFile) == 0)
    precondition(emptyScorer.bonus(for: "app:/Safari.app") == 0)

    let activeScorer = fileHistory.scorer(forNormalizedQuery: "月报", now: baseTime)
    precondition(!activeScorer.isEmpty)
    precondition(activeScorer.fileBonus(forPath: learnedFile)
        == fileHistory.bonus(for: UsageHistory.fileIdentity(for: learnedFile), query: "月报", now: baseTime))
    precondition(activeScorer.fileBonus(forPath: "/Users/demo/Docs/missing.xlsx") == 0)

    // 6. Eviction caps (maxItems, maxEntriesPerQuery, maxQueries)
    let tightLimits = UsageLimits(halfLifeSeconds: 14 * 86_400, maxItems: 3, maxQueries: 3, maxEntriesPerQuery: 2)
    var capped = UsageHistory()
    capped.record(id: "item1", query: "q", now: baseTime, limits: tightLimits)
    capped.record(id: "item2", query: "q", now: baseTime.addingTimeInterval(1), limits: tightLimits)
    capped.record(id: "item3", query: "q", now: baseTime.addingTimeInterval(2), limits: tightLimits)
    capped.record(id: "item4", query: "q", now: baseTime.addingTimeInterval(3), limits: tightLimits)
    capped.record(id: "item4", query: "q", now: baseTime.addingTimeInterval(4), limits: tightLimits)
    precondition(capped.itemCount == 3)
    precondition(capped.items["item1"] == nil && capped.items["item4"] != nil)
    precondition(capped.queries["q"]?.count == 2)
    precondition(capped.queries["q"]?["item4"] != nil && capped.queries["q"]?["item3"] != nil)

    var queryCapped = UsageHistory()
    for i in 1...5 {
        queryCapped.record(id: "a\(i)", query: "k\(i)", now: baseTime.addingTimeInterval(Double(i)), limits: tightLimits)
    }
    precondition(queryCapped.queries.count <= 3)

    // 7. Persistence, flush, clear, and corrupted-file recovery
    let fixtureDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent(".build/check-fixtures/\(UUID().uuidString)")
    let usageURL = fixtureDir.appendingPathComponent("usage.json")

    let store = UsageStore(url: usageURL, writeDelay: 0.05)
    precondition(store.history.isEmpty)
    store.record(id: "app:/Applications/Safari.app", query: "saf", now: baseTime)
    store.flush()
    precondition(FileManager.default.fileExists(atPath: usageURL.path))

    let reloaded = UsageStore(url: usageURL)
    precondition(reloaded.history == store.history)

    reloaded.clear()
    reloaded.flush()
    precondition(reloaded.history.isEmpty)
    let afterClear = UsageStore(url: usageURL)
    precondition(afterClear.history.isEmpty)

    for corrupt in ["{bad", "", "[]", "{\"version\":99,\"items\":{},\"queries\":{}}"] {
        try! Data(corrupt.utf8).write(to: usageURL)
        let recovered = UsageStore(url: usageURL)
        precondition(recovered.history.isEmpty)
    }
}
