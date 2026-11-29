import CoreKit

func testHotkeys() {
    let down = HotkeyInput.flags(key: 58, changed: .option, held: [.option])
    let up = HotkeyInput.flags(key: 58, changed: .option, held: [])
    func machine() -> HotkeyMachine {
        HotkeyMachine(bindings: ["loop": .doubleTap(.option), "app": .chord(key: 49, modifiers: [.option])])
    }

    // A single tap always reaches the foreground application. The second release fires once.
    do {
        var m = machine()
        for (i, event) in [down, up, down, up].enumerated() {
            let result = m.process(event, at: Double(i) * 0.06)
            precondition(!result.swallow)
            precondition(result.command == (i == 3 ? "loop" : nil))
        }
        precondition(m.process(down, at: 0.30).command == nil)
        precondition(m.process(up, at: 0.35).command == nil)
    }

    let invalid: [[(HotkeyInput, Double)]] = [
        [(down, 0), (up, 0.06), (down, 0.55), (up, 0.60)],
        [(down, 0), (up, 0.06), (down, 0.20), (up, 0.70)],
        [(down, 0), (up, 0.06), (.interrupt, 0.12), (down, 0.18), (up, 0.22)],
        [(down, 0), (up, 0.06), (down, 0.12), (.flags(key: 56, changed: .shift, held: [.option,.shift]), 0.14), (up, 0.22)],
        [(down, 0), (.keyDown(5, [.option], repeatKey: false), 0.03), (.keyUp(5), 0.04), (up, 0.06), (down, 0.12), (up, 0.18)]
    ]
    for sequence in invalid {
        var m = machine()
        for (event, time) in sequence {
            let result = m.process(event, at: time)
            precondition(result.command == nil && !result.swallow)
        }
    }

    do {
        var m = machine()
        precondition(!m.process(down, at: 0).swallow)
        let first = m.process(.keyDown(49, [.option], repeatKey: false), at: 0.02)
        precondition(first.swallow && first.command == "app")
        m.configure([:]) // A setting changed while the chord was still held.
        let repeated = m.process(.keyDown(49, [], repeatKey: true), at: 0.05)
        precondition(repeated.swallow && repeated.command == nil)
        precondition(m.process(.keyUp(49), at: 0.07).swallow)
        precondition(!m.process(.keyUp(49), at: 0.08).swallow)
        precondition(!m.process(up, at: 0.1).swallow)
    }

    do {
        var m = machine()
        precondition(!m.process(.keyDown(49, [.option,.shift], repeatKey: false), at: 1).swallow)
        _ = m.process(.keyUp(49), at: 1.1)
        let key = Hotkey.chord(key: 49, modifiers: [.option])
        m.configure(["a": key, "b": key])
        precondition(!m.process(.keyDown(49, [.option], repeatKey: false), at: 2).swallow)
    }
}
