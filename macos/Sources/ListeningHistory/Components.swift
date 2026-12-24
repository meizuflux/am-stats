import AppKit
import QuartzCore

// MARK: - Compact Brand Mark (used in sidebar header)

final class BrandBadgeView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 24, height: 24)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds
        let path = CGPath(roundedRect: rect, cornerWidth: 7, cornerHeight: 7, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()

        let colors = [resolvedCGColor(Theme.raspberry), resolvedCGColor(Theme.raspberryDeepFill)] as CFArray
        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: rect.height),
                end: CGPoint(x: rect.width, y: 0),
                options: []
            )
        }

        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.8)
        ctx.setLineCap(.round)

        let heights: [CGFloat] = [5, 11, 14, 8, 12]
        let spacing: CGFloat = 3.2
        let startX = rect.midX - (CGFloat(heights.count - 1) * spacing) * 0.5
        for (i, h) in heights.enumerated() {
            let x = startX + CGFloat(i) * spacing
            ctx.move(to: CGPoint(x: x, y: rect.midY - h * 0.5))
            ctx.addLine(to: CGPoint(x: x, y: rect.midY + h * 0.5))
        }
        ctx.strokePath()
        ctx.restoreGState()
    }
}

// MARK: - Pill Label

final class PillBadgeView: NSView {
    private let label = NSTextField(labelWithString: "")

    init(text: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75
        applyAppearance()

        label.stringValue = text
        label.font = FontSupport.system(size: 10.5, weight: .semibold)
        label.textColor = Theme.raspberryDeep
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2.5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2.5)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refreshAppearance() {
        applyAppearance()
    }

    private func applyAppearance() {
        let appearance = effectiveAppearance
        layer?.backgroundColor = appearance.resolvedCGColor(Theme.raspberryTint)
        layer?.borderColor = appearance.resolvedCGColor(Theme.raspberryBorder.withAlphaComponent(0.85))
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height * 0.5
    }
}

// MARK: - Active Filter Chip (Clickable NSButton)

final class FilterChipButton: NSButton {
    private var isHovered = false
    private var isPressed = false
    private var trackingArea: NSTrackingArea?
    private var artistTitle: String?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        bezelStyle = .inline
        focusRingType = .exterior
        layer?.cornerCurve = .continuous
        contentTintColor = Theme.raspberryDeep
        toolTip = "Clear artist filter (Esc)"
        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setArtist(_ artist: String) {
        if artistTitle == artist { return }
        artistTitle = artist
        applyTitle()
    }

    private func applyTitle() {
        guard let artistTitle else { return }
        let attr = NSMutableAttributedString(
            string: "\(artistTitle)  ×",
            attributes: [
                .font: FontSupport.system(size: 11.5, weight: .semibold),
                .foregroundColor: Theme.raspberryDeep
            ]
        )
        attributedTitle = attr
        toolTip = "Clear artist filter: \(artistTitle) (Esc)"
        setAccessibilityLabel("Clear artist filter: \(artistTitle)")
        invalidateIntrinsicContentSize()
    }

