import ApplicationServices
import CoreKit
import Foundation

/// Active session tap (not listen-only): Accessibility permission is required to
/// consume a matched key pair. Never prompts; no bindings means no tap.
@MainActor final class HotkeyHub {
    private var machine = HotkeyMachine()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var perform: (@MainActor (String, HoldPhase?) -> Void)?
    private var revision: UInt = 0
    var cancelHold: (() -> Void)?
    private var installedBindings = [String: Hotkey]()
    var isRunning: Bool { tap.map(CGEvent.tapIsEnabled) ?? false }

    func update(_ bindings: [String: Hotkey], perform: @escaping @MainActor (String, HoldPhase?) -> Void) {
        guard !bindings.isEmpty, AXIsProcessTrusted() else { stop(); return }
        self.perform = perform
        if installedBindings == bindings, isRunning { return }
        revision &+= 1; cancelHold?()
        installedBindings = bindings
        machine.configure(bindings, holdCommands: ["window.wheel"])
        if let tap {
            if !CGEvent.tapIsEnabled(tap: tap) { machine.resetInput(); CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                    options: .defaultTap, eventsOfInterest: mask, callback: hotkeyCallback,
                    userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { CFMachPortInvalidate(tap); return }
        self.tap = tap; self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        revision &+= 1
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        cancelHold?(); installedBindings = [:]
        source = nil; tap = nil; perform = nil; machine = HotkeyMachine()
    }

    isolated deinit { if let tap { CFMachPortInvalidate(tap) } }

    fileprivate func inspect(_ type: CGEventType, input: HotkeyInput, at time: Double) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            revision &+= 1; let generation = revision
            DispatchQueue.main.async { [weak self] in if self?.revision == generation { self?.cancelHold?() } }
            machine.resetInput()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        let decision = machine.process(input, at: time)
        if let command = decision.command {
            // Never run UI or app discovery in the tap callback.
            let generation = revision
            DispatchQueue.main.async { [weak self] in
                guard let self, self.revision == generation else { return }
                self.perform?(command, decision.hold)
            }
        }
        return decision.swallow
    }
}

// Translate borrowed Quartz data to a value before entering actor isolation.
private func decode(_ type: CGEventType, _ event: CGEvent) -> HotkeyInput {
        let input: HotkeyInput
        switch type {
        case .keyDown, .keyUp, .flagsChanged:
            let key = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            if type == .keyUp { input = .keyUp(key) }
            else {
                let flags = event.flags
                var held = Set<Modifier>()
                if flags.contains(.maskCommand) { held.insert(.command) }
                if flags.contains(.maskAlternate) { held.insert(.option) }
                if flags.contains(.maskControl) { held.insert(.control) }
                if flags.contains(.maskShift) { held.insert(.shift) }
                if type == .keyDown {
                    input = .keyDown(key, held, repeatKey: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
                } else {
                    let changed: Modifier? = switch key {
                    case 54, 55: .command
                    case 56, 60: .shift
                    case 58, 61: .option
                    case 59, 62: .control
                    default: nil
                    }
                    input = .flags(key: key, changed: changed, held: held)
                }
            }
        default: input = .interrupt
        }
        return input
}

private func hotkeyCallback(_: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                            _ context: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let context else { return .passUnretained(event) }
    let hub = Unmanaged<HotkeyHub>.fromOpaque(context).takeUnretainedValue()
    // The tap source is installed exclusively on the main run loop.
    let input = decode(type, event), time = Double(event.timestamp) / 1_000_000_000
    let swallow = MainActor.assumeIsolated { hub.inspect(type, input: input, at: time) }
    return swallow ? nil : .passUnretained(event)
}
