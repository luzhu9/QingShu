import Foundation

public struct CommandDescriptor {
    public let id: String, title: String
    public init(_ id: String, _ title: String) { self.id = id; self.title = title }
}
public enum PermissionKind { case globalHotkeys, accessibility, screenCapture }
public struct ModuleDescriptor {
    public let id: String, title: String
    public let permissions: [PermissionKind], commands: [CommandDescriptor]
    public let settingsCommand: String?
    public init(id: String, title: String, permissions: [PermissionKind], commands: [CommandDescriptor], settingsCommand: String? = nil) {
        self.id = id; self.title = title; self.permissions = permissions; self.commands = commands; self.settingsCommand = settingsCommand
    }
}
@MainActor public protocol FeatureModule: AnyObject {
    func perform(_ command: String)
    func stop()
}
@MainActor public final class ModuleRegistry {
    private struct Entry { let descriptor: ModuleDescriptor; let make: @MainActor () -> any FeatureModule }
    private var entries = [String: Entry](), instances = [String: any FeatureModule]()
    private var configuration = Configuration()
    public init() {}
    public func register(_ descriptor: ModuleDescriptor, make: @escaping @MainActor () -> any FeatureModule) {
        precondition(entries[descriptor.id] == nil)
        let allIDs = (entries.values.flatMap { $0.descriptor.commands } + descriptor.commands).map(\.id)
        precondition(Set(allIDs).count == allIDs.count, "命令 ID 必须唯一")
        entries[descriptor.id] = Entry(descriptor: descriptor, make: make)
    }
    public func apply(_ config: Configuration) {
        configuration = config
        for id in Array(instances.keys) where !isEnabled(id) { instances.removeValue(forKey: id)?.stop() }
    }
    public func isEnabled(_ id: String) -> Bool { entries[id] != nil && configuration.enabled[id] != false }
    public var commands: [CommandDescriptor] {
        entries.values.filter { isEnabled($0.descriptor.id) }.flatMap { $0.descriptor.commands }.sorted { $0.id < $1.id }
    }
    @discardableResult public func run(_ command: String) -> Bool {
        guard let entry = entries.values.first(where: { $0.descriptor.commands.contains { $0.id == command } }), isEnabled(entry.descriptor.id) else { return false }
        let id = entry.descriptor.id
        let module = instances[id] ?? entry.make(); instances[id] = module
        module.perform(command); return true
    }
}
