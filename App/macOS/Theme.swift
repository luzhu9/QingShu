import AppKit
import CoreKit

@MainActor
enum Theme {
    private static func dynamic(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    static let panelTint = dynamic(
        dark: NSColor(srgbRed: 0.095, green: 0.095, blue: 0.105, alpha: 0.72),
        light: NSColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 0.62)
    )
    static let panelBorder = dynamic(
        dark: NSColor(white: 1.0, alpha: 0.13),
        light: NSColor(white: 0.0, alpha: 0.11)
    )
    static let hairline = dynamic(
        dark: NSColor(white: 1.0, alpha: 0.085),
        light: NSColor(white: 0.0, alpha: 0.075)
    )
    static let rowSelection = dynamic(
        dark: NSColor(white: 1.0, alpha: 0.115),
        light: NSColor(white: 0.0, alpha: 0.075)
    )
    static let rowSelectionBorder = dynamic(
        dark: NSColor(white: 1.0, alpha: 0.065),
        light: NSColor(white: 0.0, alpha: 0.05)
    )
    static let rowHover = dynamic(
        dark: NSColor(white: 1.0, alpha: 0.03),
        light: NSColor(white: 0.0, alpha: 0.022)
    )
    static let footerBackground = dynamic(
        dark: NSColor(white: 0.0, alpha: 0.18),
        light: NSColor(white: 0.0, alpha: 0.025)
    )
    static let pillFill = dynamic(
        dark: NSColor(white: 1.0, alpha: 0.075),
        light: NSColor(white: 0.0, alpha: 0.055)
    )
    static let pillBorder = dynamic(
        dark: NSColor(white: 1.0, alpha: 0.11),
        light: NSColor(white: 0.0, alpha: 0.09)
    )
    static let keycapFill = dynamic(
        dark: NSColor(white: 1.0, alpha: 0.105),
        light: NSColor(white: 0.0, alpha: 0.065)
    )
    static let keycapBorder = dynamic(
        dark: NSColor(white: 1.0, alpha: 0.14),
        light: NSColor(white: 0.0, alpha: 0.10)
    )
    static let cardFill = dynamic(
        dark: NSColor(white: 1.0, alpha: 0.045),
        light: NSColor(white: 1.0, alpha: 0.78)
    )
    static let cardBorder = dynamic(
        dark: NSColor(white: 1.0, alpha: 0.085),
        light: NSColor(white: 0.0, alpha: 0.075)
    )
    static let settingsDetailBackground = dynamic(
        dark: NSColor(srgbRed: 0.115, green: 0.115, blue: 0.125, alpha: 1.0),
        light: NSColor(srgbRed: 0.96, green: 0.962, blue: 0.97, alpha: 1.0)
    )
    static let searchFieldFill = dynamic(
        dark: NSColor(white: 1.0, alpha: 0.075),
        light: NSColor(white: 0.0, alpha: 0.06)
    )
    static let tagBlueFill = dynamic(
        dark: NSColor(srgbRed: 0.18, green: 0.44, blue: 0.88, alpha: 0.24),
        light: NSColor(srgbRed: 0.12, green: 0.44, blue: 0.92, alpha: 0.13)
    )
    static let tagBlueText = dynamic(
        dark: NSColor(srgbRed: 0.47, green: 0.73, blue: 1.0, alpha: 1.0),
        light: NSColor(srgbRed: 0.08, green: 0.36, blue: 0.78, alpha: 1.0)
    )
    static let statusGreen = NSColor(srgbRed: 0.22, green: 0.78, blue: 0.44, alpha: 1.0)
    static let statusAmber = NSColor(srgbRed: 0.95, green: 0.66, blue: 0.22, alpha: 1.0)
    static let accent = NSColor(srgbRed: 0.22, green: 0.64, blue: 0.98, alpha: 1.0)

    static func applyAppearance(_ pref: AppearancePreference) {
        switch pref {
        case .system: NSApp.appearance = nil
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        }
    }

    static func appMarkImage() -> NSImage? {
        if let url = Bundle.main.url(forResource: "MenuMark", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            image.isTemplate = true
            return image
        }
        return NSImage(systemSymbolName: "sparkle.magnifyingglass", accessibilityDescription: nil)
    }

    static func squircleIcon(symbol: String, top: NSColor, bottom: NSColor, size: CGFloat = 22) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let radius = size * 0.24
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
            if let gradient = NSGradient(starting: top, ending: bottom) {
                gradient.draw(in: path, angle: -90)
            } else {
                top.setFill(); path.fill()
            }
            NSColor.white.withAlphaComponent(0.18).setStroke()
            path.lineWidth = 0.75
            path.stroke()

