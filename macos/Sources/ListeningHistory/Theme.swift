import AppKit
import simd

enum Theme {
    // Warm-white editorial surfaces (matching sibling prototypes)
    static let canvas = NSColor(hex: 0xFBF9F6)
    static let surface = NSColor(hex: 0xFFFFFF)
    static let surfaceSubtle = NSColor(hex: 0xF4EFE9)
    static let surfaceHover = NSColor(hex: 0xF7F2EC)
    static let border = NSColor(hex: 0xE8E0D7)
    static let borderSubtle = NSColor(hex: 0xF0EAE2)

    // Ink colors
    static let textPrimary = NSColor(hex: 0x1F1A1C)
    static let textSecondary = NSColor(hex: 0x6B6166)
    static let textTertiary = NSColor(hex: 0x94898E)

    // Raspberry accent system
    static let raspberry = NSColor(hex: 0xC81E56)
    static let raspberryDeep = NSColor(hex: 0x9E1542)
    static let raspberrySoft = NSColor(hex: 0xE05280)
    static let raspberryTint = NSColor(hex: 0xFBECF1)
    static let raspberryBorder = NSColor(hex: 0xE8A9BE)

    // Genre palette anchored around raspberry. Arbitrary genre names get a stable
    // deterministic color; Other and Unknown genre keep reserved neutral swatches.
    private static let genrePalette: [UInt32] = [
        0xC81E56, // Raspberry
        0x4F6399, // Slate Indigo
        0x2C7A75, // Deep Sage Teal
        0xB86239, // Warm Terracotta
        0x7A4E9E, // Plum
        0x3F7D4E, // Forest
        0xB0892E, // Ochre
        0x9E3A6B, // Berry
        0x446A8A, // Steel Blue
        0x8F6575  // Dusty Plum
    ]
    static let otherGenreHex: UInt32 = 0xC9C0B7
    static let unknownGenreHex: UInt32 = 0x99939A

    static func stableHash(_ text: String) -> UInt32 {
        var hash: UInt32 = 2_166_136_261
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return hash
    }

    static func genreHex(forName name: String) -> UInt32 {
        if name == "Unknown genre" { return unknownGenreHex }
        let idx = Int(stableHash(name) % UInt32(genrePalette.count))
        return genrePalette[idx]
    }

    static func genreHex(forKey key: String, name: String) -> UInt32 {
        if key == "genre:other" { return otherGenreHex }
        if key == "genre:unknown" { return unknownGenreHex }
        return genreHex(forName: name)
    }

    static func genreColor(for name: String) -> NSColor {
        NSColor(hex: genreHex(forName: name))
    }

    static func genreColor(forKey key: String, name: String) -> NSColor {
        NSColor(hex: genreHex(forKey: key, name: name))
    }

    static func genreSIMD(forKey key: String, name: String, alpha: Float = 1.0) -> SIMD4<Float> {
        simdColor(hex: genreHex(forKey: key, name: name), alpha: alpha)
    }

    static func simdColor(hex: UInt32, alpha: Float = 1.0) -> SIMD4<Float> {
        let r = Float((hex >> 16) & 0xFF) / 255.0
        let g = Float((hex >> 8) & 0xFF) / 255.0
        let b = Float(hex & 0xFF) / 255.0
        return SIMD4<Float>(r, g, b, alpha)
    }

    static let cardCornerRadius: CGFloat = 14
    static let cardShadowOpacity: Float = 0.045
    static let cardShadowRadius: CGFloat = 9
    static let cardShadowOffset = CGSize(width: 0, height: -2.5)
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}

enum FontSupport {
    static func system(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }

    static func monospacedDigit(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }
}

final class CardView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        configureLayer()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        configureLayer()
    }

    private func configureLayer() {
        guard let layer else { return }
        layer.backgroundColor = Theme.surface.cgColor
        layer.cornerRadius = Theme.cardCornerRadius
        layer.cornerCurve = .continuous
        layer.borderColor = Theme.border.cgColor
        layer.borderWidth = 1.0
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = Theme.cardShadowOpacity
        layer.shadowRadius = Theme.cardShadowRadius
        layer.shadowOffset = Theme.cardShadowOffset
        layer.masksToBounds = false
    }

    override func layout() {
        super.layout()
        // Explicit shadowPath avoids offscreen shadow rasterization every frame.
        layer?.shadowPath = CGPath(
            roundedRect: bounds,
            cornerWidth: Theme.cardCornerRadius,
            cornerHeight: Theme.cardCornerRadius,
            transform: nil
        )
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
