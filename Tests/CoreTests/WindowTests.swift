import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import CoreKit

func testWindowLoop() {
    let area = CGRect(x: -1700, y: 830, width: 1497, height: 981)
    precondition(WindowTile.allCases.count == 9 && WindowTile.maximize.frame(in: area) == area)
    precondition(WindowTile.direction(dx: 0, dy: 0) == .maximize)
    for tile in WindowTile.allCases where tile != .maximize {
        let rad = Double(tile.rawValue) * Double.pi / 4
        precondition(WindowTile.direction(dx: 80*cos(rad), dy: 80*sin(rad)) == tile)
        let r = tile.frame(in: area); precondition(area.contains(r)); precondition(WindowTile.flip(WindowTile.flip(r, primaryTop: 900), primaryTop: 900) == r)
    }
    precondition(WindowTile.left.frame(in: area).union(WindowTile.right.frame(in: area)) == area)
    precondition(WindowTile.upperRight.frame(in: area).maxY == area.maxY && WindowTile.lowerRight.frame(in: area).minY == area.minY)
    var m = HotkeyMachine(); m.configure(["layout": .doubleTap(.option)], holdCommands: ["layout"])
    let down = HotkeyInput.flags(key: 58, changed: .option, held: [.option]), up = HotkeyInput.flags(key: 58, changed: .option, held: [])
    func start() { precondition(m.process(down, at: 0).command == nil); precondition(m.process(up, at: 0.06).command == nil); let begin = m.process(down, at: 0.13); precondition(begin.command == "layout" && begin.hold == .began) }
    start(); precondition(m.process(up, at: 5).hold == .ended)
    start(); let esc = m.process(.keyDown(53,[.option], repeatKey: false), at: 0.22); precondition(esc.swallow && esc.hold == .cancelled); precondition(m.process(.keyUp(53), at: 0.25).swallow && m.process(up,at: 0.3).command == nil)
    start(); precondition(m.process(.interrupt, at: 0.2).hold == .cancelled && m.process(up, at: 0.3).command == nil)
    start(); m.configure([:]); precondition(m.process(up, at: 0.4).command == nil)
    print("PASS: nine window targets, negative coordinates, held release, Esc, interruption, unbind")
}
