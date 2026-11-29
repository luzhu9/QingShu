import Foundation
import CoreKit

func testSearch() {
    func score(_ q: String, _ name: String) -> Int {
        LauncherSearch.score(query: LauncherSearch.normalized(q), in: LauncherSearch.normalized(name)) ?? -1
    }
    precondition(score("  ＳＡＦＡＲＩ  ", "Safari") == 100_000)
    precondition(score("resume", "Résumé") == 100_000)
    precondition(score("设置", "打开设置") >= 0)
    let exact = score("saf", "saf"), prefix = score("saf", "safari")
    let substring = score("saf", "my safari"), fuzzy = score("saf", "system affinity")
    precondition(exact > prefix && prefix > substring && substring > fuzzy && fuzzy >= 0)
    precondition(score("vsc", "Visual Studio Code") >= 0)
    precondition(score("vxq", "Visual Studio Code") == -1)
    precondition(score(" ", "访达") == 0)
    let wechat = LauncherSearch.keys(for: ["微信", "WeChat"])
    precondition(wechat.contains("weixin") && wechat.contains("wx"))
    for q in ["weixim", "wiexin", "weixiin", "weixn", "WX", "微信"] {
        precondition(wechat.contains { score(q, $0) >= 0 }, q)
    }
    precondition(score("yac", "YAB") >= 0 && score("yac", "YAC") > score("yac", "YAB"))
    precondition(score("yc", "YAB") == -1 && score("xyc", "YAB") == -1)
    precondition(score("qqqqq", "Weixin") == -1)

    // FileSearchMatcher checks
    precondition(!FileSearchMatcher.shouldQuery(""))
    precondition(!FileSearchMatcher.shouldQuery("q"))
    precondition(FileSearchMatcher.shouldQuery("11"))
    precondition(FileSearchMatcher.shouldQuery("表"))

    precondition(FileSearchMatcher.tokens(for: "11.12") == ["11", "12"])
    precondition(FileSearchMatcher.tokens(for: "月报 xlsx") == ["月报", "xlsx"])

    let pred = FileSearchMatcher.spotlightPredicate(for: "11.12")!
    precondition(pred.contains("*11*") && pred.contains("*12*") && pred.contains("com.apple.application-bundle"))
    let escaped = FileSearchMatcher.spotlightPredicate(for: "a'b*c")!
    precondition(escaped.contains("a\\'b\\*c"))

    let home = "/Users/demo"
    precondition(FileSearchMatcher.shouldIgnore(path: "/Users/demo/Downloads/~$月报.xlsx", homePath: home, showHidden: false))
    precondition(FileSearchMatcher.shouldIgnore(path: "/Users/demo/Library/Caches/a.xlsx", homePath: home, showHidden: false))
    precondition(FileSearchMatcher.shouldIgnore(path: "/Users/demo/proj/node_modules/a.json", homePath: home, showHidden: false))
    precondition(FileSearchMatcher.shouldIgnore(path: "/Users/demo/.secret/a.xlsx", homePath: home, showHidden: false))
    precondition(!FileSearchMatcher.shouldIgnore(path: "/Users/demo/.secret/a.xlsx", homePath: home, showHidden: true))
    precondition(!FileSearchMatcher.shouldIgnore(path: "/Users/demo/Downloads/油罐解库需求11.12.xlsx", homePath: home, showHidden: false))

    precondition(FileSearchMatcher.abbreviatedParent(of: "/Users/demo/Downloads/油罐解库需求11.12.xlsx", homePath: home) == "~/Downloads")
    precondition(FileSearchMatcher.abbreviatedParent(of: "/Users/demo/a.txt", homePath: home) == "~")

    let now = Date()
    let s1 = FileSearchMatcher.score(
        query: "11.12",
        tokens: FileSearchMatcher.tokens(for: "11.12"),
        filename: "油罐解库需求11.12.xlsx",
        keys: LauncherSearch.keys(for: ["油罐解库需求11.12"]),
        isDirectory: false,
        modifiedAt: now,
        now: now
    )
    let s2 = FileSearchMatcher.score(
        query: "11.12",
        tokens: FileSearchMatcher.tokens(for: "11.12"),
        filename: "2026-11-12",
        keys: [],
        isDirectory: true,
        modifiedAt: now,
        now: now
    )
    precondition(s1 != nil && s2 != nil && s1! > s2!, "11.12 should rank direct substring above tokenized date")

    let pinyinKeys = LauncherSearch.keys(for: ["油罐解库需求11.12"])
    let sPinyin = FileSearchMatcher.score(
        query: "ygjk",
        tokens: ["ygjk"],
        filename: "油罐解库需求11.12.xlsx",
        keys: pinyinKeys,
        isDirectory: false,
        modifiedAt: now,
        now: now
    )
    precondition(sPinyin != nil, "pinyin initials should match Chinese Excel file")

    let sMultiPinyin = FileSearchMatcher.score(
        query: "ygjk xlsx",
        tokens: ["ygjk", "xlsx"],
        filename: "油罐解库需求11.12.xlsx",
        keys: pinyinKeys,
        isDirectory: false,
        modifiedAt: now,
        now: now
    )
    precondition(sMultiPinyin != nil, "pinyin + extension multi-token should match")

    // Scattered subsequence noise must NOT match files
    let noisy = FileSearchMatcher.score(
        query: "xlsx",
        tokens: ["xlsx"],
        filename: "x_alpha_l_beta_s_gamma_x.txt",
        keys: [],
        isDirectory: false,
        modifiedAt: now,
        now: now
    )
    precondition(noisy == nil, "scattered subsequence should not match files")

    // Recency ranking: newer file wins over older file of same name
    let recent = FileSearchMatcher.score(query: "月报", tokens: ["月报"], filename: "销售月报.xlsx", keys: [], isDirectory: false, modifiedAt: now, now: now)!
    let older = FileSearchMatcher.score(query: "月报", tokens: ["月报"], filename: "销售月报.xlsx", keys: [], isDirectory: false, modifiedAt: now.addingTimeInterval(-400 * 86_400), now: now)!
    precondition(recent > older)
}
