import AppKit
import QuartzCore

struct HomeInteractionEnvironment: Equatable, Sendable {
    var reduceMotion: Bool
    var reduceTransparency: Bool
    var increaseContrast: Bool
    @MainActor static var current: HomeInteractionEnvironment {
        .init(reduceMotion: AppSettings.shared.shouldReduceMotion(),
              reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
              increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    }
}

enum HomeInteractionMetrics {
    static let sidebarHoverIn: TimeInterval = 0.12
    static let sidebarHoverOut: TimeInterval = 0.16
    static let sidebarHoverPeakOpacity: CGFloat = 0.05
    static let rankingScale: CGFloat = 1.012
    static let rankingScaleDuration: TimeInterval = 0.18
    static let warmWhite = NSColor(hex: 0xF7F2EA)
    static let rowHoverWhite: CGFloat = 0.03
    static let artworkEdgeGlintWhite: CGFloat = 0.03
    static let tooltipCellClearance: CGFloat = 10
    static let activityFeatherRadius: CGFloat = 26
    static let activityFeatherBands: Int = 18
    static let activityFeatherAlpha: CGFloat = 0.065
    static let activityTooltipClearance: CGFloat = 8
}

/// Pure placement for floating glass tooltips; coordinates match flipped chart views.
enum HomeTooltipPlacement {
    static func frame(anchor: CGPoint, size: CGSize, bounds: CGRect, gap: CGFloat = 8, preferAbove: Bool = true) -> CGRect {
        let minX = bounds.minX + 2
        let x = min(max(anchor.x - size.width * 0.5, minX), max(minX, bounds.maxX - 2 - size.width))
        let above = anchor.y - gap - size.height, below = anchor.y + gap
        var y = preferAbove ? (above >= bounds.minY + 2 ? above : below) : (below + size.height <= bounds.maxY - 2 ? below : above)
        let minY = bounds.minY + 2
        y = min(max(y, minY), max(minY, bounds.maxY - 2 - size.height))
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// Places a tooltip at least `clearance` from the hovered cell/pointer.
    /// Prefers above, then below, then beside, and only clamps the parallel axis.
    static func frame(cell: CGRect, pointer: CGPoint, size: CGSize, bounds: CGRect, clearance: CGFloat = 16) -> CGRect {
        let keepOut = cell.insetBy(dx: -clearance, dy: -clearance)
        let pad: CGFloat = 2
        let minX = bounds.minX + pad, maxX = max(minX, bounds.maxX - pad - size.width)
        let minY = bounds.minY + pad, maxY = max(minY, bounds.maxY - pad - size.height)
        func clampX(_ value: CGFloat) -> CGFloat { min(max(value, minX), maxX) }
        func clampY(_ value: CGFloat) -> CGFloat { min(max(value, minY), maxY) }
        let pointerZone = CGRect(x: pointer.x - clearance, y: pointer.y - clearance, width: clearance * 2, height: clearance * 2)
        let centerX = clampX(cell.midX - size.width * 0.5)
        let centerY = clampY(cell.midY - size.height * 0.5)
        let candidates = [
            CGRect(x: centerX, y: keepOut.minY - size.height, width: size.width, height: size.height),
            CGRect(x: centerX, y: keepOut.maxY, width: size.width, height: size.height),
            CGRect(x: keepOut.maxX, y: centerY, width: size.width, height: size.height),
            CGRect(x: keepOut.minX - size.width, y: centerY, width: size.width, height: size.height)
        ]
        let safeBounds = bounds.insetBy(dx: pad, dy: pad)
        for candidate in candidates where safeBounds.contains(candidate) && !candidate.intersects(keepOut) && !candidate.intersects(pointerZone) {
            return candidate
        }
        // Last resort: keep the clearance on the primary axis and clamp only the parallel axis.
        let rooms: [(CGRect, CGFloat)] = [
            (candidates[0], cell.minY - bounds.minY),
            (candidates[1], bounds.maxY - cell.maxY),
            (candidates[2], bounds.maxX - cell.maxX),
            (candidates[3], cell.minX - bounds.minX)
        ]
        if let best = rooms.max(by: { $0.1 < $1.1 })?.0 {
            return best
        }
        return candidates[0]
    }
}

@MainActor
enum HomeInteraction {
    static func setOpacity(_ layer: CALayer, to target: Float, inDuration: TimeInterval, outDuration: TimeInterval,
                           curve: Motion.Curve, key: String, environment: HomeInteractionEnvironment, windowVisible: Bool) {
        let duration = target > 0 ? inDuration : outDuration
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: key)
        let from = layer.presentation()?.opacity ?? layer.opacity
        layer.opacity = target
        if !environment.reduceMotion, windowVisible, duration > 0, abs(from - target) > 0.001 {
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = from; animation.toValue = target; animation.duration = duration
            animation.timingFunction = Motion.timingFunction(curve)
            layer.add(animation, forKey: key)
        }
        CATransaction.commit()
    }

