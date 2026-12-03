import ApplicationServices
import Carbon.HIToolbox
import CoreKit
import Foundation

/// Two paths, so most shortcuts need no permission at all:
/// - Chords (⌥Space…) are registered with the system hotkey API: no permission, no keyboard visibility.
/// - Modifier double taps / holds need an active session tap, which requires Accessibility.
/// Never prompts; no bindings means nothing is installed.
@MainActor final class HotkeyHub {
    private var machine = HotkeyMachine()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var perform: (@MainActor (String, HoldPhase?) -> Void)?
    private var revision: UInt = 0
    var cancelHold: (() -> Void)?
    private var installedBindings = [String: Hotkey]()
    // System-registered chords.
    private var chordRefs = [EventHotKeyRef]()
    private var chordCommands = [UInt32: String]()
    private var installedChords = [String: Hotkey]()
    private var handler: EventHandlerRef?
    /// Commands whose chord another app already owns.
    private(set) var conflictingChords = [String]()
    /// True when some binding is a modifier gesture that only the tap can see.
    private(set) var needsTap = false
    var isTapRunning: Bool { tap.map(CGEvent.tapIsEnabled) ?? false }
    /// Every requested binding is live.
    var isRunning: Bool { !needsTap || isTapRunning }

    func update(_ bindings: [String: Hotkey], perform: @escaping @MainActor (String, HoldPhase?) -> Void) {
        self.perform = perform
        let chords = bindings.filter { if case .chord = $0.value { true } else { false } }
        let gestures = bindings.filter { if case .chord = $0.value { false } else { true } }
        // Retry conflicts on each sync, so freeing the key in another app takes effect without a restart.
        if chords != installedChords || !conflictingChords.isEmpty { registerChords(chords) }
        needsTap = !gestures.isEmpty
        guard needsTap, AXIsProcessTrusted() else { stopTap(); return }
        installTap(gestures)
    }

    private func registerChords(_ chords: [String: Hotkey]) {
        unregisterChords()
        installedChords = chords
        guard !chords.isEmpty else { return }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), chordCallback, 1, &spec,
                                Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        var next: UInt32 = 1
        for (command, hotkey) in chords.sorted(by: { $0.key < $1.key }) {
            guard case let .chord(key, mods) = hotkey else { continue }
            var flags: UInt32 = 0
            if mods.contains(.command) { flags |= UInt32(cmdKey) }
            if mods.contains(.option) { flags |= UInt32(optionKey) }
            if mods.contains(.control) { flags |= UInt32(controlKey) }
            if mods.contains(.shift) { flags |= UInt32(shiftKey) }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x5153_4855) /* QSHU */, id: next)
            if RegisterEventHotKey(UInt32(key), flags, id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                chordRefs.append(ref); chordCommands[next] = command
            } else {
                conflictingChords.append(command)
            }
            next += 1
        }
    }

    private func unregisterChords() {
        for ref in chordRefs { UnregisterEventHotKey(ref) }
        chordRefs = []; chordCommands = [:]; installedChords = [:]; conflictingChords = []
    }

    fileprivate func fireChord(_ id: UInt32) {
        guard let command = chordCommands[id] else { return }
        let generation = revision
        DispatchQueue.main.async { [weak self] in
            guard let self, self.revision == generation else { return }
            self.perform?(command, nil)
        }
    }

    private func installTap(_ bindings: [String: Hotkey]) {
        if installedBindings == bindings, isTapRunning { return }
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
        stopTap(); unregisterChords(); needsTap = false; perform = nil
    }

    private func stopTap() {
        guard tap != nil || !installedBindings.isEmpty else { return }
        revision &+= 1
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        cancelHold?(); installedBindings = [:]
        source = nil; tap = nil; machine = HotkeyMachine()
    }

    isolated deinit {
        if let tap { CFMachPortInvalidate(tap) }
        for ref in chordRefs { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }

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

private func chordCallback(_: EventHandlerCallRef?, _ event: EventRef?, _ context: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let context else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard status == noErr, id.signature == OSType(0x5153_4855) else { return OSStatus(eventNotHandledErr) }
    let hub = Unmanaged<HotkeyHub>.fromOpaque(context).takeUnretainedValue()
    // Carbon dispatches application events on the main thread.
    MainActor.assumeIsolated { hub.fireChord(id.id) }
    return noErr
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
