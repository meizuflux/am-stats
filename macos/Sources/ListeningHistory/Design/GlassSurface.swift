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

enum GlassButtonVariant {
    case neutral
    case prominent
    case destructive
}

/// The single SwiftUI glass button style.
///
/// Renders glass itself when applied directly with `.buttonStyle`, and
/// solid fallback when a modifier routes glass mode to native styles
/// first. Glass-branch deltas are parameters defaulting to the former
/// Settings direct-use presentation; native-routing callers pass
/// `.none` / `false` / `false` (their glass branch is unreachable).
struct SharedGlassButtonStyle: ButtonStyle {
    enum GlassTint {
        /// No tint in this style's own glass branch.
        case none
        /// Per-variant Settings palette: prominent `Theme.raspberryDeepFill`
        /// at 0.55 alpha, neutral `Theme.controlGlassTint`, destructive
        /// `Theme.raspberryTint` at 0.72 alpha.
        case variantPalette
    }

    var variant: GlassButtonVariant = .neutral
    var compact: Bool = false
    var large: Bool = false
    var glassTint: GlassTint = .variantPalette
    var glassInteractiveWhenEnabled: Bool = true
    var glassBorderStroke: Bool = true

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var surfaceKind: LiquidGlassSurfaceKind {
        LiquidGlassPolicy.surfaceKind(
            reduceTransparency: reduceTransparency,
            increaseContrast: contrast == .increased,
            forceFallback: LiquidGlassPolicy.environmentForcesFallback()
        )
    }

    func makeBody(configuration: Configuration) -> some View {
        let cornerRadius: CGFloat = large ? Radius.r13 : (compact ? Radius.r9 : Radius.r11)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .font(AppFont.system(
                large ? 13.5 : (compact ? 12 : 12.5),
                variant == .prominent ? .semibold : .medium
            ))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, large ? 18 : (compact ? 11 : 13))
            .padding(.vertical, large ? 8.5 : (compact ? 5 : 6.5))
            .background {
                ZStack {
                    GlassSurfaceBackground(
                        cornerRadius: cornerRadius,
                        tint: glassTintColor,
                        style: .regular,
                        interactive: glassInteractiveWhenEnabled && isEnabled,
                        fallbackFill: Color(nsColor: fallbackFill(isPressed: configuration.isPressed)),
                        fallbackBorder: Color(nsColor: borderColor),
                        fallbackBorderWidth: 0.75
                    )
                    if isEnabled && (configuration.isPressed || isHovered) {
                        shape
                            .fill(Color.white.opacity(configuration.isPressed ? 0.14 : 0.07))
                    }
                    if glassBorderStroke, surfaceKind == .glass {
                        shape
                            .strokeBorder(Color(nsColor: borderColor), lineWidth: 0.75)
                    }
                }
            }
            .clipShape(shape)
            .opacity(isEnabled ? 1.0 : 0.45)
            .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.975 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: Motion.micro), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: Motion.micro), value: isHovered)
            .onHover { hovering in isHovered = hovering }
            .contentShape(shape)
    }

    private var glassTintColor: Color? {
        switch glassTint {
        case .none:
            return nil
        case .variantPalette:
            switch variant {
            case .prominent:
                return Color(nsColor: Theme.raspberryDeepFill.withAlphaComponent(0.55))
            case .neutral:
                return Color(nsColor: Theme.controlGlassTint)
            case .destructive:
                return Color(nsColor: Theme.raspberryTint.withAlphaComponent(0.72))
            }
        }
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
            content.buttonStyle(SharedGlassButtonStyle(
                variant: variant,
                compact: compact,
                large: controlSize == .large,
                glassTint: .none,
                glassInteractiveWhenEnabled: false,
                glassBorderStroke: false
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
