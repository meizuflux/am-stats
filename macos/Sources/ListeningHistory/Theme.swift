import AppKit
import simd

// MARK: - Appearance mode & live refresh plumbing

/// User-facing appearance preference. `system` follows macOS; `light` and
/// `dark` force the whole application into Aqua or Dark Aqua.
enum AppearanceMode: String, CaseIterable, Sendable {
    case system
    case light
    case dark

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var detail: String {
        switch self {
        case .system: return "Match the appearance setting in System Settings › Appearance."
        case .light: return "Always use the light editorial theme."
        case .dark: return "Always use the dark graphite theme."
        }
    }

    var symbolName: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    var appearanceName: NSAppearance.Name? {
        switch self {
        case .system: return nil
        case .light: return .aqua
        case .dark: return .darkAqua
        }
    }

    var nsAppearance: NSAppearance? {
        appearanceName.flatMap { NSAppearance(named: $0) }
    }
}

extension Notification.Name {
    /// Posted after the effective appearance changes (in-app switch or system
    /// appearance change relayed from a window) so custom layers can refresh.
    static let appearanceDidChange = Notification.Name("ListeningHistory.appearanceDidChange")
}

/// Any view that caches appearance-dependent `CGColor`s or attributed strings
/// conforms to this protocol so `AppearanceSupport.refresh` can update them.
@MainActor
protocol AppearanceRefreshable: AnyObject {
    func refreshAppearance()
}

enum AppearanceSupport {
    nonisolated static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    @MainActor
    static var currentIsDark: Bool {
        isDark(NSApp.effectiveAppearance)
    }

    /// Applies the requested appearance to the application and refreshes every
    /// open window immediately (no relaunch or window recreation required).
    @MainActor
    static func apply(_ mode: AppearanceMode, to app: NSApplication) {
        app.appearance = mode.nsAppearance
        for window in app.windows {
            window.appearance = nil
            window.invalidateShadow()
        }
        refresh(windows: app.windows)
        NotificationCenter.default.post(name: .appearanceDidChange, object: app)
    }

    @MainActor
    static func refresh(windows: [NSWindow]) {
        for window in windows {
            refresh(view: window.contentView)
        }
    }

    @MainActor
    static func refresh(view: NSView?) {
        guard let view else { return }
        if let refreshable = view as? AppearanceRefreshable {
            refreshable.refreshAppearance()
        }
        view.needsDisplay = true
        for sub in view.subviews {
            refresh(view: sub)
        }
    }

    /// Adds a zero-size relay that reports effective-appearance changes (for
    /// example when the user switches macOS appearance while in System mode).
    @MainActor
    static func installRelay(on window: NSWindow) {
        guard let content = window.contentView,
              !content.subviews.contains(where: { $0 is AppearanceRelayView }) else { return }
        let relay = AppearanceRelayView(frame: .zero)
        content.addSubview(relay)
    }
}

final class AppearanceRelayView: NSView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            AppearanceSupport.refresh(windows: [window])
            NotificationCenter.default.post(name: .appearanceDidChange, object: window)
        }
    }
}

extension NSView {
    /// Resolves a dynamic `NSColor` against this view's effective appearance.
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

    var isDarkAppearance: Bool {
        AppearanceSupport.isDark(effectiveAppearance)
    }
}

// MARK: - Adaptive color helpers

extension NSColor {
    /// Dynamic color that resolves to `light` in Aqua and `dark` in Dark Aqua.
    static func adaptive(
        light: UInt32,
        dark: UInt32,
        lightAlpha: CGFloat = 1.0,
        darkAlpha: CGFloat = 1.0
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = AppearanceSupport.isDark(appearance)
            return NSColor(
                hex: isDark ? dark : light,
                alpha: isDark ? darkAlpha : lightAlpha
            )
        }
    }

    static func adaptive(light: UInt32, dark: UInt32, alpha: CGFloat) -> NSColor {
        adaptive(light: light, dark: dark, lightAlpha: alpha, darkAlpha: alpha)
    }
}

