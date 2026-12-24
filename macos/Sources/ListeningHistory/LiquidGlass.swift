import AppKit
import QuartzCore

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
    static var prefersReducedMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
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

    /// Vertical inset that keeps sidebar content clear of the traffic lights when the
    /// titlebar is transparent and content extends underneath it.
    static let sidebarTopInset: CGFloat = {
        if #available(macOS 26.0, *) { return 48 }
        return 38
    }()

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
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    @objc private func accessibilityDisplayOptionsDidChange() {
        refreshSurface()
    }

    func refreshSurface() {
        applySurface(kind: LiquidGlassPolicy.currentSurfaceKind())
    }

    /// Applies an explicit kind. Exposed for deterministic unit tests and previews.
    func applySurface(kind: LiquidGlassSurfaceKind) {
        installedGlassView?.removeFromSuperview()
        installedEffectView?.removeFromSuperview()
        installedGlassView = nil
        installedEffectView = nil
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.borderColor = nil
        layer?.borderWidth = 0
        layer?.cornerRadius = 0
        layer?.masksToBounds = configuration.cornerRadius > 0

        effectiveSurfaceKind = kind
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let borderColor = increaseContrast
            ? (configuration.fallbackBorderColor == nil ? nil : Theme.borderStrong)
            : configuration.fallbackBorderColor
        let borderWidth = increaseContrast
            ? max(1.0, configuration.fallbackBorderWidth)
            : configuration.fallbackBorderWidth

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
            glass.tintColor = configuration.tintColor
            glass.style = configuration.style == .clear ? .clear : .regular
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = configuration.interactive
            }
            host.translatesAutoresizingMaskIntoConstraints = false
            addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: leadingAnchor),
                host.trailingAnchor.constraint(equalTo: trailingAnchor),
                host.topAnchor.constraint(equalTo: topAnchor),
                host.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            installedGlassView = host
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
            addSubview(effect)
            NSLayoutConstraint.activate([
                effect.leadingAnchor.constraint(equalTo: leadingAnchor),
                effect.trailingAnchor.constraint(equalTo: trailingAnchor),
                effect.topAnchor.constraint(equalTo: topAnchor),
                effect.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            if let border = borderColor, borderWidth > 0 {
                layer?.borderColor = border.cgColor
                layer?.borderWidth = borderWidth
                layer?.cornerRadius = configuration.cornerRadius
                layer?.cornerCurve = .continuous
                layer?.masksToBounds = configuration.cornerRadius > 0
            }
            installedEffectView = effect
            effectiveSurfaceKind = .translucentFallback

        case .solidFallback:
            layer?.backgroundColor = configuration.fallbackColor.cgColor
            layer?.cornerRadius = configuration.cornerRadius
            layer?.cornerCurve = .continuous
            if let border = borderColor, borderWidth > 0 {
                layer?.borderColor = border.cgColor
                layer?.borderWidth = borderWidth
            }
            effectiveSurfaceKind = .solidFallback
        }
    }
}
