import CoreKit
import Foundation

@MainActor final class Probe: FeatureModule {
    var ran = 0, stops = 0
    func perform(_ command: String) { ran += 1 }
    func stop() { stops += 1 }
}
@MainActor func checkRegistry() {
    let probe = Probe(), registry = ModuleRegistry()
    var created = 0, config = Configuration()
    registry.register(ModuleDescriptor(id: "a", title: "模块", permissions: [], commands: [.init("a.go", "执行")])) { created += 1; return probe }
    precondition(registry.commands.count == 1 && created == 0)
    precondition(registry.run("a.go") && registry.run("a.go")); precondition(created == 1 && probe.ran == 2)
    config.enabled["a"] = false; registry.apply(config)
    precondition(registry.commands.isEmpty && !registry.run("a.go") && probe.stops == 1)
    config.enabled["a"] = true; registry.apply(config); precondition(created == 1)
    precondition(registry.run("a.go") && created == 2)
}
func checkConfig() throws {
    let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/check-fixtures/\(UUID().uuidString)")
    let store = ConfigStore(url: base.appendingPathComponent("config.json"))
    let initial = try store.load(); precondition(initial.bindings.isEmpty)
    var c = initial; c.bindings["a"] = .doubleTap(.option); c.enabled["launcher"] = false
    c.launcherMode = .expanded; c.appearance = .dark; c.dismissOnBlur = false; c.includeSystemSettings = false
    c.fileSearchFolders = ["/tmp/work"]; c.fileSearchShowHidden = true
    c.gatewayEndpoint = "http://127.0.0.1:8000/v1/chat/completions"; c.gatewayModel = "fixture"; c.bindings["capture.copy"] = .doubleTap(.control)
    try store.save(c); let copy = try store.load(); precondition(copy == c)
    // Legacy v0.1 JSON without new UI/file-search keys still decodes cleanly with defaults.
    let legacy = Data("{\"version\":1,\"enabled\":{},\"bindings\":{}}".utf8)
    try legacy.write(to: store.url)
    let migrated = try store.load()
    precondition(migrated.launcherMode == .compact && migrated.appearance == .system && migrated.includeSystemSettings && migrated.fileSearchFolders.isEmpty && !migrated.fileSearchShowHidden && migrated.windowGap == 0 && migrated.windowCycle)
    try store.save(c)
    c.bindings["b"] = .doubleTap(.option)
    do { try store.save(c); fatalError("duplicate accepted") } catch ConfigError.duplicate { }
    let previous = try store.load(); precondition(previous == copy)
    try Data("{}".utf8).write(to: store.url)
    do { _ = try store.load(); fatalError("invalid JSON schema accepted") } catch is DecodingError { }
}
checkRegistry(); try checkConfig(); testHotkeys(); testSearch(); testWindowLoop(); testUsageRanking(); testCalculator()
print("PASS: registry lifecycle, JSON persistence/validation, hotkeys, search, usage ranking, calculator")