            let config = NSImage.SymbolConfiguration(pointSize: size * 0.52, weight: .semibold)
            if let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let tinted = NSImage(size: sym.size, flipped: false) { sRect in
                    sym.draw(in: sRect)
                    NSColor.white.set()
                    sRect.fill(using: .sourceAtop)
                    return true
                }
                let drawRect = NSRect(
                    x: (rect.width - sym.size.width) * 0.5,
                    y: (rect.height - sym.size.height) * 0.5,
                    width: sym.size.width,
                    height: sym.size.height
                )
                tinted.draw(in: drawRect)
            }
            return true
        }
        img.isTemplate = false
        return img
    }

    static func badgeImage(for style: EntryIconStyle, size: CGFloat = 22) -> NSImage {
        switch style {
        case .teal(let s):
            return squircleIcon(symbol: s, top: NSColor(srgbRed: 0.16, green: 0.74, blue: 0.78, alpha: 1), bottom: NSColor(srgbRed: 0.08, green: 0.52, blue: 0.62, alpha: 1), size: size)
        case .blue(let s):
            return squircleIcon(symbol: s, top: NSColor(srgbRed: 0.22, green: 0.58, blue: 0.98, alpha: 1), bottom: NSColor(srgbRed: 0.12, green: 0.38, blue: 0.84, alpha: 1), size: size)
        case .indigo(let s):
            return squircleIcon(symbol: s, top: NSColor(srgbRed: 0.44, green: 0.42, blue: 0.96, alpha: 1), bottom: NSColor(srgbRed: 0.28, green: 0.26, blue: 0.78, alpha: 1), size: size)
        case .orange(let s):
            return squircleIcon(symbol: s, top: NSColor(srgbRed: 0.98, green: 0.58, blue: 0.22, alpha: 1), bottom: NSColor(srgbRed: 0.86, green: 0.36, blue: 0.12, alpha: 1), size: size)
        case .red(let s):
            return squircleIcon(symbol: s, top: NSColor(srgbRed: 0.96, green: 0.32, blue: 0.34, alpha: 1), bottom: NSColor(srgbRed: 0.76, green: 0.16, blue: 0.22, alpha: 1), size: size)
        case .green(let s):
            return squircleIcon(symbol: s, top: NSColor(srgbRed: 0.22, green: 0.78, blue: 0.46, alpha: 1), bottom: NSColor(srgbRed: 0.11, green: 0.56, blue: 0.32, alpha: 1), size: size)
        case .slate(let s):
            return squircleIcon(symbol: s, top: NSColor(srgbRed: 0.44, green: 0.46, blue: 0.52, alpha: 1), bottom: NSColor(srgbRed: 0.28, green: 0.30, blue: 0.35, alpha: 1), size: size)
        }
    }
}

enum EntryIconStyle: Sendable {
    case teal(String), blue(String), indigo(String), orange(String), red(String), green(String), slate(String)
}

@MainActor
final class HairlineView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { nil }
    override func updateLayer() {
        layer?.backgroundColor = Theme.hairline.cgColor
    }
    override var wantsUpdateLayer: Bool { true }
}

@MainActor
final class KeycapView: NSView {
    private let label = NSTextField(labelWithString: "")
    /// Key glyphs drawn as SF Symbols: text glyphs like ↩ sit high in the font and look off-center in a keycap.
    private static let symbols: [String: String] = [
        "↩": "return", "⌘": "command", "⌥": "option", "⇧": "shift", "⌃": "control",
        "⇥": "arrow.right.to.line", "⌫": "delete.left", "⌦": "delete.right", "⎋": "escape",
        "←": "arrow.left", "→": "arrow.right", "↑": "arrow.up", "↓": "arrow.down"
    ]
    init(_ text: String) {
        super.init(frame: .zero)
        wantsLayer = true
        let content: NSView
        if let name = Self.symbols[text], let image = NSImage(systemSymbolName: name, accessibilityDescription: text) {
            let icon = NSImageView(image: image)
            icon.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
            icon.contentTintColor = NSColor.labelColor.withAlphaComponent(0.78)
            icon.setAccessibilityLabel(text)
            content = icon
        } else {
            label.stringValue = text
            label.font = .systemFont(ofSize: 10.5, weight: .medium)
            label.textColor = NSColor.labelColor.withAlphaComponent(0.78)
            label.alignment = .center
            content = label
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 20),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 20),
            content.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 5),
            content.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -5),
            content.centerXAnchor.constraint(equalTo: centerXAnchor),
            content.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 5
        layer?.backgroundColor = Theme.keycapFill.cgColor
        layer?.borderColor = Theme.keycapBorder.cgColor
        layer?.borderWidth = 0.75
    }
}

@MainActor
final class PillTagView: NSView {
    private let label = NSTextField(labelWithString: "")
    init(_ text: String) {
        super.init(frame: .zero)
        wantsLayer = true
        label.stringValue = text
        label.font = .systemFont(ofSize: 10.5, weight: .medium)
        label.textColor = Theme.tagBlueText
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 9
        layer?.backgroundColor = Theme.tagBlueFill.cgColor
    }
}

@MainActor
final class SurfaceCardView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 11
        layer?.backgroundColor = Theme.cardFill.cgColor
        layer?.borderColor = Theme.cardBorder.cgColor
        layer?.borderWidth = 1
    }
}
