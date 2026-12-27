import AppKit
import simd

// MARK: - Dark appearance resolution

extension NSAppearance {
    /// True for dark appearances, including high-contrast variants.
    var isDarkAppearance: Bool {
        bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}

extension NSView {
    /// Resolves a color against this view's effective appearance for layers.
    func resolvedCGColor(_ color: NSColor) -> CGColor {
        var resolved = color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = color.cgColor
        }
        return resolved
    }

    func setLayerBackground(_ color: NSColor) {
        layer?.backgroundColor = resolvedCGColor(color)
    }

    func setLayerBorder(_ color: NSColor) {
        layer?.borderColor = resolvedCGColor(color)
    }

    func pin(to parent: NSView, insets: NSEdgeInsets = NSEdgeInsets()) {
        translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: insets.left),
            trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -insets.right),
            topAnchor.constraint(equalTo: parent.topAnchor, constant: insets.top),
            bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -insets.bottom)
        ])
    }

}

extension NSStackView {
    func addFullWidth(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
}

/// Dark-only application appearance applied to NSApp, windows, sheets, and alerts.
@MainActor
enum DarkAppearance {
    static let aqua = NSAppearance(named: .darkAqua)

    static func apply(to app: NSApplication) {
        app.appearance = aqua
    }

    static func apply(to window: NSWindow) {
        window.appearance = aqua
    }
}

enum Theme {
    // Editorial calm surfaces (dark graphite)
    static let canvas = NSColor(hex: 0x141416)
    static let sidebar = NSColor(hex: 0x111113)
    static let sidebarHover = NSColor(hex: 0x1E1E22)
    static let sidebarActive = NSColor(hex: 0x3A2229)
    static let surface = NSColor(hex: 0x242427)
    static let surfaceSubtle = NSColor(hex: 0x2A2A2D)
    static let surfaceHover = NSColor(hex: 0x2E2E32)
    static let border = NSColor(hex: 0x38383B)
    static let borderSubtle = NSColor(hex: 0x303034)
    static let borderStrong = NSColor(hex: 0x4C4C51)
    static let hairline = NSColor(hex: 0x323235)
    static let axisBaseline = NSColor(hex: 0x4A4A4E)

    // Shared neutral and semantic tokens
    static let meterTrack = hairline
    static let barMuted = NSColor(hex: 0xFF627B, alpha: 0.75)
    static let successText = NSColor(hex: 0x7BD69F)
    static let successFill = NSColor(hex: 0x1C3226)

    // Shell materials and control surfaces
    static let sidebarGlassTint = NSColor(hex: 0x101012, alpha: 0.72)
    static let settingsShellTint = canvas.withAlphaComponent(0.68)
    static let sidebarGlassSelected = NSColor(hex: 0xFA3857, alpha: 0.14)
    static let sidebarGlassHover = NSColor(hex: 0xFFFFFF, alpha: 0.055)
    static let sidebarDivider = NSColor(hex: 0xFFFFFF, alpha: 0.06)
    static let controlSurface = NSColor(hex: 0x2E2E31)
    static let controlSurfaceHover = NSColor(hex: 0x36363A)
    static let controlSurfacePressed = NSColor(hex: 0x3E3E42)
    static let controlGlassTint = NSColor(hex: 0xFFFFFF, alpha: 0.10)
    static let inactiveSurface = NSColor(hex: 0x2A2A2D)
    static let focusRing = NSColor.keyboardFocusIndicatorColor

    // Ink colors
    static let textPrimary = NSColor(hex: 0xF5F5F7)
    static let textSecondary = NSColor(hex: 0xA1A1A6)
    static let textTertiary = NSColor(hex: 0x96969C)

    // Refined warm music-red accent system
    static let raspberry = NSColor(hex: 0xFA3857)
    /// Accent ink for text/icons on dark surfaces.
    static let raspberryDeep = NSColor(hex: 0xFF899C)
    /// Deeper fill used for gradients placed behind white glyphs.
    static let raspberryDeepFill = NSColor(hex: 0xC11F3A)
    /// Brighter highlight for charts and soft accent fills.
    static let raspberrySoft = NSColor(hex: 0xFF627B)
    static let raspberryTint = NSColor(hex: 0x3A2229)
    static let raspberryBorder = NSColor(hex: 0x7F2C3E)

    // Harmonized muted-editorial genre palette.
    private static let genrePaletteDark: [UInt32] = [
        0x96A86B, // Olive Grove
        0x6C8FE8, // Cobalt Slate
        0x4FB3AE, // Mineral Teal
        0xE08A70, // Warm Clay
        0x7F9DB0, // Steel Blue
        0x62B37F, // Moss Green
        0xD9AE5C, // Antique Ochre
        0xD07297, // Dusk Berry
        0x6BA6CF, // Harbor Blue
        0xB58C9A  // Dusty Rose
    ]
    static let otherGenreHex: UInt32 = 0x5A5A5F
    static let unknownGenreHex: UInt32 = 0x8F8F94

