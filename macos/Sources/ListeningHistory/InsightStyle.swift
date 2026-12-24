import AppKit

/// Local design tokens for the navigation and Insights surfaces owned by this
/// slice. Kept independent from the chart/theme components so both can evolve.
enum InsightPalette {
    static let ivory = NSColor(hex: 0x141418)
    static let surface = NSColor(hex: 0x1C1C22)
    static let surfaceMuted = NSColor(hex: 0x24242B)
    static let surfaceHover = NSColor(hex: 0x2A2636)
    static let border = NSColor(hex: 0x363640)
    static let borderSubtle = NSColor(hex: 0x2C2C35)

    static let graphite = NSColor(hex: 0xF4F3EF)
    static let secondary = NSColor(hex: 0xB6B4C0)
    static let tertiary = NSColor(hex: 0x9694A2)

    static let violet = NSColor(hex: 0x6C52E8)
    /// Accent ink for text and glyphs (light lavender in dark mode).
    static let violetDeep = NSColor(hex: 0xB9ABFF)
    static let violetSoft = NSColor(hex: 0x2A2442)
    static let violetBorder = NSColor(hex: 0x4A3F78)

    // Replay sits apart on deep ink with warm highlights so its artwork
    // presentation stays consistent with the dark-only shell.
    static let ink = NSColor(hex: 0x0F0E17)
    static let inkSurface = NSColor(hex: 0x191725)
    static let inkBorder = NSColor(hex: 0x2A2739)
    static let inkText = NSColor(hex: 0xF5F2EC)
    static let inkSecondary = NSColor(hex: 0xB1ACC0)
    static let inkTertiary = NSColor(hex: 0x8A85A0)
    static let violetBright = NSColor(hex: 0x9A7BFF)
    static let apricot = NSColor(hex: 0xFFB37A)
    static let coral = NSColor(hex: 0xFF6F7D)
}

enum InsightType {
    static func system(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }

    static func digits(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }
}

/// A rounded surface used by insight cards and empty states.
class InsightSurfaceView: NSView {
    var cornerRadius: CGFloat = 16
    var fillColor: NSColor = InsightPalette.surface { didSet { apply() } }
    var borderColor: NSColor = InsightPalette.border { didSet { apply() } }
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
        layer.shadowOpacity = shadowOpacity == 0 ? 0 : max(0.32, shadowOpacity)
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

/// Small capsule label for kinds, partial periods and comparisons.
final class InsightBadgeLabel: NSView {
    private let label = NSTextField(labelWithString: "")
    private let horizontalInset: CGFloat
    private let verticalInset: CGFloat
    private let textColor: NSColor
    private let backgroundColor: NSColor
    private let borderColor: NSColor?

    init(text: String = "", textColor: NSColor = InsightPalette.violetDeep,
         background: NSColor = InsightPalette.violetSoft,
         border: NSColor? = nil,
         font: NSFont = InsightType.system(10.5, .semibold),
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
        font = InsightType.system(12.5, .semibold)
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
                setLayerBackground(InsightPalette.violet)
                setLayerBorder(InsightPalette.violet)
                color = .white
            } else {
                setLayerBackground(InsightPalette.violet.withAlphaComponent(0.35))
                layer?.borderColor = NSColor.clear.cgColor
                color = NSColor.white.withAlphaComponent(0.75)
            }
            layer?.borderWidth = 1
            layer?.cornerRadius = 9
        case .secondary:
            setLayerBackground(isEnabled ? InsightPalette.surface : InsightPalette.surfaceMuted)
            setLayerBorder(InsightPalette.border)
            layer?.borderWidth = 1
            layer?.cornerRadius = 8
            color = isEnabled ? InsightPalette.violetDeep : InsightPalette.tertiary
        case .quiet:
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
            layer?.cornerRadius = 7
            color = isEnabled ? InsightPalette.violet : InsightPalette.tertiary
        }
        contentTintColor = color
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: font ?? InsightType.system(12.5, .semibold),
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
        setLayerBackground(isEnabled ? InsightPalette.surface : InsightPalette.surfaceMuted)
        setLayerBorder(InsightPalette.border)
        contentTintColor = isEnabled ? InsightPalette.graphite : InsightPalette.tertiary
    }

    override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }
}

