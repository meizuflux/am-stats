import AppKit
import simd

enum Theme {
    // Editorial calm surfaces
    static let canvas = NSColor(hex: 0xFCFCFA)
    static let sidebar = NSColor(hex: 0xF3F2ED)
    static let sidebarHover = NSColor(hex: 0xEAE8E1)
    static let sidebarActive = NSColor(hex: 0xE8E4FA)
    static let surface = NSColor(hex: 0xFFFFFF)
    static let surfaceSubtle = NSColor(hex: 0xF3F2EE)
    static let surfaceHover = NSColor(hex: 0xF4F2FB)
    static let border = NSColor(hex: 0xE4E2DA)
    static let borderSubtle = NSColor(hex: 0xECEAE3)
    static let borderStrong = NSColor(hex: 0xD3D0C5)
    static let hairline = NSColor(hex: 0xE6E4DC)
    static let axisBaseline = NSColor(hex: 0xD8D5CC)

    // Shell materials and control surfaces
    static let sidebarGlassTint = NSColor(hex: 0xF3F2ED, alpha: 0.62)
    static let sidebarGlassSelected = NSColor(hex: 0xE8E4FA, alpha: 0.94)
    static let sidebarGlassHover = NSColor(hex: 0xEAE8E1, alpha: 0.82)
    static let controlSurface = NSColor(hex: 0xFFFFFF)
    static let controlSurfaceHover = NSColor(hex: 0xF4F2FB)
    static let controlSurfacePressed = NSColor(hex: 0xE9E4F9)
    static let controlGlassTint = NSColor(hex: 0xFFFFFF, alpha: 0.34)
    static let inactiveSurface = NSColor(hex: 0xEFEDE6)
    static let focusRing = NSColor(hex: 0x5B3FD9, alpha: 0.72)

    // Ink colors
    static let textPrimary = NSColor(hex: 0x16161B)
    static let textSecondary = NSColor(hex: 0x5A5864)
    static let textTertiary = NSColor(hex: 0x7A7885)

    // Refined iris-violet accent system
    static let raspberry = NSColor(hex: 0x5B3FD9)
    static let raspberryDeep = NSColor(hex: 0x4A2FC0)
    static let raspberrySoft = NSColor(hex: 0x8F7EF2)
    static let raspberryTint = NSColor(hex: 0xEFEBFF)
    static let raspberryBorder = NSColor(hex: 0xD1C7FC)

    // Harmonized muted-editorial genre palette anchored around iris-violet.
    private static let genrePalette: [UInt32] = [
        0x5B3FD9, // Iris Violet
        0x3E60B8, // Cobalt Slate
        0x2D7E79, // Mineral Teal
        0xC7664B, // Warm Clay
        0x7C519C, // Muted Plum
        0x3F7D56, // Moss Green
        0xB58A35, // Antique Ochre
        0x9C426B, // Dusk Berry
        0x39769E, // Harbor Blue
        0x8A6674  // Mauve Slate
    ]
    static let otherGenreHex: UInt32 = 0xCBC9C3
    static let unknownGenreHex: UInt32 = 0x8E8C96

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
    static let cardShadowOpacity: Float = 0.025
    static let cardShadowRadius: CGFloat = 8
    static let cardShadowOffset = CGSize(width: 0, height: -2)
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

    static func editorialHero(size: CGFloat = 52) -> NSFont {
        let base = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        if let desc = base.fontDescriptor.withDesign(.default) {
            return NSFont(descriptor: desc, size: size) ?? base
        }
        return base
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
        let increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        layer.backgroundColor = Theme.surface.cgColor
        layer.cornerRadius = Theme.cardCornerRadius
        layer.cornerCurve = .continuous
        layer.borderColor = (increasedContrast ? Theme.borderStrong : Theme.borderSubtle).cgColor
        layer.borderWidth = increasedContrast ? 1.0 : 0.75
        layer.shadowColor = Theme.textPrimary.cgColor
        layer.shadowOpacity = Theme.cardShadowOpacity
        layer.shadowRadius = Theme.cardShadowRadius
        layer.shadowOffset = Theme.cardShadowOffset
        layer.masksToBounds = false
    }

    override func layout() {
        super.layout()
        layer?.shadowPath = CGPath(
            roundedRect: bounds,
            cornerWidth: Theme.cardCornerRadius,
            cornerHeight: Theme.cardCornerRadius,
            transform: nil
        )
    }
}

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

extension NSView {
    /// Fade in refreshed chart content without driving a Metal frame loop.
    func revealChartUpdate() {
        guard window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let layer, layer.animation(forKey: "chartRefresh") == nil else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.78
        fade.toValue = 1
        fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "chartRefresh")
    }
}
