public enum Modifier: String, Codable, CaseIterable, Hashable, Sendable {
    case command, option, control, shift
}

public enum Hotkey: Codable, Hashable, Sendable {
    case chord(key: UInt16, modifiers: Set<Modifier>)
    case doubleTap(Modifier)
}

/// Hardware codes only. No typed strings, app names or event history.
public enum HotkeyInput: Sendable {
    case keyDown(UInt16, Set<Modifier>, repeatKey: Bool)
    case keyUp(UInt16)
    case flags(key: UInt16, changed: Modifier?, held: Set<Modifier>)
    case interrupt // Mouse button, unsupported modifier, or other mixed gesture.
}

public enum HoldPhase: Sendable { case began, ended, cancelled }

public struct HotkeyDecision: Equatable, Sendable {
    public var swallow: Bool = false
    public var command: String? = nil
    public var hold: HoldPhase? = nil
}

/// Pure recognizer. `time` is monotonic seconds. Both taps must be short and clean;
/// dispatch on the second *release*, so holding Option for a chord is never a double tap.
public struct HotkeyMachine {
    private var lookup: [Hotkey: String] = [:]
    private var holdCommands = Set<String>()
    private var holding: (key: UInt16, modifier: Modifier, command: String)?
    private var swallowed = Set<UInt16>()
    private var keysDown = Set<UInt16>()
    private var press: (key: UInt16, modifier: Modifier, at: Double)?
    private var first: (modifier: Modifier, at: Double)?
    private let interval = 0.32

    public init(bindings: [String: Hotkey] = [:]) { configure(bindings) }

    public mutating func configure(_ bindings: [String: Hotkey], holdCommands: Set<String> = []) {
        self.holdCommands = holdCommands; holding = nil
        // Conflicting keys are inert, even if a caller bypasses config validation.
        lookup.removeAll(keepingCapacity: true)
        var seen = Set<Hotkey>()
        for (command, key) in bindings {
            if seen.insert(key).inserted { lookup[key] = command }
            else { lookup[key] = nil }
        }
        cancelTaps() // preserve ownership of any key already swallowed until release
    }

    public mutating func resetInput() {
        holding = nil; swallowed.removeAll(); keysDown.removeAll(); cancelTaps()
    }

    private mutating func cancelTaps() { press = nil; first = nil }

    public mutating func process(_ event: HotkeyInput, at time: Double) -> HotkeyDecision {
        if let active = holding {
            holding = nil; cancelTaps()
            if case let .flags(key, changed, held) = event, key == active.key, changed == active.modifier, held.isEmpty {
                return .init(command: active.command, hold: .ended)
            }
            if case let .keyDown(key, _, _) = event {
                keysDown.insert(key)
                if key == 53 { swallowed.insert(key); return .init(swallow: true, command: active.command, hold: .cancelled) }
            }
            return .init(command: active.command, hold: .cancelled)
        }
        switch event {
        case .interrupt:
            cancelTaps()
        case let .keyDown(key, mods, repeating):
            cancelTaps()
            let fresh = keysDown.insert(key).inserted
            if swallowed.contains(key) { return .init(swallow: true) }
            if fresh && !repeating && !mods.isEmpty,
               let command = lookup[.chord(key: key, modifiers: mods)] {
                swallowed.insert(key)
                return .init(swallow: true, command: command)
            }
        case let .keyUp(key):
            cancelTaps(); keysDown.remove(key)
            return .init(swallow: swallowed.remove(key) != nil)
        case let .flags(key, changed, held):
            guard let mod = changed, keysDown.isEmpty, let command = lookup[.doubleTap(mod)] else {
                cancelTaps(); break
            }
            if let press {
                guard held.isEmpty, press.key == key, press.modifier == mod,
                      time >= press.at, time - press.at <= interval else {
                    cancelTaps(); break
                }
                self.press = nil
                if let first, first.modifier == mod, press.at >= first.at, press.at - first.at <= interval {
                    self.first = nil
                    return .init(command: command)
                }
                first = (mod, time)
            } else if held == [mod] {
                if holdCommands.contains(command), let first, first.modifier == mod, time >= first.at, time - first.at <= interval {
                    cancelTaps(); holding = (key, mod, command)
                    return .init(command: command, hold: .began)
                }
                press = (key, mod, time)
            } else { cancelTaps() }
        }
        return .init()
    }
}