    static func scaleTransform(_ scale: CGFloat, around center: CGPoint) -> CATransform3D {
        CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(center.x, center.y, 0), CATransform3DMakeScale(scale, scale, 1)),
                            CATransform3DMakeTranslation(-center.x, -center.y, 0))
    }

    /// Scales only artwork; hover enters over 180ms and returns with a soft spring, never changing layout.
    static func setArtworkScale(_ view: NSView, hovered: Bool, environment: HomeInteractionEnvironment, key: String = "home.artworkScale") {
        guard let layer = view.layer else { return }
        let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        let target = hovered && !environment.reduceMotion ? scaleTransform(HomeInteractionMetrics.rankingScale, around: center) : CATransform3DIdentity
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: key)
        let from = layer.presentation()?.transform ?? layer.transform
        layer.transform = target
        if !environment.reduceMotion, view.window?.isVisible == true {
            if hovered {
                let animation = CABasicAnimation(keyPath: "transform")
                animation.fromValue = NSValue(caTransform3D: from); animation.toValue = NSValue(caTransform3D: target)
                animation.duration = HomeInteractionMetrics.rankingScaleDuration
                animation.timingFunction = Motion.timingFunction(.enter)
                layer.add(animation, forKey: key)
            } else if from.m11 != 1 || from.m22 != 1 || from.m12 != 0 || from.m21 != 0 {
                let spring = CASpringAnimation(keyPath: "transform")
                spring.fromValue = NSValue(caTransform3D: from); spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                spring.mass = 1; spring.stiffness = 170; spring.damping = 14; spring.initialVelocity = 0
                spring.duration = min(0.5, spring.settlingDuration)
                layer.add(spring, forKey: key)
            }
        }
        CATransaction.commit()
    }

    static func contrastingRim(for color: NSColor) -> NSColor {
        guard let rgb = color.usingColorSpace(.sRGB) else { return Theme.textPrimary }
        let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
        return luminance > 0.55 ? Theme.canvas : Theme.textPrimary
    }

    static func playsLabel(_ count: Int64) -> String {
        "\(FormatSupport.groupedInteger(Int(clamping: count))) \(count == 1 ? "play" : "plays")"
    }
}

/// Native glass tooltip shared by the Home activity plot and heatmap.
@MainActor
final class HomeGlassTooltipView: NSView {
    private let glass: LiquidGlassSurfaceView
    private let primaryLabel = NSTextField(labelWithString: "")
    private let secondaryLabel = NSTextField(labelWithString: "")
    static let padH: CGFloat = 9
    private let padV: CGFloat = 5
    private let lineGap: CGFloat = 1
    private(set) var primaryText = ""
    private(set) var secondaryText = ""
    private(set) var contentSize = CGSize.zero
    private(set) var renderedPrimaryLines: [String] = []
    private(set) var primaryFrameForTesting = NSRect.zero
    static let primaryFont = FontSupport.monospacedDigit(size: 11, weight: .semibold)
    static let secondaryFont = FontSupport.system(size: 10.5, weight: .regular)

