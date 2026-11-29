import Foundation

public enum LauncherWindowMode: String, Codable, Equatable, CaseIterable, Sendable {
    case compact
    case expanded
}

public enum AppearancePreference: String, Codable, Equatable, CaseIterable, Sendable {
    case system
    case dark
    case light
}

public struct Configuration: Codable, Equatable {
    public var version = 1
    public var enabled: [String: Bool] = [:]
    public var bindings: [String: Hotkey] = [:]
    public var launcherMode: LauncherWindowMode = .compact
    public var appearance: AppearancePreference = .system
    public var dismissOnBlur: Bool = true
    public var includeSystemSettings: Bool = true
    public var includeSystemCommands: Bool = true
    public var gatewayEndpoint = ""
    public var gatewayModel = ""
    public var fileSearchFolders: [String] = []
    public var fileSearchShowHidden: Bool = false

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case gatewayEndpoint, gatewayModel
        case version, enabled, bindings, launcherMode, appearance, dismissOnBlur, includeSystemSettings, includeSystemCommands, fileSearchFolders, fileSearchShowHidden
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        enabled = try c.decode([String: Bool].self, forKey: .enabled)
        bindings = try c.decode([String: Hotkey].self, forKey: .bindings)
        launcherMode = try c.decodeIfPresent(LauncherWindowMode.self, forKey: .launcherMode) ?? .compact
        appearance = try c.decodeIfPresent(AppearancePreference.self, forKey: .appearance) ?? .system
        dismissOnBlur = try c.decodeIfPresent(Bool.self, forKey: .dismissOnBlur) ?? true
        includeSystemSettings = try c.decodeIfPresent(Bool.self, forKey: .includeSystemSettings) ?? true
        includeSystemCommands = try c.decodeIfPresent(Bool.self, forKey: .includeSystemCommands) ?? true
        gatewayEndpoint = try c.decodeIfPresent(String.self, forKey: .gatewayEndpoint) ?? ""
        gatewayModel = try c.decodeIfPresent(String.self, forKey: .gatewayModel) ?? ""
        fileSearchFolders = try c.decodeIfPresent([String].self, forKey: .fileSearchFolders) ?? []
        fileSearchShowHidden = try c.decodeIfPresent(Bool.self, forKey: .fileSearchShowHidden) ?? false
    }

    public func validate() throws {
        guard version == 1 else { throw ConfigError.version }
        guard Set(bindings.values).count == bindings.count else { throw ConfigError.duplicate }
        for binding in bindings.values {
            if case let .chord(key, mods) = binding, key > 127 || mods.isEmpty { throw ConfigError.invalid }
        }
    }
}

public enum ConfigError: LocalizedError {
    case version, duplicate, invalid
    public var errorDescription: String? {
        switch self {
        case .version: "不支持这个配置文件版本。"
        case .duplicate: "这个快捷键已分配给其他命令。"
        case .invalid: "组合键需要有效的按键和修饰键。"
        }
    }
}

public struct ConfigStore {
    public let url: URL
    public init(url: URL) { self.url = url }
    public func load() throws -> Configuration {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileReadNoSuchFileError { return Configuration() }
        let config = try JSONDecoder().decode(Configuration.self, from: data)
        try config.validate()
        return config
    }
    public func save(_ config: Configuration) throws {
        try config.validate()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