    func refreshAppearance() {
        updateAppearance()
        contentTintColor = Theme.raspberryDeep
        applyTitle()
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: base.width + 16, height: max(22, base.height + 5))
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height * 0.5
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        Motion.pressFeedback(self, pressed: flag)
    }

    private func updateAppearance() {
        let background: NSColor
        let border: NSColor
        if isPressed {
            background = Theme.raspberryBorder.withAlphaComponent(0.9)
            border = Theme.raspberryDeep.withAlphaComponent(0.55)
        } else if isHovered {
            background = Theme.raspberryTint.withAlphaComponent(0.78)
            border = Theme.raspberryBorder
        } else {
            background = Theme.raspberryTint
            border = Theme.raspberryBorder.withAlphaComponent(0.85)
        }
        let appearance = effectiveAppearance
        layer?.backgroundColor = appearance.resolvedCGColor(background)
        layer?.borderColor = appearance.resolvedCGColor(border)
        layer?.borderWidth = 0.75
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateAppearance()
        super.mouseDown(with: event)
        isPressed = false
        updateAppearance()
    }

    override var focusRingMaskBounds: NSRect {
        bounds.insetBy(dx: 1, dy: 1)
    }

    override func drawFocusRingMask() {
        NSBezierPath(
            roundedRect: focusRingMaskBounds,
            xRadius: focusRingMaskBounds.height * 0.5,
            yRadius: focusRingMaskBounds.height * 0.5
        ).fill()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

// MARK: - Quiet Action Button

final class AccentButton: NSButton {
    var activeStyle = false {
        didSet { if oldValue != activeStyle { updateAppearance() } }
    }

    override var title: String {
        didSet { updateAppearance() }
    }

    override var isEnabled: Bool {
        didSet { if oldValue != isEnabled { updateAppearance() } }
    }

    private var isHovered = false
    private var isPressed = false
    private var trackingArea: NSTrackingArea?

    init(title: String) {
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        focusRingType = .exterior
        self.title = title
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: max(48, base.width + 16), height: 26)
    }

    func refreshAppearance() {
        updateAppearance()
    }

    private func updateAppearance() {
        let appearance = effectiveAppearance
        let color: NSColor
        if isEnabled && activeStyle {
            color = Theme.raspberryDeep
            let highlight = isPressed || isHovered
            let background = isPressed
                ? Theme.raspberryBorder.withAlphaComponent(0.85)
                : highlight ? Theme.raspberryTint.withAlphaComponent(0.78) : Theme.raspberryTint
            layer?.backgroundColor = appearance.resolvedCGColor(background)
            layer?.borderColor = appearance.resolvedCGColor(Theme.raspberryBorder)
            layer?.borderWidth = 0.75
        } else if isEnabled {
            color = Theme.textSecondary
            let background: NSColor = isPressed
                ? Theme.controlSurfacePressed
                : isHovered ? Theme.controlSurfaceHover : NSColor.clear
            layer?.backgroundColor = appearance.resolvedCGColor(background)
            layer?.borderColor = isHovered
                ? appearance.resolvedCGColor(Theme.borderSubtle)
                : NSColor.clear.cgColor
            layer?.borderWidth = isHovered ? 0.5 : 0
        } else {
            color = Theme.textTertiary
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
            layer?.borderColor = nil
        }
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: FontSupport.system(size: 12, weight: activeStyle && isEnabled ? .semibold : .medium),
                .foregroundColor: color
            ]
        )
        invalidateIntrinsicContentSize()
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        Motion.pressFeedback(self, pressed: flag)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateAppearance()
        super.mouseDown(with: event)
        isPressed = false
        updateAppearance()
    }

    override var focusRingMaskBounds: NSRect {
        bounds.insetBy(dx: 1, dy: 1)
    }

    override func drawFocusRingMask() {
        NSBezierPath(
            roundedRect: focusRingMaskBounds,
            xRadius: 7,
            yRadius: 7
        ).fill()
    }

    override func resetCursorRects() {
        if isEnabled {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }
}

// MARK: - Legend Swatch

final class LegendSwatchView: NSView {
    enum Style {
        case solidBar
        case dashedLine
    }

    private let style: Style

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        switch style {
        case .solidBar: return NSSize(width: 8, height: 8)
        case .dashedLine: return NSSize(width: 14, height: 4)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        switch style {
        case .solidBar:
            ctx.setFillColor(Theme.raspberry.cgColor)
            let path = CGPath(roundedRect: bounds, cornerWidth: 2, cornerHeight: 2, transform: nil)
            ctx.addPath(path)
            ctx.fillPath()
        case .dashedLine:
            ctx.setStrokeColor(Theme.raspberryDeep.withAlphaComponent(0.5).cgColor)
            ctx.setLineWidth(1.4)
            ctx.setLineDash(phase: 0, lengths: [3, 2.5])
            ctx.move(to: CGPoint(x: 0, y: bounds.midY))
            ctx.addLine(to: CGPoint(x: bounds.width, y: bounds.midY))
            ctx.strokePath()
        }
    }
}

// MARK: - Borderless Editorial Hero Metric & Quiet Supporting Metrics

final class HeroTotalView: NSView {
    let eyebrowLabel = NSTextField(labelWithString: "")
    let valueLabel = NSTextField(labelWithString: "—")
    let footnoteLabel = NSTextField(labelWithString: "")
    private var currentEyebrow: String?
    private var currentFootnote: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        eyebrowLabel.attributedStringValue = NSAttributedString(
            string: "RECORDED TIME",
            attributes: [
                .font: FontSupport.system(size: 10.5, weight: .semibold),
                .foregroundColor: Theme.textTertiary,
                .kern: 0.9
            ]
        )

        valueLabel.font = FontSupport.editorialHero(size: 52)
        valueLabel.textColor = Theme.textPrimary
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        valueLabel.toolTip = valueLabel.stringValue

        eyebrowLabel.lineBreakMode = .byTruncatingTail
        eyebrowLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        eyebrowLabel.toolTip = eyebrowLabel.stringValue

