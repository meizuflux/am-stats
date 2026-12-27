import SwiftUI

/// SwiftUI counterpart to `LiquidGlassSurfaceView`.
///
/// Uses native Liquid Glass on macOS 26+ and an opaque tonal fill when Reduce
/// Transparency, Increase Contrast, or `AM_STATS_DISABLE_GLASS` forces the
/// solid fallback path. The accessibility environment values make the surface
/// update live when the system setting changes while a view is already on screen.
struct GlassSurfaceBackground: View {
    var cornerRadius: CGFloat
    var tint: Color?
    var style: LiquidGlassSurfaceView.Style = .regular
    var interactive: Bool = false
    var fallbackFill: Color
    var fallbackBorder: Color?
    var fallbackBorderWidth: CGFloat = 0.75

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var kind: LiquidGlassSurfaceKind {
        LiquidGlassPolicy.surfaceKind(
            reduceTransparency: reduceTransparency,
            increaseContrast: contrast == .increased,
            forceFallback: LiquidGlassPolicy.environmentForcesFallback()
        )
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        switch kind {
        case .glass:
            Color.clear
                .glassEffect(glass, in: shape)
        case .solidFallback:
            shape
                .fill(fallbackFill)
                .overlay(shape.strokeBorder(effectiveBorder, lineWidth: effectiveBorderWidth))
        }
    }

    private var glass: Glass {
        var glass: Glass = style == .clear ? Glass.clear : Glass.regular
        if let tint {
            glass = glass.tint(tint)
        }
        if interactive {
            glass = glass.interactive(true)
        }
        return glass
    }

    private var effectiveBorder: Color {
        if contrast == .increased {
            return Color(nsColor: Theme.borderStrong)
        }
        return fallbackBorder ?? .clear
    }

    private var effectiveBorderWidth: CGFloat {
        guard fallbackBorder != nil || contrast == .increased else { return 0 }
        return contrast == .increased ? max(1, fallbackBorderWidth) : fallbackBorderWidth
    }
}

