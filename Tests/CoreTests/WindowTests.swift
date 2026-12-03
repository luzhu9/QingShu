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
    // Gaps: every tile stays inside, edges keep `gap`, neighbours keep `gap` between them.
    for tile in WindowTile.allCases { precondition(area.insetBy(dx: 8, dy: 8).contains(tile.frame(in: area, gap: 8))) }
    let l = WindowTile.left.frame(in: area, gap: 8), r = WindowTile.right.frame(in: area, gap: 8)
    precondition(l.minX == area.minX + 8 && r.maxX == area.maxX - 8 && r.minX - l.maxX == 8)
    let ul = WindowTile.upperLeft.frame(in: area, gap: 10), ll = WindowTile.lowerLeft.frame(in: area, gap: 10)
    precondition(ul.minY - ll.maxY == 10 && ul.maxY == area.maxY - 10)
    precondition(WindowTile.left.frame(in: area, gap: 0) == WindowTile.left.frame(in: area))
    // Cycling: 1/2 → 1/3 → 2/3 → 1/2; anywhere else starts at 1/2; corners don't cycle.
    let half = WindowTile.left.frame(in: area, gap: 0, fraction: 0.5)
    let third = WindowTile.left.nextFrame(current: half, in: area, gap: 0, cycling: true)
    precondition(abs(third.width - floor(area.width / 3)) < 1)
    let twoThirds = WindowTile.left.nextFrame(current: third, in: area, gap: 0, cycling: true)
    precondition(abs(twoThirds.width - floor(area.width * 2 / 3)) < 1)
    precondition(WindowTile.left.nextFrame(current: twoThirds, in: area, gap: 0, cycling: true) == half)
    precondition(WindowTile.left.nextFrame(current: CGRect(x: -1500, y: 900, width: 300, height: 200), in: area, gap: 0, cycling: true) == half)
    precondition(WindowTile.left.nextFrame(current: half, in: area, gap: 0, cycling: false) == half)
    precondition(WindowTile.right.nextFrame(current: WindowTile.right.frame(in: area), in: area, gap: 0, cycling: true).maxX == area.maxX)
    let corner = WindowTile.upperLeft.frame(in: area); precondition(WindowTile.upperLeft.nextFrame(current: corner, in: area, gap: 0, cycling: true) == corner)
    let c = WindowTile.centered(CGSize(width: 400, height: 300), in: area); precondition(abs(c.midX - area.midX) <= 1 && abs(c.midY - area.midY) <= 1)
    precondition(WindowTile.centered(CGSize(width: 9999, height: 9999), in: area) == area)
    for cmd in WindowCommands.all.map(\.id) where cmd.hasPrefix("window.") && cmd != WindowCommands.wheel && cmd != WindowCommands.center && cmd != WindowCommands.restore { precondition(WindowTile(commandID: cmd)?.commandID == cmd) }
    precondition(Set(WindowCommands.all.map(\.id)).count == 12)
    var m = HotkeyMachine(); m.configure(["layout": .doubleTap(.option)], holdCommands: ["layout"])
    let down = HotkeyInput.flags(key: 58, changed: .option, held: [.option]), up = HotkeyInput.flags(key: 58, changed: .option, held: [])
    func start() { precondition(m.process(down, at: 0).command == nil); precondition(m.process(up, at: 0.06).command == nil); let begin = m.process(down, at: 0.13); precondition(begin.command == "layout" && begin.hold == .began) }
    start(); precondition(m.process(up, at: 5).hold == .ended)
    start(); let esc = m.process(.keyDown(53,[.option], repeatKey: false), at: 0.22); precondition(esc.swallow && esc.hold == .cancelled); precondition(m.process(.keyUp(53), at: 0.25).swallow && m.process(up,at: 0.3).command == nil)
    start(); precondition(m.process(.interrupt, at: 0.2).hold == .cancelled && m.process(up, at: 0.3).command == nil)
    start(); m.configure([:]); precondition(m.process(up, at: 0.4).command == nil)
    print("PASS: nine window targets, gaps, width cycling, center, negative coordinates, held release, Esc, interruption, unbind")
}
