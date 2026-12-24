import AppKit
import QuartzCore

// MARK: - Header Brand Badge

final class BrandBadgeView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.shadowColor = Theme.raspberry.cgColor
        layer?.shadowOpacity = 0.28
        layer?.shadowRadius = 7
        layer?.shadowOffset = CGSize(width: 0, height: -2.5)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 40, height: 40)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds
        let path = CGPath(roundedRect: rect, cornerWidth: 11, cornerHeight: 11, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()

        let colors = [Theme.raspberry.cgColor, Theme.raspberryDeep.cgColor] as CFArray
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

        // Crisp stylized waveform glyph
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(2.4)
        ctx.setLineCap(.round)

        let heights: [CGFloat] = [7, 15, 22, 12, 18, 8]
        let spacing: CGFloat = 4.5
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
        layer?.backgroundColor = Theme.raspberryTint.cgColor
        layer?.borderColor = Theme.raspberryBorder.withAlphaComponent(0.75).cgColor
        layer?.borderWidth = 1.0
        layer?.cornerCurve = .continuous

        label.stringValue = text
        label.font = FontSupport.system(size: 11, weight: .semibold)
        label.textColor = Theme.raspberryDeep
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8.5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8.5),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height * 0.5
    }
}

// MARK: - Active Filter Chip (Clickable NSButton)

final class FilterChipButton: NSButton {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        bezelStyle = .inline
        focusRingType = .default
        layer?.backgroundColor = Theme.raspberryTint.cgColor
        layer?.borderColor = Theme.raspberryBorder.cgColor
        layer?.borderWidth = 1.0
        layer?.cornerCurve = .continuous
        contentTintColor = Theme.raspberryDeep
        toolTip = "Clear artist filter (Esc)"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setArtist(_ artist: String) {
        let attr = NSMutableAttributedString(
            string: "Filter: \(artist)  ×",
            attributes: [
                .font: FontSupport.system(size: 11, weight: .semibold),
                .foregroundColor: Theme.raspberryDeep
            ]
        )
        attributedTitle = attr
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: base.width + 16, height: max(20, base.height + 4))
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height * 0.5
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

// MARK: - Reset / Action Pill Button

final class AccentButton: NSButton {
    var activeStyle = false {
        didSet { updateAppearance() }
    }

    override var isEnabled: Bool {
        didSet { updateAppearance() }
    }

    init(title: String) {
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        self.title = title
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0
        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: max(62, base.width + 22), height: 28)
    }

    private func updateAppearance() {
        let color: NSColor
        if isEnabled && activeStyle {
            layer?.backgroundColor = Theme.raspberryTint.cgColor
            layer?.borderColor = Theme.raspberryBorder.cgColor
            color = Theme.raspberryDeep
        } else if isEnabled {
            layer?.backgroundColor = Theme.surface.cgColor
            layer?.borderColor = Theme.border.cgColor
            color = Theme.textSecondary
        } else {
            layer?.backgroundColor = Theme.surfaceSubtle.withAlphaComponent(0.6).cgColor
            layer?.borderColor = Theme.borderSubtle.cgColor
            color = Theme.textTertiary
        }
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: FontSupport.system(size: 12, weight: .semibold),
                .foregroundColor: color
            ]
        )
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
        case .solidBar: return NSSize(width: 9, height: 9)
        case .dashedLine: return NSSize(width: 16, height: 4)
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
            ctx.setStrokeColor(Theme.raspberryDeep.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [3.5, 2.5])
            ctx.move(to: CGPoint(x: 0, y: bounds.midY))
            ctx.addLine(to: CGPoint(x: bounds.width, y: bounds.midY))
            ctx.strokePath()
        }
    }
}

// MARK: - KPI Card

final class KpiCardView: NSView {
    private let card = CardView()
    private let dotView = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let suffixLabel = NSTextField(labelWithString: "")
    private let footnoteLabel = NSTextField(labelWithString: "")

    init(title: String, accent: Bool) {
        super.init(frame: .zero)
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        dotView.wantsLayer = true
        dotView.layer?.backgroundColor = Theme.raspberry.cgColor
        dotView.layer?.cornerRadius = 3
        dotView.isHidden = !accent
        dotView.translatesAutoresizingMaskIntoConstraints = false

        let trackedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: FontSupport.system(size: 10.5, weight: .semibold),
                .foregroundColor: accent ? Theme.raspberryDeep : Theme.textTertiary,
                .kern: 0.65
            ]
        )
        titleLabel.attributedStringValue = trackedTitle

        valueLabel.font = FontSupport.monospacedDigit(size: 26, weight: .semibold)
        valueLabel.textColor = accent ? Theme.raspberry : Theme.textPrimary

        suffixLabel.font = FontSupport.monospacedDigit(size: 13, weight: .medium)
        suffixLabel.textColor = Theme.textTertiary
        suffixLabel.isHidden = true

        footnoteLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        footnoteLabel.textColor = Theme.textSecondary
        footnoteLabel.lineBreakMode = .byTruncatingTail

        let headerRow = NSStackView(views: accent ? [dotView, titleLabel] : [titleLabel])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 6

        let valueRow = NSStackView(views: [valueLabel, suffixLabel])
        valueRow.orientation = .horizontal
        valueRow.alignment = .firstBaseline
        valueRow.spacing = 5

        let stack = NSStackView(views: [headerRow, valueRow, footnoteLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),

            dotView.widthAnchor.constraint(equalToConstant: 6),
            dotView.heightAnchor.constraint(equalToConstant: 6),

            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 13),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -13)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(value: String, suffix: String? = nil, footnote: String) {
        if window?.isVisible == true, valueLabel.stringValue != value,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            valueLabel.wantsLayer = true
            let reveal = CABasicAnimation(keyPath: "transform.translation.y")
            reveal.fromValue = -4
            reveal.toValue = 0
            reveal.duration = 0.18
            reveal.timingFunction = CAMediaTimingFunction(name: .easeOut)
            valueLabel.layer?.add(reveal, forKey: "metricChange")
        }
        valueLabel.stringValue = value
        if let suffix, !suffix.isEmpty {
            suffixLabel.stringValue = suffix
            suffixLabel.isHidden = false
        } else {
            suffixLabel.isHidden = true
        }
        footnoteLabel.stringValue = footnote
    }
}

