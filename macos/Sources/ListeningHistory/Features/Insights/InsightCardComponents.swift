import AppKit
import QuartzCore

/// Local dark music-red/graphite tokens for the editorial insight cards.
enum InsightCardTone {
    static let ink = InsightPalette.graphite
    static let secondary = NSColor(hex: 0xB3B3B8)
    static let tertiary = NSColor(hex: 0x9C9CA2)
    static let hairline = NSColor(hex: 0x303034)
    static let track = NSColor(hex: 0x2A2A2D)
    static let tileFill = NSColor(hex: 0x28282B)
    static let tileBorder = NSColor(hex: 0x303034)
    static let accent = InsightPalette.violet
    static let accentBright = NSColor(hex: 0xFF899C)
    static let accentDeep = InsightPalette.violetDeep
    static let accentSoft = InsightPalette.violetSoft
    static let accentBorder = InsightPalette.violetBorder
    static let positiveInk = NSColor(hex: 0x7FE0B0)
    static let positiveFill = NSColor(hex: 0x17352B)
    static let negativeInk = NSColor(hex: 0xFF9A8C)
    static let negativeFill = NSColor(hex: 0x3A1F24)
    static let neutralFill = NSColor(hex: 0x2C2C30)
    static let mutedBar = NSColor(hex: 0x7E7E86)
    static let softBar = NSColor(hex: 0xB34A5C)
    static let apricot = InsightPalette.apricot
    static let coral = InsightPalette.coral
    static let rose = NSColor(hex: 0xF58EA8)
    static let teal = NSColor(hex: 0x7FD8D0)
    static let sage = NSColor(hex: 0xA7D8A0)

    static let segmentPalette: [NSColor] = [
        accentBright, apricot, teal, rose, sage, NSColor(hex: 0x9CC4FF), mutedBar,
    ]

    static func foreground(for direction: String?) -> NSColor {
        switch InsightPresentationPayload.normalizedDirection(direction) {
        case "up": return positiveInk
        case "down": return negativeInk
        default: return accentDeep
        }
    }

    static func background(for direction: String?) -> NSColor {
        switch InsightPresentationPayload.normalizedDirection(direction) {
        case "up": return positiveFill
        case "down": return negativeFill
        default: return accentSoft
        }
    }
}

private func truncated(_ text: String, font: NSFont, color: NSColor) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    return NSAttributedString(string: text, attributes: [
        .font: font, .foregroundColor: color, .paragraphStyle: style,
    ])
}

private func rightAligned(_ text: String, font: NSFont, color: NSColor) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.alignment = .right
    style.lineBreakMode = .byTruncatingTail
    return NSAttributedString(string: text, attributes: [
        .font: font, .foregroundColor: color, .paragraphStyle: style,
    ])
}

private func drawText(_ text: NSAttributedString, in rect: NSRect) {
    text.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
}

// MARK: - Delta pill

final class InsightDeltaPill: NSView {
    enum Style {
        case inline
        case hero
    }

    private let iconView = NSImageView()
    private let valueLabel = NSTextField(labelWithString: "")
    private let stack = NSStackView()
    private let style: Style
    let direction: String
    private var hPad: CGFloat { style == .hero ? 13 : 7 }
    private var vPad: CGFloat { style == .hero ? 8 : 3.5 }

    init(text: String, direction: String?, style: Style = .inline, caption: String? = nil) {
        self.style = style
        self.direction = InsightPresentationPayload.normalizedDirection(direction)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        let isHero = style == .hero
        let tint = InsightCardTone.foreground(for: direction)
        iconView.image = NSImage(systemSymbolName: arrowSymbol(for: self.direction), accessibilityDescription: nil)
        iconView.contentTintColor = tint
        iconView.symbolConfiguration = .init(pointSize: isHero ? 14 : 9.5, weight: .bold)
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.widthAnchor.constraint(equalToConstant: isHero ? 18 : 11).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: isHero ? 18 : 11).isActive = true

