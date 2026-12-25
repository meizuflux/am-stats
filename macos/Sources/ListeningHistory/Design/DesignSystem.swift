import AppKit
import QuartzCore

/// Shared AppKit UI primitives built on `Theme`, `FontSupport`, and layout helpers.

@MainActor
final class AppMetricTileView: NSView {
    let captionLabel = NSTextField(labelWithString: "")
    let valueLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(labelWithString: "")
    private let stack = NSStackView()
    private let backgroundColor: NSColor
    private let borderColor: NSColor?
    private let captionColor: NSColor
    private let captionFont: NSFont
    private let captionKern: CGFloat
    private let insets: NSEdgeInsets
    private let labelSpacing: CGFloat

    init(caption: String, value: String, detail: String? = nil, cornerRadius: CGFloat = 12,
         backgroundColor: NSColor = Theme.surfaceSubtle.withAlphaComponent(0.72),
         borderColor: NSColor? = nil, captionColor: NSColor = Theme.textTertiary,
         valueColor: NSColor = Theme.textPrimary, detailColor: NSColor = Theme.textSecondary,
         captionFont: NSFont = FontSupport.system(size: 9.5, weight: .semibold),
         captionKern: CGFloat = 0.65,
         valueFont: NSFont = FontSupport.monospacedDigit(size: 20, weight: .semibold),
         detailFont: NSFont = FontSupport.system(size: 10.5, weight: .regular),
         insets: NSEdgeInsets = NSEdgeInsets(top: 11, left: 12, bottom: 10, right: 10),
         labelSpacing: CGFloat = 3) {
        self.backgroundColor = backgroundColor
        self.borderColor = borderColor
        self.captionColor = captionColor
        self.captionFont = captionFont
        self.captionKern = captionKern
        self.insets = insets
        self.labelSpacing = labelSpacing
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = borderColor == nil ? 0 : 0.5
        for label in [captionLabel, valueLabel, detailLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setAccessibilityElement(false)
        }
        valueLabel.font = valueFont
        valueLabel.textColor = valueColor
        detailLabel.font = detailFont
        detailLabel.textColor = detailColor
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = labelSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        stack.addFullWidth(captionLabel)
        stack.addFullWidth(valueLabel)
        stack.addFullWidth(detailLabel)
        stack.setCustomSpacing(2, after: valueLabel)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -insets.bottom)
        ])
        update(caption: caption, value: value, detail: detail)
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(caption: String, value: String, detail: String? = nil,
                attributedDetail: NSAttributedString? = nil, accessibilityLabel: String? = nil) {
        captionLabel.attributedStringValue = NSAttributedString(string: caption.uppercased(), attributes: [
            .font: captionFont, .foregroundColor: captionColor, .kern: captionKern
        ])
        valueLabel.stringValue = value
        if let attributedDetail {
            detailLabel.attributedStringValue = attributedDetail
            detailLabel.isHidden = attributedDetail.length == 0
        } else {
            let text = detail ?? ""
            detailLabel.stringValue = text
            detailLabel.isHidden = text.isEmpty
        }
        if let accessibilityLabel {
            setAccessibilityElement(true)
            setAccessibilityRole(.staticText)
            setAccessibilityLabel(accessibilityLabel)
        }
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        var height = insets.top + insets.bottom + ceil(captionLabel.intrinsicContentSize.height)
            + labelSpacing + ceil(valueLabel.intrinsicContentSize.height)
        if !detailLabel.isHidden { height += 2 + ceil(detailLabel.intrinsicContentSize.height) }
        return NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    func refreshAppearance() {
        setLayerBackground(backgroundColor)
        if let borderColor { setLayerBorder(borderColor) }
    }
}

@MainActor
final class AppBarView: NSView {
    var fraction: CGFloat = 0 { didSet { needsDisplay = true } }
    var barColor: NSColor { didSet { needsDisplay = true } }
    var trackColor: NSColor { didSet { needsDisplay = true } }

    init(barColor: NSColor = Theme.raspberry, trackColor: NSColor = Theme.surfaceSubtle) {
        self.barColor = barColor
        self.trackColor = trackColor
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            Self.draw(in: bounds, fraction: fraction, barColor: barColor, trackColor: trackColor)
        }
    }

    static func draw(in rect: NSRect, fraction: CGFloat, barColor: NSColor, trackColor: NSColor) {
        guard rect.width > 0, rect.height > 0 else { return }
        let radius = rect.height / 2
        trackColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        let clamped = min(1, max(0, fraction))
        guard clamped > 0 else { return }
        let fillRect = NSRect(x: rect.minX, y: rect.minY,
                              width: min(rect.width, max(rect.height, rect.width * clamped)),
                              height: rect.height)
        barColor.setFill()
        NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius).fill()
    }
}