/// Groups nearby SwiftUI glass surfaces so macOS 26 can batch and morph them.
struct GlassSurfaceGroup<Content: View>: View {
    var spacing: CGFloat
    private let content: Content

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(spacing: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    private var kind: LiquidGlassSurfaceKind {
        LiquidGlassPolicy.surfaceKind(
            reduceTransparency: reduceTransparency,
            increaseContrast: contrast == .increased,
            forceFallback: LiquidGlassPolicy.environmentForcesFallback()
        )
    }

    var body: some View {
        if kind == .glass {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

extension View {
    /// Places a policy-aware glass/solid surface behind this view.
    func amGlassSurface(
        cornerRadius: CGFloat,
        tint: Color? = nil,
        style: LiquidGlassSurfaceView.Style = .regular,
        interactive: Bool = false,
        fallbackFill: Color = Color(nsColor: Theme.surfaceRaised),
        fallbackBorder: Color? = Color.white.opacity(0.12),
        fallbackBorderWidth: CGFloat = 0.75
    ) -> some View {
        background {
            GlassSurfaceBackground(
                cornerRadius: cornerRadius,
                tint: tint,
                style: style,
                interactive: interactive,
                fallbackFill: fallbackFill,
                fallbackBorder: fallbackBorder,
                fallbackBorderWidth: fallbackBorderWidth
            )
        }
    }
}

// MARK: - Shared SwiftUI glass button style

enum GlassButtonVariant {
    case neutral
    case prominent
    case destructive
}

/// Solid button chrome used when Reduce Transparency, Increase Contrast, or
/// `AM_STATS_DISABLE_GLASS` disables native Liquid Glass.
private struct GlassButtonSolidStyle: ButtonStyle {
    var variant: GlassButtonVariant = .neutral
    var compact: Bool = false
    var large: Bool = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let cornerRadius: CGFloat = large ? 13 : (compact ? 9 : 11)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let effectiveBorder = contrast == .increased ? Color(nsColor: Theme.borderStrong) : Color(nsColor: borderColor)
        let borderWidth: CGFloat = contrast == .increased ? 1.0 : 0.75
        configuration.label
            .font(.system(
                size: large ? 13.5 : (compact ? 12 : 12.5),
                weight: variant == .prominent ? .semibold : .medium
            ))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, large ? 18 : (compact ? 11 : 13))
            .padding(.vertical, large ? 8.5 : (compact ? 5 : 6.5))
            .background {
                ZStack {
                    shape
                        .fill(Color(nsColor: fallbackFill(isPressed: configuration.isPressed)))
                        .overlay(shape.strokeBorder(effectiveBorder, lineWidth: borderWidth))
                    if isEnabled && (configuration.isPressed || isHovered) {
                        shape
                            .fill(Color.white.opacity(configuration.isPressed ? 0.14 : 0.07))
                    }
                }
            }
            .clipShape(shape)
            .opacity(isEnabled ? 1.0 : 0.45)
            .scaleEffect(configuration.isPressed && isEnabled ? 0.975 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .onHover { hovering in isHovered = hovering }
            .contentShape(shape)
    }

    private var foregroundColor: Color {
        switch variant {
        case .prominent:
            return .white
        case .neutral:
            return Color(nsColor: Theme.textPrimary)
        case .destructive:
            return Color(nsColor: Theme.raspberryDeep)
        }
    }

    private func fallbackFill(isPressed: Bool) -> NSColor {
        switch variant {
        case .prominent:
            return isPressed ? Theme.raspberryDeepFill : Theme.raspberryDeepFill.withAlphaComponent(0.88)
        case .neutral:
            return isPressed ? Theme.controlSurfacePressed : (isHovered ? Theme.controlSurfaceHover : Theme.controlSurface)
        case .destructive:
            return isPressed ? Theme.raspberryTint.withAlphaComponent(0.95) : Theme.raspberryTint.withAlphaComponent(0.75)
        }
    }

    private var borderColor: NSColor {
        switch variant {
        case .prominent:
            return NSColor(hex: 0xFF8A9E, alpha: 0.34)
        case .neutral:
            return NSColor(hex: 0xFFFFFF, alpha: 0.13)
        case .destructive:
            return Theme.raspberryBorder.withAlphaComponent(0.9)
        }
    }
}

/// Routes glass buttons to the native `.glass` / `.glassProminent` styles on
/// macOS 26+ and uses the solid style when Reduce Transparency, Increase
/// Contrast, or `AM_STATS_DISABLE_GLASS` is active.
private struct GlassButtonModifier: ViewModifier {
    var variant: GlassButtonVariant = .neutral
    var compact: Bool = false
    var controlSize: ControlSize?

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var kind: LiquidGlassSurfaceKind {
        LiquidGlassPolicy.surfaceKind(
            reduceTransparency: reduceTransparency,
            increaseContrast: contrast == .increased,
            forceFallback: LiquidGlassPolicy.environmentForcesFallback()
        )
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if kind == .glass {
            switch variant {
            case .prominent:
                content
                    .buttonStyle(.glassProminent)
                    .controlSize(controlSize ?? (compact ? .small : .regular))
                    .tint(Color(nsColor: Theme.raspberryDeepFill))
            case .neutral:
                content
                    .buttonStyle(.glass)
                    .controlSize(controlSize ?? (compact ? .small : .regular))
            case .destructive:
                content
                    .buttonStyle(.glass)
                    .controlSize(controlSize ?? (compact ? .small : .regular))
                    .tint(Color(nsColor: Theme.raspberryDeep))
            }
        } else {
            content.buttonStyle(GlassButtonSolidStyle(
                variant: variant,
                compact: compact,
                large: controlSize == .large
            ))
        }
    }
}

extension View {
    func amGlassButtonStyle(
        _ variant: GlassButtonVariant = .neutral,
        compact: Bool = false,
        controlSize: ControlSize? = nil
    ) -> some View {
        modifier(GlassButtonModifier(variant: variant, compact: compact, controlSize: controlSize))
    }
}
