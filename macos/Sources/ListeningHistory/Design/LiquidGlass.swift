import AppKit

// MARK: - Appearance resolution

extension NSAppearance {
    /// Resolves a `NSColor` against this appearance for layer snapshots.
    func resolvedCGColor(_ color: NSColor) -> CGColor {
        var resolved = color.cgColor
        performAsCurrentDrawingAppearance { resolved = color.cgColor }
        return resolved
    }

    func resolvedColor(_ color: NSColor) -> NSColor {
        NSColor(cgColor: resolvedCGColor(color)) ?? color
    }
}

// MARK: - Policy (pure, testable)

/// Which visual surface the shell should draw for a material request.
enum LiquidGlassSurfaceKind: Equatable, Sendable {
    /// Native Liquid Glass (`NSGlassEffectView`), macOS 26+.
    case glass
    /// Pre-Liquid-Glass vibrancy (`NSVisualEffectView`), macOS 14–25.
    case translucentFallback
    /// Opaque tonal surface (Reduce Transparency, Increase Contrast, forced fallback).
    case solidFallback
}

enum LiquidGlassPolicy {
    /// Set `AM_STATS_DISABLE_GLASS=1` to force the fallback surface path (previews/diagnostics).
    static let disableGlassEnvironmentKey = "AM_STATS_DISABLE_GLASS"

    static func surfaceKind(
        osSupportsGlass: Bool,
        reduceTransparency: Bool,
        increaseContrast: Bool,
        forceFallback: Bool
    ) -> LiquidGlassSurfaceKind {
        if reduceTransparency || increaseContrast || forceFallback {
            return .solidFallback
        }
        return osSupportsGlass ? .glass : .translucentFallback
    }

    static func environmentForcesFallback(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        guard let raw = environment[disableGlassEnvironmentKey] else { return false }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !(normalized.isEmpty || normalized == "0" || normalized == "false" || normalized == "no")
    }

    @MainActor
    static var osSupportsGlass: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    @MainActor
    static func currentSurfaceKind() -> LiquidGlassSurfaceKind {
        surfaceKind(
            osSupportsGlass: osSupportsGlass,
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
            forceFallback: environmentForcesFallback()
        )
    }
}

// MARK: - Native window chrome

enum NativeChrome {
    static let minimumWindowSize = NSSize(width: 900, height: 660)

    /// Applies the unified modern window look: full-size content, transparent titlebar
    /// without a separator, hidden title text (title stays available for Window menu/AX).
    @MainActor
    static func configureWindow(_ window: NSWindow) {
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.tabbingMode = .disallowed
        window.minSize = minimumWindowSize
    }
}

// MARK: - Glass surface view

/// A reusable shell surface: native Liquid Glass on macOS 26+, NSVisualEffectView on
/// macOS 14–25, and an opaque tonal color when Reduce Transparency or Increase Contrast
/// is enabled (or when `AM_STATS_DISABLE_GLASS` forces the fallback path).
final class LiquidGlassSurfaceView: NSView {
    enum Style {
        case regular
        case clear
    }

    struct Configuration {
        var style: Style = .regular
        var cornerRadius: CGFloat = 0
        var tintColor: NSColor?
        var interactive: Bool = false
        var fallbackMaterial: NSVisualEffectView.Material = .sidebar
        var fallbackColor: NSColor = Theme.sidebar
        var fallbackBorderColor: NSColor?
        var fallbackBorderWidth: CGFloat = 0.5
        /// When set, macOS 26+ hosts the glass view inside an `NSGlassEffectContainerView`
        /// so nearby sibling glass surfaces can batch/merge.
        var groupingSpacing: CGFloat?
    }

    let configuration: Configuration
    private(set) var effectiveSurfaceKind: LiquidGlassSurfaceKind = .solidFallback
    private(set) var installedGlassView: NSView?
    private(set) var installedEffectView: NSVisualEffectView?
    private var glassEffectView: NSView?
    private let tintLayer = CALayer()