/// Canonical rounded surface used by cards and empty states.
class AppSurfaceView: NSView {
    var cornerRadius: CGFloat = 16
    var fillColor: NSColor = Theme.surface { didSet { apply() } }
    var borderColor: NSColor = Theme.border { didSet { apply() } }
    var borderWidth: CGFloat = 1
    var shadowOpacity: Float = 0.035

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        apply()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        apply()
    }

    private func apply() {
        guard let layer else { return }
        setLayerBackground(fillColor)
        setLayerBorder(borderColor)
        layer.borderWidth = borderWidth
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        layer.shadowColor = Theme.cardShadowColor.cgColor
        layer.shadowOpacity = min(max(shadowOpacity, 0), 1)
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: -2)
        layer.masksToBounds = false
    }

    func refreshAppearance() {
        apply()
    }

    override func layout() {
        super.layout()
        layer?.shadowPath = CGPath(
            roundedRect: bounds,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )
    }
}

/// Source-compatible name for existing tests while production code uses `AppSurfaceView`.
typealias InsightSurfaceView = AppSurfaceView

/// Compatibility aliases used by tests and shared state views; production code uses `Theme` tokens directly.
enum InsightPalette {
    static let ivory = Theme.canvas
    static let surface = Theme.surface
    static let surfaceMuted = Theme.surfaceSubtle
    static let surfaceHover = Theme.surfaceHover
    static let graphite = Theme.textPrimary
    static let secondary = Theme.textSecondary
    static let tertiary = Theme.textTertiary
    static let violetDeep = Theme.raspberryDeep
    static let violetSoft = Theme.raspberryTint
    static let ink = Theme.ink
    static let inkSurface = Theme.inkSurface
    static let inkText = Theme.inkText
    static let inkSecondary = Theme.inkSecondary
    static let inkTertiary = Theme.inkTertiary
}

/// Small capsule label for kinds, partial periods and comparisons.
final class InsightBadgeLabel: NSView {
    private let label = NSTextField(labelWithString: "")
    private let horizontalInset: CGFloat
    private let verticalInset: CGFloat
    private let textColor: NSColor
    private let backgroundColor: NSColor
    private let borderColor: NSColor?

    init(text: String = "", textColor: NSColor = Theme.raspberryDeep,
         background: NSColor = Theme.raspberryTint,
         border: NSColor? = nil,
         font: NSFont = Typography.system(10.5, .semibold),
         horizontalInset: CGFloat = 8, verticalInset: CGFloat = 3.5) {
        self.horizontalInset = horizontalInset
        self.verticalInset = verticalInset
        self.textColor = textColor
        self.backgroundColor = background
        self.borderColor = border
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        if border != nil {
            layer?.borderWidth = 1
        }
        label.stringValue = text
        label.font = font
        label.textColor = textColor
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalInset),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalInset),
            label.topAnchor.constraint(equalTo: topAnchor, constant: verticalInset),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -verticalInset)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    var text: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            invalidateIntrinsicContentSize()
        }
    }

    func refreshAppearance() {
        setLayerBackground(backgroundColor)
        if let borderColor {
            setLayerBorder(borderColor)
        }
        label.textColor = textColor
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }
}

/// Layer-backed rounded button with primary, secondary and quiet styles.
final class InsightActionButton: NSButton {
    enum Style {
        case primary
        case secondary
        case quiet
    }

    let style: Style
    private let symbolName: String?

    override var isEnabled: Bool {
        didSet { applyAppearance() }
    }

    init(title: String, symbolName: String? = nil, style: Style = .primary) {
        self.style = style
        self.symbolName = symbolName
        super.init(frame: .zero)
        self.title = title
        wantsLayer = true
        isBordered = false
        bezelStyle = .inline
        focusRingType = .default
        setButtonType(.momentaryChange)
        layer?.cornerCurve = .continuous
        font = Typography.system(12.5, .semibold)
        if let symbolName {
            image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
            imagePosition = .imageLeading
            imageScaling = .scaleProportionallyDown
            symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        }
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        let height: CGFloat = style == .primary ? 34 : 28
        let extra: CGFloat = style == .quiet ? 14 : 24
        return NSSize(width: max(style == .quiet ? 60 : 72, base.width + extra), height: height)
    }

    func refreshAppearance() {
        applyAppearance()
    }

    private func applyAppearance() {
        let color: NSColor
        switch style {
        case .primary:
            if isEnabled {
                setLayerBackground(Theme.raspberry)
                setLayerBorder(Theme.raspberry)
                color = .white
            } else {
                setLayerBackground(Theme.raspberry.withAlphaComponent(0.35))
                layer?.borderColor = NSColor.clear.cgColor
                color = NSColor.white.withAlphaComponent(0.75)
            }
            layer?.borderWidth = 1
            layer?.cornerRadius = 9
        case .secondary:
            setLayerBackground(isEnabled ? Theme.surface : Theme.surfaceSubtle)
            setLayerBorder(Theme.border)
            layer?.borderWidth = 1
            layer?.cornerRadius = 8
            color = isEnabled ? Theme.raspberryDeep : Theme.textTertiary
        case .quiet:
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
            layer?.cornerRadius = 7
            color = isEnabled ? Theme.raspberry : Theme.textTertiary
        }
        contentTintColor = color
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: font ?? Typography.system(12.5, .semibold),
            .foregroundColor: color
        ])
        alphaValue = isEnabled ? 1 : 0.72
    }

    override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }
}