    static func textWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
    static func textHeight(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).height)
    }

    init() {
        glass = LiquidGlassSurfaceView(configuration: .init(style: .regular, cornerRadius: 8,
            tintColor: Theme.canvas.withAlphaComponent(0.55), interactive: false, fallbackMaterial: .hudWindow,
            fallbackColor: Theme.surfaceRaised, fallbackBorderColor: Theme.borderStrong, fallbackBorderWidth: 0.75, groupingSpacing: nil))
        super.init(frame: .zero)
        wantsLayer = true; setAccessibilityElement(false)
        addSubview(glass); glass.pin(to: self)
        primaryLabel.font = Self.primaryFont
        primaryLabel.textColor = Theme.textPrimary; primaryLabel.lineBreakMode = .byWordWrapping; primaryLabel.maximumNumberOfLines = 0
        primaryLabel.cell?.wraps = true; primaryLabel.cell?.usesSingleLineMode = false
        secondaryLabel.font = Self.secondaryFont
        secondaryLabel.textColor = Theme.textSecondary; secondaryLabel.lineBreakMode = .byTruncatingTail; secondaryLabel.maximumNumberOfLines = 1
        addSubview(primaryLabel); addSubview(secondaryLabel); isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    var surfaceKind: LiquidGlassSurfaceKind { glass.effectiveSurfaceKind }

    func apply(environment: HomeInteractionEnvironment) {
        let kind = LiquidGlassPolicy.surfaceKind(osSupportsGlass: LiquidGlassPolicy.osSupportsGlass,
            reduceTransparency: environment.reduceTransparency, increaseContrast: environment.increaseContrast,
            forceFallback: LiquidGlassPolicy.environmentForcesFallback())
        if glass.effectiveSurfaceKind != kind { glass.applySurface(kind: kind) }
    }

    private func primaryLines(for primary: String, maxTextWidth: CGFloat) -> [String] {
        if primary.contains("\n") { return primary.components(separatedBy: "\n") }
        let font = Self.primaryFont
        if Self.textWidth(primary, font: font) + 1.5 <= maxTextWidth { return [primary] }
        if let separator = primary.range(of: " · ") {
            let left = String(primary[..<separator.lowerBound]), right = String(primary[separator.upperBound...])
            if Self.textWidth(left, font: font) <= maxTextWidth, Self.textWidth(right, font: font) <= maxTextWidth { return [left, right] }
        }
        var lines: [String] = [], line = ""
        for word in primary.split(separator: " ") {
            let candidate = line.isEmpty ? String(word) : line + " " + word
            if !line.isEmpty, Self.textWidth(candidate, font: font) > maxTextWidth {
                lines.append(line); line = String(word)
            } else { line = candidate }
        }
        if !line.isEmpty { lines.append(line) }
        return lines.isEmpty ? [primary] : lines
    }

    @discardableResult
    func update(primary: String, secondary: String?, maxWidth: CGFloat, environment: HomeInteractionEnvironment) -> CGSize {
        primaryText = primary; secondaryText = secondary ?? ""
        let limit = max(48, maxWidth)
        let maxTextWidth = max(24, limit - Self.padH * 2)
        let font = Self.primaryFont
        renderedPrimaryLines = primaryLines(for: primary, maxTextWidth: maxTextWidth)
        primaryLabel.stringValue = renderedPrimaryLines.joined(separator: "\n")
        secondaryLabel.stringValue = secondaryText
        let pWidth = renderedPrimaryLines.map { Self.textWidth($0, font: font) }.max() ?? 0
        let pHeight = renderedPrimaryLines.reduce(0) { $0 + Self.textHeight($1, font: font) }
            + CGFloat(max(0, renderedPrimaryLines.count - 1)) * lineGap
        let sWidth = secondaryText.isEmpty ? 0 : Self.textWidth(secondaryText, font: Self.secondaryFont)
        let sHeight = secondaryText.isEmpty ? 0 : Self.textHeight(secondaryText, font: Self.secondaryFont)
        contentSize = CGSize(width: ceil(min(max(pWidth, sWidth) + Self.padH * 2 + 2, limit)),
                             height: ceil(pHeight + (secondaryText.isEmpty ? 0 : lineGap + sHeight) + padV * 2))
        setFrameSize(contentSize); layoutLabels()
        apply(environment: environment); isHidden = false
        return contentSize
    }

    private func layoutLabels() {
        let font = Self.primaryFont
        let pHeight = renderedPrimaryLines.reduce(0) { $0 + Self.textHeight($1, font: font) }
            + CGFloat(max(0, renderedPrimaryLines.count - 1)) * lineGap
        // Offset by NSTextFieldCell's 2pt default horizontal padding so measured lines
        // never wrap a trailing token (e.g. "PM") onto a clipped second line.
        primaryFrameForTesting = NSRect(x: Self.padH - 2, y: padV, width: max(0, bounds.width - Self.padH * 2 + 4), height: ceil(pHeight))
        primaryLabel.frame = primaryFrameForTesting
        if secondaryText.isEmpty { secondaryLabel.frame = .zero; return }
        let sHeight = Self.textHeight(secondaryText, font: Self.secondaryFont)
        secondaryLabel.frame = NSRect(x: Self.padH - 2, y: padV + ceil(pHeight) + lineGap, width: max(0, bounds.width - Self.padH * 2 + 4), height: sHeight)
    }

    override func layout() { super.layout(); layoutLabels() }
    func hide() { isHidden = true }
}

/// Hairline 3% white edge glint clipped to rounded, circular, or square artwork.
@MainActor
final class HomeArtworkSheenView: NSView {
    private var cornerStyle: AlbumArtView.CornerStyle = .rounded(radius: 6)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true; translatesAutoresizingMaskIntoConstraints = false; setAccessibilityElement(false)
        layer?.opacity = 0
        if let shape = layer as? CAShapeLayer {
            shape.fillColor = NSColor.clear.cgColor
            shape.lineWidth = 1
            shape.strokeColor = NSColor.white.withAlphaComponent(HomeInteractionMetrics.artworkEdgeGlintWhite).cgColor
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func makeBackingLayer() -> CALayer { CAShapeLayer() }
    func configure(cornerStyle: AlbumArtView.CornerStyle) { self.cornerStyle = cornerStyle; needsLayout = true }

    override func layout() {
        super.layout()
        guard let shape = layer as? CAShapeLayer else { return }
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        switch cornerStyle {
        case .circular: shape.path = CGPath(ellipseIn: rect, transform: nil)
        case .square: shape.path = CGPath(rect: rect, transform: nil)
        case .rounded(let radius):
            let r = max(0, min(radius, min(rect.width, rect.height) * 0.5))
            shape.path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
        }
        shape.strokeColor = resolvedCGColor(NSColor.white.withAlphaComponent(HomeInteractionMetrics.artworkEdgeGlintWhite))
    }

    func setVisible(_ visible: Bool, environment: HomeInteractionEnvironment) {
        guard let layer else { return }
        HomeInteraction.setOpacity(layer, to: visible && !environment.reduceTransparency ? 1 : 0,
            inDuration: 0.16, outDuration: 0.20, curve: .enter, key: "home.sheen",
            environment: environment, windowVisible: window?.isVisible == true)
    }
}
