import AppKit

/// Value-named surface corner-radius tokens. The same numeric value serves
/// different elements, so names carry the value rather than a role.
enum Radius {
    static let r6: CGFloat = 6
    static let r7: CGFloat = 7
    static let r8: CGFloat = 8
    static let r9: CGFloat = 9
    static let r10: CGFloat = 10
    static let r11: CGFloat = 11
    static let r12: CGFloat = 12
    static let r13: CGFloat = 13
    static let r14: CGFloat = 14
    static let r16: CGFloat = 16
    static let r18: CGFloat = 18
}

/// Shared AppKit UI primitives built on `Theme`, `Typography`, and layout helpers.

class AppSurfaceView: NSView {
    var cornerRadius: CGFloat = Radius.r16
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
            layer?.cornerRadius = Radius.r9
        case .secondary:
            setLayerBackground(isEnabled ? Theme.surface : Theme.surfaceSubtle)
            setLayerBorder(Theme.border)
            layer?.borderWidth = 1
            layer?.cornerRadius = Radius.r8
            color = isEnabled ? Theme.raspberryDeep : Theme.textTertiary
        case .quiet:
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
            layer?.cornerRadius = Radius.r7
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