    static var otherGenreColor: NSColor {
        NSColor(hex: otherGenreHex)
    }

    static var unknownGenreColor: NSColor {
        NSColor(hex: unknownGenreHex)
    }

    static func stableHash(_ text: String) -> UInt32 {
        var hash: UInt32 = 2_166_136_261
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return hash
    }

    static func genreIndex(forName name: String) -> Int {
        Int(stableHash(name) % UInt32(genrePaletteDark.count))
    }

    static func genreHex(forName name: String) -> UInt32 {
        if name == "Unknown genre" { return unknownGenreHex }
        return genrePaletteDark[genreIndex(forName: name)]
    }

    static func genreHex(forKey key: String, name: String) -> UInt32 {
        if key == "genre:other" { return otherGenreHex }
        if key == "genre:unknown" { return unknownGenreHex }
        return genreHex(forName: name)
    }

    static func genreColor(for name: String) -> NSColor {
        if name == "Unknown genre" { return unknownGenreColor }
        return NSColor(hex: genrePaletteDark[genreIndex(forName: name)])
    }

    static func genreColor(forKey key: String, name: String) -> NSColor {
        if key == "genre:other" { return otherGenreColor }
        if key == "genre:unknown" { return unknownGenreColor }
        return genreColor(for: name)
    }

    static func genreSIMD(
        forKey key: String,
        name: String,
        appearance: NSAppearance? = nil,
        alpha: Float = 1.0
    ) -> SIMD4<Float> {
        let color = genreColor(forKey: key, name: name)
        return simdColor(color, appearance: appearance, alpha: alpha)
    }

    static func simdColor(hex: UInt32, alpha: Float = 1.0) -> SIMD4<Float> {
        let r = Float((hex >> 16) & 0xFF) / 255.0
        let g = Float((hex >> 8) & 0xFF) / 255.0
        let b = Float(hex & 0xFF) / 255.0
        return SIMD4<Float>(r, g, b, alpha)
    }

    /// Resolves a `NSColor` into sRGB SIMD components.
    static func simdColor(_ color: NSColor, appearance: NSAppearance? = nil, alpha: Float? = nil) -> SIMD4<Float> {
        var resolved = color.usingColorSpace(.sRGB) ?? color
        if let appearance {
            appearance.performAsCurrentDrawingAppearance {
                resolved = color.usingColorSpace(.sRGB) ?? color
            }
        }
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD4<Float>(Float(r), Float(g), Float(b), alpha ?? Float(a))
    }

    // Extended Library chart palette tokens (dark-mode series and health buckets)
    static let chartSeriesCoralRose = NSColor(srgbRed: 0.96, green: 0.31, blue: 0.44, alpha: 1)
    static let chartSeriesTeal = NSColor(srgbRed: 0.22, green: 0.80, blue: 0.72, alpha: 1)
    static let chartSeriesForestGreen = NSColor(srgbRed: 0.36, green: 0.70, blue: 0.50, alpha: 1)
    static let chartSeriesAmber = NSColor(srgbRed: 0.96, green: 0.67, blue: 0.25, alpha: 1)
    static let chartSeriesPink = NSColor(srgbRed: 0.95, green: 0.45, blue: 0.72, alpha: 1)
    static let chartSeriesSkyBlue = NSColor(srgbRed: 0.36, green: 0.64, blue: 0.98, alpha: 1)
    static let chartSeriesLime = NSColor(srgbRed: 0.56, green: 0.84, blue: 0.42, alpha: 1)
    static let chartSeriesSlate = NSColor(srgbRed: 0.52, green: 0.55, blue: 0.64, alpha: 1)

    static let chartHealthBucketSlate = NSColor(srgbRed: 0.30, green: 0.32, blue: 0.38, alpha: 1)
    static let chartHealthBucketRose = NSColor(srgbRed: 0.96, green: 0.45, blue: 0.56, alpha: 1)
    static let chartHealthBucketCoral = NSColor(srgbRed: 0.96, green: 0.55, blue: 0.36, alpha: 1)
    static let chartHealthBucketGold = NSColor(srgbRed: 0.96, green: 0.69, blue: 0.28, alpha: 1)
    static let chartHealthBucketTeal = NSColor(srgbRed: 0.22, green: 0.80, blue: 0.72, alpha: 1)
    static let chartHealthBucketBlue = NSColor(srgbRed: 0.42, green: 0.62, blue: 0.96, alpha: 1)

    // Shared accessible ink and divider tokens
    static let mutedInk = NSColor(hex: 0xA9A9AE)
    static let secondaryInk = NSColor(hex: 0xC0C0C5)
    static let divider = border.withAlphaComponent(0.65)

