import SwiftUI

/// SwiftUI counterpart to `LiquidGlassSurfaceView`.
///
/// Uses native Liquid Glass on macOS 26+, a system material on macOS 14–25,
/// and an opaque tonal fill when Reduce Transparency, Increase Contrast, or
/// `AM_STATS_DISABLE_GLASS` forces the fallback path. The accessibility
/// environment values make the surface update live when the system setting
/// changes while a view is already on screen.
struct GlassSurfaceBackground: View {
    var cornerRadius: CGFloat
    var tint: Color?
    var style: LiquidGlassSurfaceView.Style = .regular
    var interactive: Bool = false
    var fallbackMaterial: Material = .regularMaterial
    var fallbackFill: Color
    var fallbackBorder: Color?
    var fallbackBorderWidth: CGFloat = 0.75

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var kind: LiquidGlassSurfaceKind {
        LiquidGlassPolicy.surfaceKind(
            osSupportsGlass: LiquidGlassPolicy.osSupportsGlass,
            reduceTransparency: reduceTransparency,
            increaseContrast: contrast == .increased,
            forceFallback: LiquidGlassPolicy.environmentForcesFallback()
        )
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        switch kind {
        case .glass:
            if #available(macOS 26.0, *) {
                Color.clear
                    .glassEffect(glass, in: shape)
            } else {
                materialSurface(shape)
            }
        case .translucentFallback:
            materialSurface(shape)
        case .solidFallback:
            shape
                .fill(fallbackFill)
                .overlay(shape.strokeBorder(effectiveBorder, lineWidth: effectiveBorderWidth))
        }
    }

    @available(macOS 26.0, *)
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

    private func materialSurface(_ shape: RoundedRectangle) -> some View {
        shape
            .fill(fallbackMaterial)
            .overlay {
                if let tint {
                    shape.fill(tint)
                }
            }
            .overlay(shape.strokeBorder(effectiveBorder, lineWidth: effectiveBorderWidth))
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
            osSupportsGlass: LiquidGlassPolicy.osSupportsGlass,
            reduceTransparency: reduceTransparency,
            increaseContrast: contrast == .increased,
            forceFallback: LiquidGlassPolicy.environmentForcesFallback()
        )
    }

    var body: some View {
        if #available(macOS 26.0, *), kind == .glass {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

extension View {
    /// Places a policy-aware glass/material/solid surface behind this view.
    func amGlassSurface(
        cornerRadius: CGFloat,
        tint: Color? = nil,
        style: LiquidGlassSurfaceView.Style = .regular,
        interactive: Bool = false,
        fallbackMaterial: Material = .regularMaterial,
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
                fallbackMaterial: fallbackMaterial,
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

/// Fallback button chrome for pre-macOS 26 or reduced-transparency modes.
struct GlassButtonFallbackStyle: ButtonStyle {
    var variant: GlassButtonVariant = .neutral
    var compact: Bool = false
    var large: Bool = false

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let cornerRadius: CGFloat = large ? 13 : (compact ? 9 : 11)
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
                    GlassSurfaceBackground(
                        cornerRadius: cornerRadius,
                        tint: Color(nsColor: tintColor),
                        interactive: isEnabled,
                        fallbackMaterial: .regularMaterial,
                        fallbackFill: Color(nsColor: fallbackFill(isPressed: configuration.isPressed)),
                        fallbackBorder: Color(nsColor: borderColor),
                        fallbackBorderWidth: 0.75
                    )
                    if isEnabled && (configuration.isPressed || isHovered) {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(Color.white.opacity(configuration.isPressed ? 0.14 : 0.07))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .opacity(isEnabled ? 1.0 : 0.45)
            .scaleEffect(configuration.isPressed && isEnabled ? 0.975 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .onHover { hovering in isHovered = hovering }
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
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

    private var tintColor: NSColor {
        switch variant {
        case .prominent:
            return Theme.raspberryDeepFill.withAlphaComponent(0.78)
        case .neutral:
            return Theme.controlGlassTint
        case .destructive:
            return Theme.raspberryTint.withAlphaComponent(0.72)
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
/// macOS 26+ and keeps the custom fallback style on older systems or when
/// Reduce Transparency / Increase Contrast / `AM_STATS_DISABLE_GLASS` is active.
private struct GlassButtonModifier: ViewModifier {
    var variant: GlassButtonVariant = .neutral
    var compact: Bool = false
    var controlSize: ControlSize?

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var kind: LiquidGlassSurfaceKind {
        LiquidGlassPolicy.surfaceKind(
            osSupportsGlass: LiquidGlassPolicy.osSupportsGlass,
            reduceTransparency: reduceTransparency,
            increaseContrast: contrast == .increased,
            forceFallback: LiquidGlassPolicy.environmentForcesFallback()
        )
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), kind == .glass {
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
            content.buttonStyle(GlassButtonFallbackStyle(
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