enum Theme {
    // Editorial calm surfaces
    static let canvas = NSColor.adaptive(light: 0xFCFCFA, dark: 0x141418)
    static let sidebar = NSColor.adaptive(light: 0xF3F2ED, dark: 0x1A1A1F)
    static let sidebarHover = NSColor.adaptive(light: 0xEAE8E1, dark: 0x25252C)
    static let sidebarActive = NSColor.adaptive(light: 0xE8E4FA, dark: 0x2B2444)
    static let surface = NSColor.adaptive(light: 0xFFFFFF, dark: 0x1C1C22)
    static let surfaceSubtle = NSColor.adaptive(light: 0xF3F2EE, dark: 0x24242B)
    static let surfaceHover = NSColor.adaptive(light: 0xF4F2FB, dark: 0x2A2636)
    static let border = NSColor.adaptive(light: 0xE4E2DA, dark: 0x363640)
    static let borderSubtle = NSColor.adaptive(light: 0xECEAE3, dark: 0x2C2C35)
    static let borderStrong = NSColor.adaptive(light: 0xD3D0C5, dark: 0x464654)
    static let hairline = NSColor.adaptive(light: 0xE6E4DC, dark: 0x30303A)
    static let axisBaseline = NSColor.adaptive(light: 0xD8D5CC, dark: 0x44444F)