    init(configuration: Configuration) {
        self.configuration = configuration
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        refreshSurface()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(accessibilityDisplayOptionsDidChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Backdrops never intercept mouse events; controls and rows above them handle input.
    /// Subviews added on top of the glass chrome (for example the utility range/reset
    /// cluster) must still receive hit tests, so only the surface itself and its
    /// installed glass/effect chrome are suppressed.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), hit !== self else { return nil }
        if let host = installedGlassView, hit === host || hit.isDescendant(of: host) { return nil }
        if let effect = installedEffectView, hit === effect || hit.isDescendant(of: effect) { return nil }
        return hit
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshSurface()
    }

    override func layout() {
        super.layout()
        if let effect = installedEffectView {
            tintLayer.frame = effect.bounds
        }
    }

    @objc private func accessibilityDisplayOptionsDidChange() {
        refreshSurface()
    }

    func refreshSurface() {
        applySurface(kind: LiquidGlassPolicy.currentSurfaceKind())
    }

    /// Applies the surface kind for an explicit accessibility environment.
    /// Keeps callers from re-implementing `LiquidGlassPolicy.surfaceKind`.
    func apply(reduceTransparency: Bool, increaseContrast: Bool) {
        let kind = LiquidGlassPolicy.surfaceKind(
            osSupportsGlass: LiquidGlassPolicy.osSupportsGlass,
            reduceTransparency: reduceTransparency,
            increaseContrast: increaseContrast,
            forceFallback: LiquidGlassPolicy.environmentForcesFallback()
        )
        if effectiveSurfaceKind != kind {
            applySurface(kind: kind)
        }
    }

    /// Applies an explicit kind. Exposed for deterministic unit tests and previews.
    func applySurface(kind: LiquidGlassSurfaceKind) {
        installedGlassView?.removeFromSuperview()
        installedEffectView?.removeFromSuperview()
        installedGlassView = nil
        installedEffectView = nil
        glassEffectView = nil
        tintLayer.removeFromSuperlayer()
        tintLayer.isHidden = true
        tintLayer.backgroundColor = NSColor.clear.cgColor
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.borderColor = nil
        layer?.borderWidth = 0
        layer?.cornerRadius = configuration.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = configuration.cornerRadius > 0

        effectiveSurfaceKind = kind
        let appearance = effectiveAppearance
        let resolvedBorder = resolvedFallbackBorder()

        switch kind {
        case .glass:
            guard #available(macOS 26.0, *) else {
                applySurface(kind: .translucentFallback)
                return
            }
            let glass: NSGlassEffectView
            let host: NSView
            if let spacing = configuration.groupingSpacing {
                let container = NSGlassEffectContainerView()
                container.spacing = spacing
                container.translatesAutoresizingMaskIntoConstraints = false
                glass = NSGlassEffectView()
                glass.translatesAutoresizingMaskIntoConstraints = false
                container.addSubview(glass)
                NSLayoutConstraint.activate([
                    glass.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                    glass.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                    glass.topAnchor.constraint(equalTo: container.topAnchor),
                    glass.bottomAnchor.constraint(equalTo: container.bottomAnchor)
                ])
                host = container
            } else {
                glass = NSGlassEffectView()
                glass.translatesAutoresizingMaskIntoConstraints = false
                host = glass
            }
            glass.cornerRadius = configuration.cornerRadius
            glass.tintColor = configuration.tintColor.map { appearance.resolvedColor($0) }
            glass.style = configuration.style == .clear ? .clear : .regular
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = configuration.interactive
            }
            host.translatesAutoresizingMaskIntoConstraints = false
            addSubview(host, positioned: .below, relativeTo: subviews.first)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: leadingAnchor),
                host.trailingAnchor.constraint(equalTo: trailingAnchor),
                host.topAnchor.constraint(equalTo: topAnchor),
                host.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            installedGlassView = host
            glassEffectView = glass
            effectiveSurfaceKind = .glass