/// Menu-backed period picker that keeps the native menu behaviour with a
/// custom quiet surface.
final class InsightPeriodMenuButton: NSButton {
    var onSelect: ((String) -> Void)?
    var menuItems: [InsightPeriodMenuItem] = []
    private var currentTitle = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isBordered = false
        bezelStyle = .inline
        setButtonType(.momentaryChange)
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        refreshAppearance()
        image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        imagePosition = .imageTrailing
        imageScaling = .scaleProportionallyDown
        symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        contentTintColor = InsightPalette.secondary
        target = self
        action = #selector(showMenu)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setTitle(_ title: String) {
        currentTitle = title
        self.title = title
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: InsightType.system(14, .semibold),
            .foregroundColor: InsightPalette.graphite
        ])
        setAccessibilityLabel("Period, \(title)")
        invalidateIntrinsicContentSize()
    }

    func refreshAppearance() {
        setLayerBackground(InsightPalette.surfaceMuted)
        setLayerBorder(InsightPalette.border)
        contentTintColor = InsightPalette.secondary
        if !currentTitle.isEmpty {
            attributedTitle = NSAttributedString(string: currentTitle, attributes: [
                .font: InsightType.system(14, .semibold),
                .foregroundColor: InsightPalette.graphite
            ])
        }
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: max(118, base.width + 24), height: 30)
    }

    @objc private func showMenu() {
        guard onSelect != nil else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in menuItems {
            let menuItem = NSMenuItem(title: item.title, action: #selector(choose(_:)), keyEquivalent: "")
            menuItem.target = self
            menuItem.representedObject = item.key
            menuItem.state = item.selected ? .on : .off
            menu.addItem(menuItem)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard let key = item.representedObject as? String else { return }
        onSelect?(key)
    }

    struct InsightPeriodMenuItem {
        let key: String
        let title: String
        let selected: Bool
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

/// Symbol image view whose frame matches its layout alignment rect so SF Symbol
/// alignment insets cannot push the rendered frame outside its constrained bounds.
private final class MissingStateSymbolView: NSImageView {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
}

/// Shared missing-data state. It always offers the single `just replay`
/// command so the archive and insights can be built together.
final class InsightMissingStateView: NSView {
    enum Style {
        case light
        case ink
    }

    static let replayCommand = "just replay"

    let symbolName: String
    let titleText: String
    let messageText: String
    let commandLabel = NSTextField(labelWithString: InsightMissingStateView.replayCommand)
    private let style: Style
    private let card = InsightSurfaceView()
    private let commandBox = NSView()

    init(title: String, message: String, symbolName: String = "sparkles", style: Style = .light) {
        self.titleText = title
        self.messageText = message
        self.symbolName = symbolName
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = resolvedCGColor(style == .ink ? InsightPalette.ink : InsightPalette.ivory)

        card.translatesAutoresizingMaskIntoConstraints = false
        card.cornerRadius = 20
        if style == .ink {
            card.fillColor = InsightPalette.inkSurface
            card.borderColor = InsightPalette.inkBorder
            card.shadowOpacity = 0
        }
        addSubview(card)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(title). \(message)")

        let icon = MissingStateSymbolView(image: NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)!)
        icon.contentTintColor = style == .ink ? InsightPalette.violetBright : InsightPalette.violet
        icon.symbolConfiguration = .init(pointSize: 22, weight: .semibold)
        icon.imageScaling = .scaleProportionallyDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        let iconContainer = NSView()
        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.addSubview(icon)
        NSLayoutConstraint.activate([
            iconContainer.widthAnchor.constraint(equalToConstant: 29),
            iconContainer.heightAnchor.constraint(equalToConstant: 29),
            icon.leadingAnchor.constraint(equalTo: iconContainer.leadingAnchor),
            icon.trailingAnchor.constraint(equalTo: iconContainer.trailingAnchor),
            icon.topAnchor.constraint(equalTo: iconContainer.topAnchor),
            icon.bottomAnchor.constraint(equalTo: iconContainer.bottomAnchor)
        ])

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = InsightType.system(20, .bold)
        titleLabel.textColor = style == .ink ? InsightPalette.inkText : InsightPalette.graphite
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let detailLabel = NSTextField(wrappingLabelWithString: message)
        detailLabel.font = InsightType.system(13, .regular)
        detailLabel.textColor = style == .ink ? InsightPalette.inkSecondary : InsightPalette.secondary
        detailLabel.maximumNumberOfLines = 0
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        commandBox.wantsLayer = true
        commandBox.layer?.cornerRadius = 10
        commandBox.layer?.cornerCurve = .continuous
        commandBox.layer?.borderWidth = 1
        applyBoxColors()
        commandBox.translatesAutoresizingMaskIntoConstraints = false

        let prompt = NSTextField(labelWithString: "$")
        prompt.font = InsightType.digits(13, .semibold)
        prompt.textColor = style == .ink ? InsightPalette.apricot : InsightPalette.violet
        prompt.translatesAutoresizingMaskIntoConstraints = false

        commandLabel.font = InsightType.digits(13.5, .semibold)
        commandLabel.textColor = style == .ink ? InsightPalette.inkText : InsightPalette.graphite
        commandLabel.isSelectable = true
        commandLabel.setAccessibilityLabel("Run \(InsightMissingStateView.replayCommand)")
        commandLabel.translatesAutoresizingMaskIntoConstraints = false

        commandBox.addSubview(prompt)
        commandBox.addSubview(commandLabel)

        let stack = NSStackView(views: [iconContainer, titleLabel, detailLabel, commandBox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 540),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 32),
            card.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -32),

            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 26),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -26),

            titleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            commandBox.widthAnchor.constraint(equalTo: stack.widthAnchor),
            commandLabel.leadingAnchor.constraint(equalTo: prompt.trailingAnchor, constant: 10),
            commandLabel.trailingAnchor.constraint(lessThanOrEqualTo: commandBox.trailingAnchor, constant: -14),
            commandLabel.centerYAnchor.constraint(equalTo: commandBox.centerYAnchor),
            prompt.leadingAnchor.constraint(equalTo: commandBox.leadingAnchor, constant: 14),
            prompt.centerYAnchor.constraint(equalTo: commandBox.centerYAnchor),
            commandBox.heightAnchor.constraint(equalToConstant: 38)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func applyBoxColors() {
        commandBox.setLayerBackground(style == .ink ? InsightPalette.ink : InsightPalette.violetSoft)
        commandBox.setLayerBorder(style == .ink ? InsightPalette.inkBorder : InsightPalette.violetBorder)
    }

    func refreshAppearance() {
        setLayerBackground(style == .ink ? InsightPalette.ink : InsightPalette.ivory)
        applyBoxColors()
    }

}