    // Accent/status tokens shared across charts and library surfaces
    static let apricot = NSColor(hex: 0xFFB37A)
    static let coral = NSColor(hex: 0xFF6F7D)
    static let surfaceRaised = NSColor(hex: 0x28282B)
    static let mutedBar = NSColor(hex: 0x7E7E86)

    // Onboarding error and status semantics
    static let onboardingErrorBackground = NSColor(hex: 0x3B211E)
    static let onboardingErrorBorder = NSColor(hex: 0x7A3E36)
    static let onboardingErrorText = NSColor(hex: 0xFFB4A8)
    static let onboardingErrorDetailText = NSColor(hex: 0xE8B7AE)
    static let onboardingSuccessText = NSColor(hex: 0x6FD69A)
    static let onboardingFailureText = NSColor(hex: 0xFF8A7A)

    // Calendar journal heat ramp (deeper burgundy for normal days, vivid coral for exceptional peaks; white ink throughout)
    static let calendarEmptyCell = NSColor(hex: 0x1E1E23)
    static let calendarEmptyWeekendCell = NSColor(hex: 0x1A1A1F)
    static let calendarHeatRampStops: [(Float, NSColor)] = [
        (0.00, NSColor(hex: 0x2E141D)),
        (0.35, NSColor(hex: 0x4A1928)),
        (0.66, NSColor(hex: 0x6F2037)),
        (0.86, NSColor(hex: 0xA82A46)),
        (1.00, NSColor(hex: 0xEC4D60)),
    ]

    static var calendarLegendColors: [NSColor] {
        [
            calendarEmptyCell,
            calendarHeatColor(for: 0.14),
            calendarHeatColor(for: 0.50),
            calendarHeatColor(for: 0.80),
            calendarHeatColor(for: 1.00),
        ]
    }

    static func calendarHeatColor(for intensity: Float) -> NSColor {
        let clamped = max(0, min(1, intensity))
        var lower = calendarHeatRampStops[0]
        var upper = calendarHeatRampStops[calendarHeatRampStops.count - 1]
        for index in 0..<(calendarHeatRampStops.count - 1) {
            let a = calendarHeatRampStops[index]
            let b = calendarHeatRampStops[index + 1]
            if clamped >= a.0 && clamped <= b.0 {
                lower = a
                upper = b
                break
            }
        }
        let span = max(0.0001, upper.0 - lower.0)
        let local = CGFloat((clamped - lower.0) / span)
        return interpolateColor(lower.1, upper.1, local)
    }

    static func relativeLuminance(of color: NSColor) -> CGFloat {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        srgb.getRed(&r, green: &g, blue: &b, alpha: &a)
        func linearize(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    private static func interpolateColor(_ a: NSColor, _ b: NSColor, _ t: CGFloat) -> NSColor {
        let ca = a.usingColorSpace(.sRGB) ?? a, cb = b.usingColorSpace(.sRGB) ?? b
        var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        ca.getRed(&ar, green: &ag, blue: &ab, alpha: &aa); cb.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        let k = max(0, min(1, t))
        return NSColor(srgbRed: ar + (br - ar) * k, green: ag + (bg - ag) * k, blue: ab + (bb - ab) * k, alpha: aa + (ba - aa) * k)
    }

    static let cardCornerRadius: CGFloat = 14
    static let cardShadowOpacity: Float = 0.26
    static let cardShadowRadius: CGFloat = 12
    static let cardShadowOffset = CGSize(width: 0, height: -2)
    static let cardShadowColor = NSColor(hex: 0x000000)

    // Obsidian loading wells (skeletons shown only while data is genuinely loading)
    static let loadingWell = NSColor(hex: 0x1B1B1F)
    static let loadingWellBorder = NSColor(hex: 0xFFFFFF, alpha: 0.045)
    static let loadingShimmer = NSColor(hex: 0xFFFFFF, alpha: 0.085)
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}

enum Typography {
    static func system(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }

    static func digits(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    /// Editorial serif display face with fallback to the system font.
    static func display(_ size: CGFloat, _ weight: NSFont.Weight = .semibold) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if let descriptor = base.fontDescriptor.withDesign(.serif),
           let font = NSFont(descriptor: descriptor, size: size) {
            return font
        }
        return base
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
        applyAppearance()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        applyAppearance()
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        applyAppearance()
    }

    private func applyAppearance() {
        guard let layer else { return }
        let appearance = effectiveAppearance
        let increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        layer.backgroundColor = appearance.resolvedCGColor(Theme.surface)
        layer.cornerRadius = Theme.cardCornerRadius
        layer.cornerCurve = .continuous
        let border = increasedContrast ? Theme.borderStrong : Theme.borderSubtle
        layer.borderColor = appearance.resolvedCGColor(border)
        layer.borderWidth = increasedContrast ? 1.0 : 0.75
        layer.shadowColor = appearance.resolvedCGColor(Theme.cardShadowColor)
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