        valueLabel.stringValue = text
        valueLabel.font = InsightType.digits(isHero ? 26 : 11, .bold)
        valueLabel.textColor = tint
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = isHero ? 7 : 4
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(valueLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: hPad),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -hPad),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: vPad),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -vPad),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        let spokenDirection = InsightPresentation.directionAccessibilityLabel(direction)
        var spoken = "\(text), \(spokenDirection)"
        if let caption, !caption.isEmpty { spoken += ", \(caption)" }
        setAccessibilityLabel(spoken)
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func arrowSymbol(for direction: String) -> String {
        switch direction {
        case "up": return "arrow.up.right"
        case "down": return "arrow.down.right"
        default: return "arrow.right"
        }
    }

    var text: String { valueLabel.stringValue }

    override var intrinsicContentSize: NSSize {
        let fit = stack.fittingSize
        return NSSize(width: ceil(fit.width + hPad * 2), height: ceil(fit.height + vPad * 2))
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = style == .hero ? 12 : bounds.height / 2
    }

    func refreshAppearance() {
        applyColors()
    }

    private func applyColors() {
        setLayerBackground(InsightCardTone.background(for: direction))
        setLayerBorder(InsightCardTone.foreground(for: direction).withAlphaComponent(0.35))
    }
}

// MARK: - Hero stat block

final class InsightStatHeroView: NSView {
    private let valueLabel = NSTextField(labelWithString: "")
    private let captionLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")