        footnoteLabel.font = FontSupport.system(size: 12.5, weight: .regular)
        footnoteLabel.textColor = Theme.textSecondary
        footnoteLabel.lineBreakMode = .byTruncatingTail
        footnoteLabel.maximumNumberOfLines = 1
        footnoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [eyebrowLabel, valueLabel, footnoteLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(eyebrow: String? = nil, value: String, footnote: String) {
        let eyebrowText = eyebrow ?? "RECORDED TIME"
        let eyebrowKey = eyebrow == nil ? "\(eyebrowText)|default" : "\(eyebrowText)|accent"
        if currentEyebrow != eyebrowKey {
            currentEyebrow = eyebrowKey
            eyebrowLabel.attributedStringValue = NSAttributedString(
                string: eyebrowText,
                attributes: [
                    .font: FontSupport.system(size: 10.5, weight: .semibold),
                    .foregroundColor: eyebrow == nil ? Theme.textTertiary : Theme.raspberryDeep,
                    .kern: 0.9
                ]
            )
            eyebrowLabel.toolTip = eyebrowText
        }
        if valueLabel.stringValue != value {
            if window?.isVisible == true, !Motion.systemReduceMotion {
                Motion.pulse(valueLabel, from: 0.62, duration: Motion.quick, curve: .enter, key: "heroChange")
            } else {
                Motion.settle(valueLabel)
            }
        }
        if valueLabel.stringValue != value {
            valueLabel.stringValue = value
            valueLabel.toolTip = value
        }
        if currentFootnote != footnote {
            currentFootnote = footnote
            footnoteLabel.stringValue = footnote
            footnoteLabel.toolTip = footnote
        }
    }
}

/// Responsive hero band: side-by-side at wide desktop widths, stacked metric
/// row below the hero total at narrower windows so supporting metadata stays
/// readable instead of truncating into unlabeled fragments.
final class HeroBandView: NSView {
    let heroTotal: HeroTotalView
    let supportRow = NSView()
    let metricArtists: QuietMetricView
    let metricAverage: QuietMetricView
    let metricPeak: QuietMetricView
    private let div1 = HairlineView(axis: .vertical, color: Theme.hairline)
    private let div2 = HairlineView(axis: .vertical, color: Theme.hairline)
    private var wideConstraints: [NSLayoutConstraint] = []
    private var compactConstraints: [NSLayoutConstraint] = []
    private(set) var isCompactLayout = false
    static let compactThreshold: CGFloat = 820

    init(
        heroTotal: HeroTotalView,
        metricArtists: QuietMetricView,
        metricAverage: QuietMetricView,
        metricPeak: QuietMetricView
    ) {
        self.heroTotal = heroTotal
        self.metricArtists = metricArtists
        self.metricAverage = metricAverage
        self.metricPeak = metricPeak
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heroTotal.translatesAutoresizingMaskIntoConstraints = false
        supportRow.translatesAutoresizingMaskIntoConstraints = false
        supportRow.setContentHuggingPriority(.required, for: .vertical)
        heroTotal.setContentHuggingPriority(.required, for: .vertical)
        addSubview(heroTotal)
        addSubview(supportRow)
        for sub in [metricArtists, div1, metricAverage, div2, metricPeak] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            supportRow.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            metricArtists.leadingAnchor.constraint(equalTo: supportRow.leadingAnchor),
            metricArtists.topAnchor.constraint(equalTo: supportRow.topAnchor),
            metricArtists.bottomAnchor.constraint(equalTo: supportRow.bottomAnchor),

            div1.leadingAnchor.constraint(equalTo: metricArtists.trailingAnchor, constant: 22),
            div1.centerYAnchor.constraint(equalTo: supportRow.centerYAnchor),
            div1.heightAnchor.constraint(equalToConstant: 32),

            metricAverage.leadingAnchor.constraint(equalTo: div1.trailingAnchor, constant: 22),
            metricAverage.topAnchor.constraint(equalTo: supportRow.topAnchor),
            metricAverage.bottomAnchor.constraint(equalTo: supportRow.bottomAnchor),

            div2.leadingAnchor.constraint(equalTo: metricAverage.trailingAnchor, constant: 22),
            div2.centerYAnchor.constraint(equalTo: supportRow.centerYAnchor),
            div2.heightAnchor.constraint(equalToConstant: 32),

            metricPeak.leadingAnchor.constraint(equalTo: div2.trailingAnchor, constant: 22),
            metricPeak.trailingAnchor.constraint(equalTo: supportRow.trailingAnchor),
            metricPeak.topAnchor.constraint(equalTo: supportRow.topAnchor),
            metricPeak.bottomAnchor.constraint(equalTo: supportRow.bottomAnchor)
        ])