    // Shell materials and control surfaces (appearance-adaptive)
    static func adaptive(
        light: UInt32,
        dark: UInt32,
        lightAlpha: CGFloat = 1,
        darkAlpha: CGFloat = 1
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.isDarkAppearance
            return NSColor(
                hex: isDark ? dark : light,
                alpha: isDark ? darkAlpha : lightAlpha
            )
        }
    }

    static let sidebarGlassTint = adaptive(
        light: 0xF3F2ED, dark: 0x2C2C31, lightAlpha: 0.62, darkAlpha: 0.55
    )
    static let sidebarGlassSelected = adaptive(
        light: 0xE8E4FA, dark: 0x3B3366, lightAlpha: 0.94, darkAlpha: 0.88
    )
    static let sidebarGlassHover = adaptive(
        light: 0xEAE8E1, dark: 0x38383D, lightAlpha: 0.82, darkAlpha: 0.72
    )
    static let controlSurface = adaptive(light: 0xFFFFFF, dark: 0x2A2A2E)
    static let controlSurfaceHover = adaptive(light: 0xF4F2FB, dark: 0x34343A)
    static let controlSurfacePressed = adaptive(light: 0xE9E4F9, dark: 0x40395E)
    static let controlGlassTint = adaptive(
        light: 0xFFFFFF, dark: 0xFFFFFF, lightAlpha: 0.34, darkAlpha: 0.10
    )
    static let inactiveSurface = adaptive(light: 0xEFEDE6, dark: 0x262629)
    static let focusRing = adaptive(
        light: 0x5B3FD9, dark: 0x9C8CFA, lightAlpha: 0.72, darkAlpha: 0.85
    )

    // Ink colors
    static let textPrimary = NSColor.adaptive(light: 0x16161B, dark: 0xF4F3EF)
    static let textSecondary = NSColor.adaptive(light: 0x5A5864, dark: 0xB6B4C0)
    static let textTertiary = NSColor.adaptive(light: 0x6B6975, dark: 0x9694A2)

    // Refined iris-violet accent system
    static let raspberry = NSColor.adaptive(light: 0x5B3FD9, dark: 0x6C52E8)
    /// Accent ink for text/icons on light or dark surfaces (light in dark mode).
    static let raspberryDeep = NSColor.adaptive(light: 0x4A2FC0, dark: 0xB9ABFF)
    /// Deeper fill used for gradients placed behind white glyphs.
    static let raspberryDeepFill = NSColor.adaptive(light: 0x4A2FC0, dark: 0x4B32C4)
    static let raspberrySoft = NSColor.adaptive(light: 0x8F7EF2, dark: 0x8B7AF0)
    static let raspberryTint = NSColor.adaptive(light: 0xEFEBFF, dark: 0x2A2442)
    static let raspberryBorder = NSColor.adaptive(light: 0xD1C7FC, dark: 0x4A3F78)

    // Harmonized muted-editorial genre palette anchored around iris-violet.
    private static let genrePaletteLight: [UInt32] = [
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
    private static let genrePaletteDark: [UInt32] = [
        0x8B7BF5, // Iris Violet
        0x6C8FE8, // Cobalt Slate
        0x4FB3AE, // Mineral Teal
        0xE08A70, // Warm Clay
        0xB27BC8, // Muted Plum
        0x62B37F, // Moss Green
        0xD9AE5C, // Antique Ochre
        0xD07297, // Dusk Berry
        0x6BA6CF, // Harbor Blue
        0xB58C9A  // Mauve Slate
    ]
    static let otherGenreHex: UInt32 = 0xCBC9C3
    static let unknownGenreHex: UInt32 = 0x8E8C96
    private static let otherGenreDarkHex: UInt32 = 0x5A5963
    private static let unknownGenreDarkHex: UInt32 = 0x8F8D99

    static var otherGenreColor: NSColor {
        NSColor.adaptive(light: otherGenreHex, dark: otherGenreDarkHex)
    }

    static var unknownGenreColor: NSColor {
        NSColor.adaptive(light: unknownGenreHex, dark: unknownGenreDarkHex)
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
        Int(stableHash(name) % UInt32(genrePaletteLight.count))
    }

    static func genreHex(forName name: String) -> UInt32 {
        if name == "Unknown genre" { return unknownGenreHex }
        return genrePaletteLight[genreIndex(forName: name)]
    }

    static func genreHex(forKey key: String, name: String) -> UInt32 {
        if key == "genre:other" { return otherGenreHex }
        if key == "genre:unknown" { return unknownGenreHex }
        return genreHex(forName: name)
    }

    static func genreColor(for name: String) -> NSColor {
        if name == "Unknown genre" { return unknownGenreColor }
        let index = genreIndex(forName: name)
        return NSColor.adaptive(light: genrePaletteLight[index], dark: genrePaletteDark[index])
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

    /// Resolves a (possibly dynamic) `NSColor` into sRGB SIMD components under
    /// the supplied appearance (or the current drawing appearance).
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

    static let cardCornerRadius: CGFloat = 14
    static let cardShadowOpacity: Float = 0.025
    static let cardShadowRadius: CGFloat = 8
    static let cardShadowOffset = CGSize(width: 0, height: -2)
    static let cardShadowColor = adaptive(light: 0x16161B, dark: 0x000000)

    @MainActor
    static func elevatedShadowOpacity(for view: NSView) -> Float {
        view.isDarkAppearance ? 0.42 : cardShadowOpacity
    }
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

final class CardView: NSView, AppearanceRefreshable {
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        guard let layer else { return }
        let appearance = effectiveAppearance
        let increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let isDark = appearance.isDarkAppearance
        layer.backgroundColor = appearance.resolvedCGColor(Theme.surface)
        layer.cornerRadius = Theme.cardCornerRadius
        layer.cornerCurve = .continuous
        let border = increasedContrast ? Theme.borderStrong : Theme.borderSubtle
        layer.borderColor = appearance.resolvedCGColor(border)
        layer.borderWidth = increasedContrast ? 1.0 : 0.75
        layer.shadowColor = appearance.resolvedCGColor(Theme.cardShadowColor)
        layer.shadowOpacity = isDark ? 0.26 : Theme.cardShadowOpacity
        layer.shadowRadius = isDark ? 12 : Theme.cardShadowRadius
        layer.shadowOffset = Theme.cardShadowOffset
        layer.masksToBounds = false
    }

    func refreshAppearance() {
        applyAppearance()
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
