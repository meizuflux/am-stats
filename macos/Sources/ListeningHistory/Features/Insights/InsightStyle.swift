import AppKit

/// Compatibility aliases for tests; production code uses `Theme` tokens directly.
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

/// Circular icon-only button used for period stepping.
final class InsightIconButton: NSButton {
    override var isEnabled: Bool {
        didSet { applyAppearance() }
    }

    init(symbolName: String, accessibilityLabel: String, toolTip: String) {
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        bezelStyle = .inline
        setButtonType(.momentaryChange)
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        self.toolTip = toolTip
        setAccessibilityLabel(accessibilityLabel)
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = 14
        layer?.borderWidth = 1
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 28) }

    func refreshAppearance() {
        applyAppearance()
    }

    private func applyAppearance() {
        setLayerBackground(isEnabled ? Theme.surface : Theme.surfaceSubtle)
        setLayerBorder(Theme.border)
        contentTintColor = isEnabled ? Theme.textPrimary : Theme.textTertiary
    }

    override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }
}

/// Shared missing-data state. It always offers the single `just replay`
/// command so the archive and insights can be built together.
final class InsightMissingStateView: MissingStateHostView {
    enum Style {
        case light
        case ink
    }

    static let replayCommand = "just replay"

    let symbolName: String
    private let style: Style

    init(title: String, message: String, symbolName: String = "sparkles", style: Style = .light) {
        self.symbolName = symbolName
        self.style = style
        super.init(
            title: title,
            message: message,
            symbolName: symbolName,
            commandText: Self.replayCommand,
            copyAccessibilityLabel: "Copy replay command"
        )
    }

    required init?(coder: NSCoder) { fatalError() }
}