        wideConstraints = [
            heroTotal.leadingAnchor.constraint(equalTo: leadingAnchor),
            heroTotal.topAnchor.constraint(equalTo: topAnchor),
            heroTotal.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),

            supportRow.trailingAnchor.constraint(equalTo: trailingAnchor),
            supportRow.bottomAnchor.constraint(equalTo: heroTotal.bottomAnchor, constant: -3),
            supportRow.leadingAnchor.constraint(greaterThanOrEqualTo: heroTotal.trailingAnchor, constant: 24),
            supportRow.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            supportRow.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
        ]
        compactConstraints = [
            heroTotal.leadingAnchor.constraint(equalTo: leadingAnchor),
            heroTotal.trailingAnchor.constraint(equalTo: trailingAnchor),
            heroTotal.topAnchor.constraint(equalTo: topAnchor),

            supportRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            supportRow.trailingAnchor.constraint(equalTo: trailingAnchor),
            supportRow.topAnchor.constraint(equalTo: heroTotal.bottomAnchor, constant: 14),
            supportRow.bottomAnchor.constraint(equalTo: bottomAnchor)
        ]
        NSLayoutConstraint.activate(wideConstraints)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let compact = bounds.width < Self.compactThreshold
        if compact != isCompactLayout {
            isCompactLayout = compact
            NSLayoutConstraint.deactivate(compact ? wideConstraints : compactConstraints)
            NSLayoutConstraint.activate(compact ? compactConstraints : wideConstraints)
            superview?.needsLayout = true
        }
    }
}

final class QuietMetricView: NSView {
    let titleLabel = NSTextField(labelWithString: "")
    let valueLabel = NSTextField(labelWithString: "—")
    let suffixLabel = NSTextField(labelWithString: "")
    let footnoteLabel = NSTextField(labelWithString: "")

    init(title: String) {
        super.init(frame: .zero)
        titleLabel.attributedStringValue = NSAttributedString(
            string: title,
            attributes: [
                .font: FontSupport.system(size: 10, weight: .semibold),
                .foregroundColor: Theme.textTertiary,
                .kern: 0.75
            ]
        )
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.toolTip = title

        valueLabel.font = FontSupport.monospacedDigit(size: 20, weight: .semibold)
        valueLabel.textColor = Theme.textPrimary
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        valueLabel.toolTip = valueLabel.stringValue

        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        suffixLabel.font = FontSupport.system(size: 12, weight: .regular)
        suffixLabel.textColor = Theme.textTertiary
        suffixLabel.lineBreakMode = .byTruncatingTail
        suffixLabel.isHidden = true
        suffixLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        suffixLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        footnoteLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        footnoteLabel.textColor = Theme.textSecondary
        footnoteLabel.lineBreakMode = .byTruncatingTail
        footnoteLabel.maximumNumberOfLines = 1
        footnoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let valueRow = NSStackView(views: [valueLabel, suffixLabel])
        valueRow.orientation = .horizontal
        valueRow.alignment = .firstBaseline
        valueRow.spacing = 4

        let stack = NSStackView(views: [titleLabel, valueRow, footnoteLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(value: String, suffix: String? = nil, footnote: String) {
        if valueLabel.stringValue != value {
            valueLabel.stringValue = value
            valueLabel.toolTip = value
        }
        if let suffix, !suffix.isEmpty {
            if suffixLabel.stringValue != suffix {
                suffixLabel.stringValue = suffix
                suffixLabel.toolTip = suffix
            }
            if suffixLabel.isHidden { suffixLabel.isHidden = false }
        } else if !suffixLabel.isHidden {
            suffixLabel.isHidden = true
        }
        if footnoteLabel.stringValue != footnote {
            footnoteLabel.stringValue = footnote
            footnoteLabel.toolTip = footnote
        }
    }
}

/// Thin 1px horizontal or vertical hairline separator.
final class HairlineView: NSView {
    enum Axis { case horizontal, vertical }
    private let axis: Axis
    private let color: NSColor

    init(axis: Axis, color: NSColor = Theme.hairline) {
        self.axis = axis
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        applyAppearance()
        translatesAutoresizingMaskIntoConstraints = false
        if axis == .horizontal {
            heightAnchor.constraint(equalToConstant: 1).isActive = true
        } else {
            widthAnchor.constraint(equalToConstant: 1).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        applyAppearance()
    }

    private func applyAppearance() {
        layer?.backgroundColor = effectiveAppearance.resolvedCGColor(color)
    }
}
