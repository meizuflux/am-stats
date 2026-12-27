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
    /// Opaque tonal surface (Reduce Transparency, Increase Contrast, forced fallback).
    case solidFallback
}

enum LiquidGlassPolicy {
    /// Set `AM_STATS_DISABLE_GLASS=1` to force the fallback surface path (previews/diagnostics).
    static let disableGlassEnvironmentKey = "AM_STATS_DISABLE_GLASS"

    static func surfaceKind(
        reduceTransparency: Bool,
        increaseContrast: Bool,
        forceFallback: Bool
    ) -> LiquidGlassSurfaceKind {
        if reduceTransparency || increaseContrast || forceFallback {
            return .solidFallback
        }
        return .glass
    }

    static func environmentForcesFallback(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        guard let raw = environment[disableGlassEnvironmentKey] else { return false }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !(normalized.isEmpty || normalized == "0" || normalized == "false" || normalized == "no")
    }

    @MainActor
    static func currentSurfaceKind() -> LiquidGlassSurfaceKind {
        surfaceKind(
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

/// A reusable shell surface: native Liquid Glass on macOS 26+, and an opaque
/// tonal color when Reduce Transparency or Increase Contrast is enabled (or when
/// `AM_STATS_DISABLE_GLASS` forces the fallback path).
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
        var fallbackColor: NSColor = Theme.sidebar
        var fallbackBorderColor: NSColor?
        var fallbackBorderWidth: CGFloat = 0.5
        /// When set, macOS 26+ hosts the glass view inside an `NSGlassEffectContainerView`
        /// so nearby sibling glass surfaces can batch/merge.
        var groupingSpacing: CGFloat?
    }

    let configuration: Configuration
    private(set) var effectiveSurfaceKind: LiquidGlassSurfaceKind = .solidFallback
    private var effectiveIncreaseContrast: Bool = false
    private(set) var installedGlassView: NSView?
    private weak var installedGlassEffectView: NSGlassEffectView?
    private var managedContentView: NSView?
    private var managedContentConstraints: [NSLayoutConstraint] = []

    init(configuration: Configuration) {
        self.configuration = configuration
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        refreshSurface()
        NSWorkspace.shared.notificationCenter.addObserver(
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
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    /// Backdrops never intercept mouse events; controls inside `setContentView(_:)`
    /// or added as siblings above the glass chrome still receive hit tests.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), hit !== self else { return nil }
        if let content = managedContentView, hit === content || hit.isDescendant(of: content) {
            return hit
        }
        if let host = installedGlassView, hit === host || hit.isDescendant(of: host) { return nil }
        return hit
    }

    /// Hosts foreground controls inside `NSGlassEffectView.contentView` when glass is active
    /// (guaranteeing z-order per `NSGlassEffectView.h`) or pinned directly inside this view
    /// in solid fallback mode.
    func setContentView(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        if let old = managedContentView, old !== view {
            NSLayoutConstraint.deactivate(managedContentConstraints)
            managedContentConstraints = []
            if installedGlassEffectView?.contentView === old {
                installedGlassEffectView?.contentView = nil
            }
            old.removeFromSuperview()
        }
        managedContentView = view
        attachManagedContentView()
    }

    private func attachManagedContentView() {
        guard let content = managedContentView else { return }
        NSLayoutConstraint.deactivate(managedContentConstraints)
        managedContentConstraints = []
        if effectiveSurfaceKind == .glass, let glass = installedGlassEffectView {
            if content.superview !== nil && glass.contentView !== content {
                content.removeFromSuperview()
            }
            glass.contentView = content
        } else {
            if installedGlassEffectView?.contentView === content {
                installedGlassEffectView?.contentView = nil
            }
            if content.superview !== self {
                content.removeFromSuperview()
                addSubview(content)
            }
            managedContentConstraints = [
                content.leadingAnchor.constraint(equalTo: leadingAnchor),
                content.trailingAnchor.constraint(equalTo: trailingAnchor),
                content.topAnchor.constraint(equalTo: topAnchor),
                content.bottomAnchor.constraint(equalTo: bottomAnchor)
            ]
            NSLayoutConstraint.activate(managedContentConstraints)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshSurface()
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
            reduceTransparency: reduceTransparency,
            increaseContrast: increaseContrast,
            forceFallback: LiquidGlassPolicy.environmentForcesFallback()
        )
        if effectiveSurfaceKind != kind || (kind == .solidFallback && effectiveIncreaseContrast != increaseContrast) {
            applySurface(kind: kind, increaseContrast: increaseContrast)
        }
    }

    /// Applies an explicit kind. Exposed for deterministic unit tests and previews.
    func applySurface(kind: LiquidGlassSurfaceKind) {
        applySurface(kind: kind, increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    }

    private func applySurface(kind: LiquidGlassSurfaceKind, increaseContrast: Bool) {
        NSLayoutConstraint.deactivate(managedContentConstraints)
        managedContentConstraints = []
        if let content = managedContentView, installedGlassEffectView?.contentView === content {
            installedGlassEffectView?.contentView = nil
        }
        installedGlassEffectView = nil
        installedGlassView?.removeFromSuperview()
        installedGlassView = nil
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.borderColor = nil
        layer?.borderWidth = 0
        layer?.cornerRadius = configuration.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = configuration.cornerRadius > 0

        effectiveSurfaceKind = kind
        effectiveIncreaseContrast = increaseContrast
        let appearance = effectiveAppearance
        let resolvedBorder = resolvedFallbackBorder(increaseContrast: increaseContrast)

        switch kind {
        case .glass:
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
            installedGlassEffectView = glass
            effectiveSurfaceKind = .glass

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
        attachManagedContentView()
    }

    private func resolvedFallbackBorder(increaseContrast: Bool) -> (NSColor, CGFloat)? {
        guard configuration.fallbackBorderColor != nil, configuration.fallbackBorderWidth > 0 else {
            return nil
        }
        let color = increaseContrast ? Theme.borderStrong : configuration.fallbackBorderColor!
        let width = increaseContrast
            ? max(1.0, configuration.fallbackBorderWidth)
            : configuration.fallbackBorderWidth
        return (color, width)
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