    init(value: String, label: String, caption: String?) {
        super.init(frame: .zero)
        valueLabel.stringValue = value
        valueLabel.font = InsightType.digits(27, .bold)
        valueLabel.textColor = InsightCardTone.ink
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.maximumNumberOfLines = 1
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        captionLabel.stringValue = label
        captionLabel.font = InsightType.system(11.5, .medium)
        captionLabel.textColor = InsightCardTone.secondary
        captionLabel.maximumNumberOfLines = 2
        captionLabel.lineBreakMode = .byWordWrapping
        captionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        detailLabel.stringValue = caption ?? ""
        detailLabel.font = InsightType.system(11, .regular)
        detailLabel.textColor = InsightCardTone.tertiary
        detailLabel.maximumNumberOfLines = 2
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.isHidden = (caption ?? "").isEmpty
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [valueLabel, captionLabel, detailLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.setCustomSpacing(5, after: captionLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            valueLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            captionLabel.widthAnchor.constraint(equalTo: widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: widthAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(label): \(value)\(caption.map { ", \($0)" } ?? "")")
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Metric tile

final class InsightMetricTile: NSView {
    private let tileView: AppMetricTileView
    let metric: InsightMetric

    init(metric: InsightMetric) {
        self.metric = metric
        let captionText = metric.caption ?? ""
        let deltaText = metric.deltaText ?? ""
        let tint = InsightCardTone.foreground(for: metric.direction)
        let sub = NSMutableAttributedString()
        if !deltaText.isEmpty {
            let arrow = metric.direction == "up" ? "▲ " : (metric.direction == "down" ? "▼ " : "• ")
            sub.append(NSAttributedString(string: "\(arrow)\(deltaText)", attributes: [
                .font: InsightType.digits(10, .semibold),
                .foregroundColor: tint,
            ]))
            if !captionText.isEmpty {
                sub.append(NSAttributedString(string: "  \(captionText)", attributes: [
                    .font: InsightType.system(10.5, .regular),
                    .foregroundColor: InsightCardTone.secondary,
                ]))
            }
        } else if !captionText.isEmpty {
            sub.append(NSAttributedString(string: captionText, attributes: [
                .font: InsightType.system(10.5, .regular),
                .foregroundColor: InsightCardTone.secondary,
            ]))
        }

        let tile = AppMetricTileView(
            caption: metric.label ?? "",
            value: metric.value ?? "",
            cornerRadius: 10,
            backgroundColor: InsightCardTone.tileFill,
            borderColor: InsightCardTone.tileBorder,
            captionColor: InsightCardTone.tertiary,
            valueColor: InsightCardTone.ink,
            detailColor: InsightCardTone.secondary,
            captionFont: InsightType.system(9, .semibold),
            captionKern: 0.55,
            valueFont: InsightType.digits(17.5, .semibold),
            detailFont: InsightType.system(10.5, .regular),
            insets: NSEdgeInsets(top: 9, left: 10, bottom: 9, right: 10),
            labelSpacing: 2
        )
        tile.update(caption: metric.label ?? "", value: metric.value ?? "", attributedDetail: sub)
        tile.setAccessibilityElement(false)
        self.tileView = tile
        super.init(frame: .zero)
        tile.pin(to: self)

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        var spoken = "\(metric.label ?? ""): \(metric.value ?? "")"
        if !deltaText.isEmpty { spoken += ", \(metric.direction == "up" ? "up" : (metric.direction == "down" ? "down" : "unchanged")) \(deltaText)" }
        if !captionText.isEmpty { spoken += ", \(captionText)" }
        setAccessibilityLabel(spoken)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        tileView.intrinsicContentSize
    }

    func refreshAppearance() {
        tileView.refreshAppearance()
    }
}

// MARK: - Bars

final class InsightBarRowView: NSView {
    private let title: String
    private let valueText: String
    private let detail: String?
    private let fraction: Double
    private let emphasis: Bool
    private let barColor: NSColor

    override var isFlipped: Bool { true }

    init(title: String, valueText: String, fraction: Double, detail: String? = nil, emphasis: Bool = false, barColor: NSColor? = nil) {
        self.title = title
        self.valueText = valueText
        self.detail = detail
        self.fraction = min(1, max(0, fraction))
        self.emphasis = emphasis
        self.barColor = barColor ?? (emphasis ? InsightCardTone.accentBright : InsightCardTone.softBar)
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        var spoken = "\(title): \(valueText)"
        if let detail, !detail.isEmpty { spoken += ", \(detail)" }
        setAccessibilityLabel(spoken)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: (detail?.isEmpty == false) ? 44 : 30)
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        guard w > 4 else { return }
        let valueFont = InsightType.digits(12, .semibold)
        let valueAttr = rightAligned(valueText, font: valueFont, color: InsightCardTone.ink)
        let valueW = min(w * 0.4, ceil(valueAttr.size().width) + 2)
        drawText(valueAttr, in: NSRect(x: w - valueW, y: 0, width: valueW, height: 16))
        let titleFont = InsightType.system(12, emphasis ? .semibold : .medium)
        let titleAttr = truncated(title, font: titleFont, color: emphasis ? InsightCardTone.ink : InsightCardTone.secondary)
        drawText(titleAttr, in: NSRect(x: 0, y: 0, width: max(0, w - valueW - 8), height: 16))

        let trackRect = NSRect(x: 0, y: 19, width: w, height: 8)
        AppBarView.draw(in: trackRect, fraction: CGFloat(fraction), barColor: barColor, trackColor: InsightCardTone.track)
        if let detail, !detail.isEmpty {
            let detailAttr = truncated(detail, font: InsightType.system(10.5, .regular), color: InsightCardTone.tertiary)
            drawText(detailAttr, in: NSRect(x: 0, y: 31, width: w, height: 12))
        }
    }
}

final class InsightComparisonBarsView: NSStackView {
    init(comparison: InsightComparison) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        let current = comparison.current
        let prior = comparison.prior
        let maxValue = max(current?.value ?? 0, prior?.value ?? 0, 0.0001)
        if let current {
            let row = InsightBarRowView(
                title: current.label ?? "Current",
                valueText: current.valueText ?? "",
                fraction: (current.value ?? 0) / maxValue,
                emphasis: true,
                barColor: InsightCardTone.accentBright
            )
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        if let prior {
            let row = InsightBarRowView(
                title: prior.label ?? "Prior",
                valueText: prior.valueText ?? "",
                fraction: (prior.value ?? 0) / maxValue,
                emphasis: false,
                barColor: InsightCardTone.mutedBar
            )
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(current?.label ?? "Current") \(current?.valueText ?? "") compared with \(prior?.label ?? "prior") \(prior?.valueText ?? "")")
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class InsightBarsView: NSStackView {
    init(bars: [InsightVisualBar]) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        for bar in bars {
            let row = InsightBarRowView(
                title: bar.label ?? "",
                valueText: bar.valueText ?? "",
                fraction: bar.fraction ?? 0,
                detail: bar.detail,
                emphasis: bar.emphasis ?? false
            )
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(bars.map { "\($0.label ?? ""): \($0.valueText ?? "")" }.joined(separator: ", "))
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Share visual

final class InsightSegmentedBarView: NSView {
    private let fractions: [(Double, NSColor)]

    override var isFlipped: Bool { true }

    init(segments: [InsightVisualSegment]) {
        let total = max(0.0001, segments.reduce(0) { $0 + max(0, $1.fraction ?? 0) })
        var built: [(Double, NSColor)] = []
        for (index, segment) in segments.enumerated() {
            let fraction = max(0, segment.fraction ?? 0)
            guard fraction > 0 else { continue }
            let color: NSColor
            if let tone = segment.tone?.lowercased(), tone == "weekend" {
                color = InsightCardTone.apricot
            } else if segments.count >= 3 && segment.label == "Everyone else" {
                color = InsightCardTone.mutedBar
            } else if segments.count <= 2 && segment.emphasis == true {
                color = InsightCardTone.accentBright
            } else if segments.count == 2 && (segment.emphasis != true) {
                color = InsightCardTone.mutedBar
            } else {
                color = InsightCardTone.segmentPalette[index % InsightCardTone.segmentPalette.count]
            }
            built.append((min(1, fraction / total), color))
        }
        fractions = built
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Share breakdown")
        setAccessibilityValue(segments.map { "\($0.label ?? ""): \($0.valueText ?? "")" }.joined(separator: ", "))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 14) }

    override func draw(_ dirtyRect: NSRect) {
        let trackPath = NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7)
        InsightCardTone.track.setFill()
        trackPath.fill()
        guard !fractions.isEmpty, bounds.width > 4 else { return }
        NSGraphicsContext.saveGraphicsState()
        trackPath.addClip()
        var x: CGFloat = 0
        let gap: CGFloat = fractions.count > 1 ? 2 : 0
        for (index, item) in fractions.enumerated() {
            let rawWidth = bounds.width * CGFloat(item.0)
            let width = max(index == fractions.count - 1 ? 0 : 3, rawWidth - (index == fractions.count - 1 ? 0 : gap))
            let rect = NSRect(x: x, y: 0, width: min(width, bounds.maxX - x), height: bounds.height)
            if rect.width > 0 {
                item.1.setFill()
                NSBezierPath(roundedRect: rect, xRadius: fractions.count > 1 ? 3 : 7, yRadius: fractions.count > 1 ? 3 : 7).fill()
            }
            x += rawWidth
            if x >= bounds.maxX { break }
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

final class InsightLegendRowView: NSView {
    private let label: String
    private let valueText: String
    private let detail: String?
    private let color: NSColor
    private let emphasized: Bool

    override var isFlipped: Bool { true }

    init(label: String, valueText: String, detail: String?, color: NSColor, emphasized: Bool) {
        self.label = label
        self.valueText = valueText
        self.detail = detail
        self.color = color
        self.emphasized = emphasized
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        var spoken = "\(label): \(valueText)"
        if let detail, !detail.isEmpty { spoken += ", \(detail)" }
        setAccessibilityLabel(spoken)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: (detail?.isEmpty == false) ? 30 : 20)
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        let dotSize: CGFloat = 8
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: 1, y: 5, width: dotSize, height: dotSize)).fill()
        let valueFont = InsightType.digits(11.5, .semibold)
        let valueAttr = rightAligned(valueText, font: valueFont, color: InsightCardTone.ink)
        let valueW = min(w * 0.35, ceil(valueAttr.size().width) + 2)
        drawText(valueAttr, in: NSRect(x: w - valueW, y: 1, width: valueW, height: 15))
        let labelAttr = truncated(label, font: InsightType.system(11.5, emphasized ? .semibold : .medium), color: emphasized ? InsightCardTone.ink : InsightCardTone.secondary)
        drawText(labelAttr, in: NSRect(x: 16, y: 1, width: max(0, w - 16 - valueW - 8), height: 15))
        if let detail, !detail.isEmpty {
            let detailAttr = truncated(detail, font: InsightType.system(10, .regular), color: InsightCardTone.tertiary)
            drawText(detailAttr, in: NSRect(x: 16, y: 16, width: max(0, w - 16), height: 12))
        }
    }
}

final class InsightShareView: NSView {
    init(segments: [InsightVisualSegment]) {
        super.init(frame: .zero)
        let bar = InsightSegmentedBarView(segments: segments)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 14).isActive = true
        let legend = NSStackView()
        legend.orientation = .vertical
        legend.alignment = .leading
        legend.spacing = 3
        legend.translatesAutoresizingMaskIntoConstraints = false
        for (index, segment) in segments.enumerated() {
            let color: NSColor
            if segments.count >= 3 && segment.label == "Everyone else" {
                color = InsightCardTone.mutedBar
            } else if segments.count <= 2 && segment.emphasis == true {
                color = InsightCardTone.accentBright
            } else if segments.count == 2 && segment.emphasis != true {
                color = InsightCardTone.mutedBar
            } else {
                color = InsightCardTone.segmentPalette[index % InsightCardTone.segmentPalette.count]
            }
            let row = InsightLegendRowView(
                label: segment.label ?? "",
                valueText: segment.valueText ?? "",
                detail: segment.detail,
                color: color,
                emphasized: segment.emphasis == true
            )
            legend.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: legend.widthAnchor).isActive = true
        }
        let stack = NSStackView(views: [bar, legend])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            legend.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Day strip

final class InsightDayStripView: NSView {
    private let days: [InsightVisualDay]
    private let caption: String?

    override var isFlipped: Bool { true }

    init(days: [InsightVisualDay], caption: String? = nil) {
        self.days = days
        self.caption = caption
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel((caption?.isEmpty == false ? caption! : "Daily listening") + ": " + days.map { "\($0.label ?? ""): \($0.valueText ?? "")" }.joined(separator: ", "))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 108) }

    override func draw(_ dirtyRect: NSRect) {
        let count = days.count
        guard count > 0, bounds.width > 4 else { return }
        let colWidth = bounds.width / CGFloat(count)
        let barWidth = min(28, max(4, colWidth - 8))
        let valueY: CGFloat = 0
        let barTop: CGFloat = 15
        let barHeight: CGFloat = 64
        let labelY: CGFloat = 85
        let showValues = colWidth >= 30
        let valueFont = InsightType.digits(9, .medium)
        for (index, day) in days.enumerated() {
            let centerX = CGFloat(index) * colWidth + colWidth * 0.5
            let x = centerX - barWidth * 0.5
            let fraction = min(1, max(0, day.fraction ?? 0))
            let isWeekend = day.tone?.lowercased() == "weekend"
            let emphasized = (day.emphasis ?? false) || isWeekend
            let fillColor: NSColor
            if isWeekend {
                fillColor = InsightCardTone.apricot
            } else if revealed(day) {
                fillColor = InsightCardTone.accentBright
            } else {
                fillColor = InsightCardTone.softBar
            }
            if showValues || day.emphasis == true {
                let valueText = day.valueText ?? ""
                if !valueText.isEmpty {
                    let style = NSMutableParagraphStyle()
                    style.alignment = .center
                    style.lineBreakMode = .byTruncatingTail
                    let centered = NSAttributedString(string: valueText, attributes: [
                        .font: valueFont,
                        .foregroundColor: emphasized ? InsightCardTone.ink : InsightCardTone.tertiary,
                        .paragraphStyle: style,
                    ])
                    drawText(centered, in: NSRect(x: centerX - colWidth * 0.5, y: valueY, width: colWidth, height: 12))
                }
            }
            let trackRect = NSRect(x: x, y: barTop, width: barWidth, height: barHeight)
            InsightCardTone.track.setFill()
            NSBezierPath(roundedRect: trackRect, xRadius: barWidth * 0.35, yRadius: barWidth * 0.35).fill()
            if fraction > 0 {
                let fillHeight = max(3, barHeight * CGFloat(fraction))
                let fillRect = NSRect(x: x, y: barTop + barHeight - fillHeight, width: barWidth, height: fillHeight)
                fillColor.setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: min(4, barWidth * 0.35), yRadius: min(4, barWidth * 0.35)).fill()
            }
            let labelStyle = NSMutableParagraphStyle()
            labelStyle.alignment = .center
            labelStyle.lineBreakMode = .byTruncatingTail
            let labelAttr = NSAttributedString(string: day.label ?? "", attributes: [
                .font: InsightType.system(count > 10 ? 9 : 10, emphasized ? .semibold : .medium),
                .foregroundColor: emphasized ? InsightCardTone.ink : InsightCardTone.tertiary,
                .paragraphStyle: labelStyle,
            ])
            drawText(labelAttr, in: NSRect(x: centerX - colWidth * 0.5, y: labelY, width: colWidth, height: 14))
        }
    }

    private func revealed(_ day: InsightVisualDay) -> Bool {
        (day.emphasis ?? false)
    }
}

// MARK: - Movement rows

final class InsightMovementRowView: NSView {
    private let row: InsightVisualMovement

    override var isFlipped: Bool { true }

    init(row: InsightVisualMovement) {
        self.row = row
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        var spoken = "\(row.label ?? ""), \(row.fromText ?? "") to \(row.toText ?? ""), \(InsightPresentation.directionAccessibilityLabel(row.direction))"
        if let detail = row.detail, !detail.isEmpty { spoken += ", \(detail)" }
        setAccessibilityLabel(spoken)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 38) }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        let transition = "\(row.fromText ?? "")  →  \(row.toText ?? "")"
        let transitionFont = InsightType.digits(12, .semibold)
        let transitionColor = InsightCardTone.foreground(for: row.direction)
        let transitionAttr = rightAligned(transition, font: transitionFont, color: transitionColor)
        let transitionW = min(w * 0.4, ceil(transitionAttr.size().width) + 4)
        drawText(transitionAttr, in: NSRect(x: w - transitionW, y: 1, width: transitionW, height: 16))
        drawText(
            truncated(row.label ?? "", font: InsightType.system(12.5, .semibold), color: InsightCardTone.ink),
            in: NSRect(x: 0, y: 1, width: max(0, w - transitionW - 8), height: 16)
        )
        if let detail = row.detail, !detail.isEmpty {
            drawText(
                truncated(detail, font: InsightType.system(10.5, .regular), color: InsightCardTone.tertiary),
                in: NSRect(x: 0, y: 20, width: w, height: 12)
            )
        }
    }
}

final class InsightMovementRowsView: NSStackView {
    init(rows: [InsightVisualMovement]) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 4
        for row in rows {
            let view = InsightMovementRowView(row: row)
            addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Artist mover row

final class InsightArtistMoverRowView: NSView {
    private let mover: InsightArtistMover
    private let maxShare: Double
    var onOpenArtist: ((MusicRoute) -> Void)?
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(mover: InsightArtistMover, maxShare: Double, onOpenArtist: ((MusicRoute) -> Void)? = nil) {
        self.mover = mover
        self.maxShare = max(0.0001, maxShare)
        self.onOpenArtist = onOpenArtist
        super.init(frame: .zero)
        let clickable = onOpenArtist != nil && MusicRoute.artistLink(mover.name) != nil
        setAccessibilityElement(true)
        setAccessibilityRole(clickable ? .button : .group)
        setAccessibilityLabel(Self.spokenLabel(for: mover))
        if clickable, let name = mover.name {
            setAccessibilityHelp("Open artist page for \(name)")
            toolTip = "Open artist page for \(name)"
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        guard onOpenArtist != nil, MusicRoute.artistLink(mover.name) != nil else { return }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        NSCursor.pointingHand.push()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        if isHovered {
            isHovered = false
            NSCursor.pop()
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard bounds.contains(local), let route = MusicRoute.artistLink(mover.name), let onOpenArtist else {
            super.mouseUp(with: event)
            return
        }
        onOpenArtist(route)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let route = MusicRoute.artistLink(mover.name), let onOpenArtist else { return false }
        onOpenArtist(route)
        return true
    }

    static func spokenLabel(for mover: InsightArtistMover) -> String {
        let status = mover.status ?? "steady"
        var parts: [String] = [mover.name ?? ""]
        switch status {
        case "top": parts.append("top artist")
        case "new": parts.append("new to the top list")
        case "dropped": parts.append("left the top list")
        case "up": parts.append("moved up")
        case "down": parts.append("moved down")
        default: parts.append("held steady")
        }
        if let rankText = mover.rankText, !rankText.isEmpty { parts.append(rankText) }
        if let shareText = mover.shareText, !shareText.isEmpty { parts.append("share \(shareText)") }
        if let timeText = mover.timeText, !timeText.isEmpty { parts.append(timeText) }
        return parts.joined(separator: ", ")
    }

    private var statusColor: NSColor {
        switch mover.status ?? "steady" {
        case "up": return InsightCardTone.positiveInk
        case "down", "dropped": return InsightCardTone.negativeInk
        case "new": return InsightCardTone.apricot
        case "top": return InsightCardTone.accentDeep
        default: return InsightCardTone.secondary
        }
    }

    private var topRightText: String {
        let status = mover.status ?? "steady"
        if status == "top" {
            return mover.currentRank.map { "#\($0) top" } ?? "top"
        }
        if let deltaText = mover.deltaText, !deltaText.isEmpty { return deltaText }
        return mover.shareText ?? ""
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 56) }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        guard w > 8 else { return }
        let rightText = topRightText
        let rightFont = InsightType.digits(11, .semibold)
        let rightAttr = rightAligned(rightText, font: rightFont, color: statusColor)
        let rightW = min(w * 0.42, ceil(rightAttr.size().width) + 4)
        drawText(rightAttr, in: NSRect(x: w - rightW, y: 1, width: rightW, height: 15))
        let clickable = onOpenArtist != nil && MusicRoute.artistLink(mover.name) != nil
        let nameColor = isHovered && clickable ? InsightCardTone.accentDeep : InsightCardTone.ink
        let nameMaxW = max(0, w - rightW - (clickable ? 20 : 8))
        let nameAttr = truncated(mover.name ?? "", font: InsightType.system(12.5, .semibold), color: nameColor)
        drawText(nameAttr, in: NSRect(x: 0, y: 1, width: nameMaxW, height: 16))
        if clickable,
           let chevron = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
               .withSymbolConfiguration(
                   NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
                       .applying(.init(paletteColors: [isHovered ? InsightCardTone.accentDeep : InsightCardTone.tertiary]))
               ) {
            let chevronX = min(nameMaxW + 3, ceil(nameAttr.size().width) + 4)
            chevron.draw(in: NSRect(x: chevronX, y: 4, width: 9, height: 10))
        }

        // Paired share bars: prior on top (muted), current below (accent).
        let priorFrac = min(1, max(0, (mover.priorShare ?? 0) / maxShare))
        let currentFrac = min(1, max(0, (mover.currentShare ?? 0) / maxShare))
        let barX: CGFloat = 0
        let barW = w
        if mover.priorShare != nil {
            InsightCardTone.track.setFill()
            NSBezierPath(roundedRect: NSRect(x: barX, y: 22, width: barW, height: 5), xRadius: 2.5, yRadius: 2.5).fill()
            if priorFrac > 0 {
                InsightCardTone.mutedBar.setFill()
                NSBezierPath(roundedRect: NSRect(x: barX, y: 22, width: min(barW, max(4, barW * CGFloat(priorFrac))), height: 5), xRadius: 2.5, yRadius: 2.5).fill()
            }
        }
        if mover.currentShare != nil {
            InsightCardTone.track.setFill()
            NSBezierPath(roundedRect: NSRect(x: barX, y: 29, width: barW, height: 7), xRadius: 3.5, yRadius: 3.5).fill()
            if currentFrac > 0 {
                let fillColor: NSColor
                switch mover.status ?? "steady" {
                case "up", "new", "top": fillColor = InsightCardTone.accentBright
                case "down": fillColor = InsightCardTone.coral
                default: fillColor = InsightCardTone.softBar
                }
                fillColor.setFill()
                NSBezierPath(roundedRect: NSRect(x: barX, y: 29, width: min(barW, max(4, barW * CGFloat(currentFrac))), height: 7), xRadius: 3.5, yRadius: 3.5).fill()
            }
        }

        let shareAttr = rightAligned(mover.shareText ?? "", font: InsightType.digits(10.5, .medium), color: InsightCardTone.secondary)
        let shareW = min(w * 0.38, ceil(shareAttr.size().width) + 4)
        drawText(shareAttr, in: NSRect(x: w - shareW, y: 40, width: shareW, height: 13))
        var leftBits: [String] = []
        if let rankText = mover.rankText, !rankText.isEmpty { leftBits.append(rankText) }
        if let timeText = mover.timeText, !timeText.isEmpty { leftBits.append(timeText) }
        let leftAttr = truncated(leftBits.joined(separator: "  ·  "), font: InsightType.system(10.5, .regular), color: InsightCardTone.tertiary)
        drawText(leftAttr, in: NSRect(x: 0, y: 40, width: max(0, w - shareW - 8), height: 13))
    }
}

final class InsightArtistComparisonView: NSView {
    let movers: [InsightArtistMover]
    let flowView: InsightArtistFlowView?
    var onOpenArtist: ((MusicRoute) -> Void)? {
        didSet {
            flowView?.onOpenArtist = onOpenArtist
            for row in moverRowViews { row.onOpenArtist = onOpenArtist }
        }
    }
    private var moverRowViews: [InsightArtistMoverRowView] = []

    init(comparison: InsightArtistComparison, onOpenArtist: ((MusicRoute) -> Void)? = nil) {
        self.onOpenArtist = onOpenArtist
        let list = comparison.movers ?? []
        self.movers = list
        let flowModel = InsightMetalRuntime.isAvailable ? InsightArtistFlowModel(movers: list) : nil
        let flow = flowModel.map { InsightArtistFlowView(model: $0, movers: list) }
        flow?.onOpenArtist = onOpenArtist
        self.flowView = flow
        super.init(frame: .zero)
        let header = NSTextField(labelWithString: "COMPARE ARTISTS")
        header.attributedStringValue = NSAttributedString(string: "COMPARE ARTISTS", attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightCardTone.accentDeep,
            .kern: 0.85,
        ])
        let title = NSTextField(labelWithString: comparison.title ?? "Artist comparison")
        title.font = InsightType.system(13.5, .semibold)
        title.textColor = InsightCardTone.ink
        title.lineBreakMode = .byTruncatingTail
        let subtitle = NSTextField(labelWithString: comparison.subtitle ?? "")
        subtitle.font = InsightType.system(11, .regular)
        subtitle.textColor = InsightCardTone.tertiary
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.maximumNumberOfLines = 1
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        title.setContentHuggingPriority(.required, for: .horizontal)
        title.setContentCompressionResistancePriority(.required, for: .horizontal)
        subtitle.setContentHuggingPriority(.defaultLow, for: .horizontal)
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let headingRow = NSStackView(views: [title, subtitle])
        headingRow.orientation = .horizontal
        headingRow.alignment = .firstBaseline
        headingRow.spacing = 8

        let content: NSView
        let rowsStack: NSStackView?
        if let flow {
            content = flow
            rowsStack = nil
            content.setContentHuggingPriority(.defaultLow, for: .horizontal)
            content.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        } else {
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 6
            let maxShare = max(0.0001, list.flatMap { [$0.priorShare ?? 0, $0.currentShare ?? 0] }.max() ?? 0.0001)
            for mover in list {
                let row = InsightArtistMoverRowView(mover: mover, maxShare: maxShare, onOpenArtist: onOpenArtist)
                moverRowViews.append(row)
                stack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            rowsStack = stack
            content = stack
        }

        let stack = NSStackView(views: [header, headingRow, content])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.setHuggingPriority(.required, for: .vertical)
        stack.setCustomSpacing(7, after: headingRow)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            headingRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            content.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        if rowsStack == nil, let flow {
            flow.heightAnchor.constraint(equalToConstant: flow.intrinsicContentSize.height).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Small helpers

final class InsightSectionLabel: NSTextField {
    init(text: String) {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        isBezeled = false
        drawsBackground = false
        backgroundColor = .clear
        focusRingType = .none
        attributedStringValue = NSAttributedString(string: text.uppercased(), attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightCardTone.tertiary,
            .kern: 0.85,
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class InsightDriverRow: NSView {
    let label: NSTextField
    private let bullet = NSView()

    init(text: String) {
        label = NSTextField(wrappingLabelWithString: text)
        super.init(frame: .zero)
        bullet.wantsLayer = true
        bullet.layer?.cornerRadius = 2.5
        bullet.translatesAutoresizingMaskIntoConstraints = false
        label.font = InsightType.system(12.5, .regular)
        label.textColor = InsightCardTone.secondary
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bullet)
        addSubview(label)
        NSLayoutConstraint.activate([
            bullet.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            bullet.topAnchor.constraint(equalTo: topAnchor, constant: 5.5),
            bullet.widthAnchor.constraint(equalToConstant: 5),
            bullet.heightAnchor.constraint(equalToConstant: 5),
            label.leadingAnchor.constraint(equalTo: bullet.trailingAnchor, constant: 9),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        bullet.layer?.backgroundColor = resolvedCGColor(InsightCardTone.accentBright)
    }
}

// MARK: - Disclosure button

final class InsightDisclosureButton: NSButton {
    var isExpanded = false {
        didSet { applyTitle() }
    }

    init() {
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .inline
        setButtonType(.momentaryChange)
        focusRingType = .default
        imagePosition = .imageTrailing
        imageScaling = .scaleProportionallyDown
        symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        contentTintColor = InsightCardTone.accentDeep
        target = self
        applyTitle()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func applyTitle() {
        let titleText = isExpanded ? "Hide derivation" : "How this is derived"
        attributedTitle = NSAttributedString(string: titleText, attributes: [
            .font: InsightType.system(11.5, .medium),
            .foregroundColor: InsightCardTone.accentDeep,
        ])
        image = NSImage(systemSymbolName: isExpanded ? "chevron.up" : "chevron.down", accessibilityDescription: nil)
        setAccessibilityLabel(titleText)
        setAccessibilityRole(.button)
        setAccessibilityValue(isExpanded ? "expanded" : "collapsed")
        toolTip = isExpanded ? "Hide methodology and technical details" : "Show methodology and technical details"
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        let text = attributedTitle.size()
        return NSSize(width: ceil(text.width) + 24, height: 24)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}