        case .translucentFallback:
            let effect = NSVisualEffectView()
            effect.material = configuration.fallbackMaterial
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.translatesAutoresizingMaskIntoConstraints = false
            effect.wantsLayer = true
            effect.layer?.cornerCurve = .continuous
            effect.layer?.cornerRadius = configuration.cornerRadius
            effect.layer?.masksToBounds = configuration.cornerRadius > 0
            if let tintColor = configuration.tintColor {
                tintLayer.frame = effect.bounds
                tintLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
                tintLayer.backgroundColor = appearance.resolvedCGColor(tintColor)
                tintLayer.cornerCurve = .continuous
                tintLayer.cornerRadius = configuration.cornerRadius
                tintLayer.masksToBounds = configuration.cornerRadius > 0
                tintLayer.isHidden = false
                effect.layer?.addSublayer(tintLayer)
            }
            addSubview(effect, positioned: .below, relativeTo: subviews.first)
            NSLayoutConstraint.activate([
                effect.leadingAnchor.constraint(equalTo: leadingAnchor),
                effect.trailingAnchor.constraint(equalTo: trailingAnchor),
                effect.topAnchor.constraint(equalTo: topAnchor),
                effect.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            if let (border, width) = resolvedBorder {
                layer?.borderColor = appearance.resolvedCGColor(border)
                layer?.borderWidth = width
                layer?.cornerRadius = configuration.cornerRadius
                layer?.cornerCurve = .continuous
                layer?.masksToBounds = configuration.cornerRadius > 0
            }
            installedEffectView = effect
            effectiveSurfaceKind = .translucentFallback

        case .solidFallback:
            layer?.backgroundColor = appearance.resolvedCGColor(configuration.fallbackColor)
            layer?.cornerRadius = configuration.cornerRadius
            layer?.cornerCurve = .continuous
            if let (border, width) = resolvedBorder {
                layer?.borderColor = appearance.resolvedCGColor(border)
                layer?.borderWidth = width
            }
            effectiveSurfaceKind = .solidFallback
        }
    }

    private func resolvedFallbackBorder() -> (NSColor, CGFloat)? {
        guard configuration.fallbackBorderColor != nil, configuration.fallbackBorderWidth > 0 else {
            return nil
        }
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let color = increaseContrast ? Theme.borderStrong : configuration.fallbackBorderColor!
        let width = increaseContrast
            ? max(1.0, configuration.fallbackBorderWidth)
            : configuration.fallbackBorderWidth
        return (color, width)
    }
}

// MARK: - Translucent window/backdrop material

/// Window or chrome backdrop that uses a live system material when transparency
/// is enabled and falls back to an opaque tonal color for Reduce Transparency,
/// Increase Contrast, or `AM_STATS_DISABLE_GLASS`.
@MainActor
final class TranslucentBackdropView: NSVisualEffectView {
    private let fallbackColor: NSColor
    private let tintColor: NSColor?
    private let tintLayer = CALayer()

    init(
        material: NSVisualEffectView.Material,
        fallbackColor: NSColor,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        tintColor: NSColor? = nil
    ) {
        self.fallbackColor = fallbackColor
        self.tintColor = tintColor
        super.init(frame: .zero)
        self.material = material
        self.blendingMode = blendingMode
        self.state = .active
        wantsLayer = true
        tintLayer.cornerCurve = .continuous
        layer?.addSublayer(tintLayer)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(accessibilityDisplayOptionsDidChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        refreshSurface()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tintLayer.frame = bounds
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshSurface()
    }

    @objc private func accessibilityDisplayOptionsDidChange() {
        refreshSurface()
    }

    func refreshSurface() {
        switch LiquidGlassPolicy.currentSurfaceKind() {
        case .glass, .translucentFallback:
            layer?.backgroundColor = NSColor.clear.cgColor
            tintLayer.isHidden = tintColor == nil
            tintLayer.backgroundColor = tintColor.map { effectiveAppearance.resolvedCGColor($0) } ?? NSColor.clear.cgColor
        case .solidFallback:
            tintLayer.isHidden = true
            setLayerBackground(fallbackColor)
        }
    }
}

// MARK: - Layer-backed surface view

/// A plain `NSView` whose layer colors are resolved from `NSColor`s at draw time.
final class LayerSurfaceView: NSView {
    var backgroundColorProvider: (() -> NSColor?)? {
        didSet { applyAppearance() }
    }
    var borderColorProvider: (() -> NSColor?)? {
        didSet { applyAppearance() }
    }
    var borderWidth: CGFloat = 0 {
        didSet { applyAppearance() }
    }
    var cornerRadius: CGFloat = 0 {
        didSet { applyAppearance() }
    }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        applyAppearance()
    }

    override func layout() {
        super.layout()
        applyAppearance()
    }

    func applyAppearance() {
        guard let layer else { return }
        let appearance = effectiveAppearance
        if let color = backgroundColorProvider?() {
            layer.backgroundColor = appearance.resolvedCGColor(color)
        } else {
            layer.backgroundColor = nil
        }
        if let border = borderColorProvider?(), borderWidth > 0 {
            layer.borderColor = appearance.resolvedCGColor(border)
            layer.borderWidth = borderWidth
        } else {
            layer.borderColor = nil
            layer.borderWidth = 0
        }
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
    }
}
