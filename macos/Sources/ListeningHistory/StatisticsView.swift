import AppKit
import QuartzCore

// Local accessible ink tokens (>= 4.5:1 contrast on #FFFFFF and #F7F7F3)
private enum StatisticsTone {
    static let mutedInk = NSColor.adaptive(light: 0x5D5C66, dark: 0xA9A7B4)
    static let secondaryInk = NSColor.adaptive(light: 0x4E4D57, dark: 0xC0BEC9)
    static var hairline: NSColor { InsightPalette.border.withAlphaComponent(0.65) }
    static let softSurface = InsightPalette.surfaceMuted
    static let rowHover = InsightPalette.surfaceHover
    static let barTrack = InsightPalette.surfaceMuted
    static let barTop = InsightPalette.violet
    static let barOther = NSColor.adaptive(light: 0x5B3FD9, dark: 0x9C8CFF, lightAlpha: 0.55, darkAlpha: 0.75)
    static let barSkips = NSColor.adaptive(light: 0xC8957E, dark: 0xE09A82, alpha: 0.75)
    static let barSkipsTop = NSColor.adaptive(light: 0xB86E52, dark: 0xD98A6A)
    static let successText = NSColor.adaptive(light: 0x2B7A4B, dark: 0x7BD69F)
    static let successFill = NSColor.adaptive(light: 0xEAF6EE, dark: 0x1C3226)
}

// MARK: - Small copyable feedback button

private final class StatisticsCopyButton: NSButton, AppearanceRefreshable {
    private let textToCopy: String
    private let idleTitle: String
    private var resetWorkItem: DispatchWorkItem?
    private var copiedState = false

    init(title: String, textToCopy: String, accessibilityLabel: String) {
        self.idleTitle = title
        self.textToCopy = textToCopy
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        bezelStyle = .inline
        focusRingType = .default
        setButtonType(.momentaryChange)
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        imagePosition = .imageLeading
        imageHugsTitle = true
        imageScaling = .scaleProportionallyDown
        symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
        setAccessibilityLabel(accessibilityLabel)
        target = self
        action = #selector(copyText)
        applyState(copied: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: max(68, base.width + 18), height: 26)
    }

    private func applyState(copied: Bool) {
        copiedState = copied
        let color = copied ? StatisticsTone.successText : InsightPalette.violetDeep
        let symbol = copied ? "checkmark" : "doc.on.doc"
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        contentTintColor = color
        attributedTitle = NSAttributedString(string: copied ? "Copied" : idleTitle, attributes: [
            .font: InsightType.system(11.5, .semibold),
            .foregroundColor: color
        ])
        setLayerBackground(copied ? StatisticsTone.successFill : InsightPalette.surface)
        setLayerBorder(StatisticsTone.hairline)
        invalidateIntrinsicContentSize()
    }

    func refreshAppearance() {
        applyState(copied: copiedState)
    }

    @objc private func copyText() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(textToCopy, forType: .string)
        applyState(copied: true)
        resetWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.applyState(copied: false)
        }
        resetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

// MARK: - Missing guidance

/// Full-size missing state for the optional private statistics handoff.
final class StatisticsMissingStateView: NSView, AppearanceRefreshable {
    let titleText: String
    let messageText: String
    let pathLabel = NSTextField(labelWithString: "analysis/local/statistics.json")
    private let card = InsightSurfaceView()
    private let iconWell = NSView()
    private let pathBox = NSView()

    init(title: String, message: String) {
        titleText = title
        messageText = message
        super.init(frame: .zero)
        wantsLayer = true
        setLayerBackground(InsightPalette.ivory)
        setAccessibilityLabel("Statistics unavailable")

        card.translatesAutoresizingMaskIntoConstraints = false
        card.cornerRadius = 20
        card.fillColor = InsightPalette.surface
        card.borderColor = StatisticsTone.hairline
        card.borderWidth = 0.5
        card.shadowOpacity = 0.04
        addSubview(card)

        // Soft icon well
        iconWell.wantsLayer = true
        iconWell.layer?.cornerRadius = 12
        iconWell.layer?.cornerCurve = .continuous
        iconWell.setLayerBackground(InsightPalette.violetSoft)
        iconWell.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView(image: NSImage(systemSymbolName: "chart.bar.xaxis", accessibilityDescription: nil)!)
        icon.contentTintColor = InsightPalette.violetDeep
        icon.symbolConfiguration = .init(pointSize: 20, weight: .semibold)
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconWell.addSubview(icon)

        let privacyBadge = InsightBadgeLabel(
            text: "LOCAL · PRIVATE",
            textColor: StatisticsTone.secondaryInk,
            background: StatisticsTone.softSurface,
            font: InsightType.system(9.5, .semibold),
            horizontalInset: 8, verticalInset: 3.5
        )
        privacyBadge.translatesAutoresizingMaskIntoConstraints = false

        let topRow = NSView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(iconWell)
        topRow.addSubview(privacyBadge)

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = InsightType.system(21, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let detailLabel = NSTextField(wrappingLabelWithString: message)
        detailLabel.font = InsightType.system(13, .regular)
        detailLabel.textColor = StatisticsTone.secondaryInk
        detailLabel.maximumNumberOfLines = 0
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        pathBox.wantsLayer = true
        pathBox.layer?.cornerRadius = 12
        pathBox.layer?.cornerCurve = .continuous
        pathBox.setLayerBackground(StatisticsTone.softSurface)
        pathBox.translatesAutoresizingMaskIntoConstraints = false

        let caption = NSTextField(labelWithString: "EXPECTED PRIVATE HANDOFF")
        caption.attributedStringValue = NSAttributedString(string: "EXPECTED PRIVATE HANDOFF", attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: StatisticsTone.mutedInk,
            .kern: 0.75
        ])
        caption.translatesAutoresizingMaskIntoConstraints = false

        pathLabel.font = InsightType.digits(12.5, .semibold)
        pathLabel.textColor = InsightPalette.graphite
        pathLabel.isSelectable = true
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setAccessibilityLabel("Expected path \(pathLabel.stringValue)")
        pathLabel.translatesAutoresizingMaskIntoConstraints = false

        let copyButton = StatisticsCopyButton(
            title: "Copy",
            textToCopy: pathLabel.stringValue,
            accessibilityLabel: "Copy expected statistics path"
        )
        copyButton.translatesAutoresizingMaskIntoConstraints = false

        pathBox.addSubview(caption)
        pathBox.addSubview(pathLabel)
        pathBox.addSubview(copyButton)

        let stack = NSStackView(views: [topRow, titleLabel, detailLabel, pathBox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(16, after: detailLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        let preferredWidth = card.widthAnchor.constraint(equalToConstant: 480)
        preferredWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            preferredWidth,
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 32),
            card.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -32),

            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 30),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -30),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 28),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -28),

            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            iconWell.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            iconWell.topAnchor.constraint(equalTo: topRow.topAnchor),
            iconWell.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),
            iconWell.widthAnchor.constraint(equalToConstant: 44),
            iconWell.heightAnchor.constraint(equalToConstant: 44),
            icon.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),
            privacyBadge.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            privacyBadge.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),

            titleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            pathBox.widthAnchor.constraint(equalTo: stack.widthAnchor),

            caption.leadingAnchor.constraint(equalTo: pathBox.leadingAnchor, constant: 14),
            caption.topAnchor.constraint(equalTo: pathBox.topAnchor, constant: 11),
            caption.trailingAnchor.constraint(lessThanOrEqualTo: copyButton.leadingAnchor, constant: -10),
            pathLabel.leadingAnchor.constraint(equalTo: pathBox.leadingAnchor, constant: 14),
            pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: copyButton.leadingAnchor, constant: -12),
            pathLabel.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 4),
            pathLabel.bottomAnchor.constraint(equalTo: pathBox.bottomAnchor, constant: -12),

            copyButton.trailingAnchor.constraint(equalTo: pathBox.trailingAnchor, constant: -12),
            copyButton.centerYAnchor.constraint(equalTo: pathBox.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        setLayerBackground(InsightPalette.ivory)
        iconWell.setLayerBackground(InsightPalette.violetSoft)
        pathBox.setLayerBackground(StatisticsTone.softSurface)
    }
}

// MARK: - Summary card

final class StatisticsMetricView: NSView, AppearanceRefreshable {
    private let dotView = NSView()
    private let captionLabel = NSTextField(labelWithString: "")
    let valueLabel = NSTextField(labelWithString: "")
    let footnoteLabel = NSTextField(labelWithString: "")
    let caption: String
    private let isAccent: Bool

    init(caption: String, value: String, accent: Bool = false) {
        self.caption = caption
        self.isAccent = accent
        super.init(frame: .zero)

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3
        dotView.layer?.backgroundColor = resolvedCGColor(InsightPalette.violet)
        dotView.isHidden = !accent
        dotView.translatesAutoresizingMaskIntoConstraints = false

        captionLabel.attributedStringValue = NSAttributedString(string: caption.uppercased(), attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: accent ? InsightPalette.violetDeep : StatisticsTone.mutedInk,
            .kern: 0.7
        ])
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let headerRow = NSStackView(views: accent ? [dotView, captionLabel] : [captionLabel])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 6

        valueLabel.font = InsightType.digits(accent ? 24 : 21, .semibold)
        valueLabel.textColor = accent ? InsightPalette.violetDeep : InsightPalette.graphite
        valueLabel.stringValue = value
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        valueLabel.setAccessibilityLabel("\(caption), \(value)")

        footnoteLabel.font = InsightType.system(11, .regular)
        footnoteLabel.textColor = StatisticsTone.mutedInk
        footnoteLabel.usesSingleLineMode = false
        footnoteLabel.cell?.wraps = true
        footnoteLabel.cell?.isScrollable = false
        footnoteLabel.lineBreakMode = .byWordWrapping
        footnoteLabel.maximumNumberOfLines = 2
        footnoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footnoteLabel.isHidden = true

        let stack = NSStackView(views: [headerRow, valueLabel, footnoteLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.setCustomSpacing(2, after: valueLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            dotView.widthAnchor.constraint(equalToConstant: 6),
            dotView.heightAnchor.constraint(equalToConstant: 6),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            captionLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            valueLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            footnoteLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor)
        ])
        setAccessibilityLabel("\(caption), \(value)")
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(value: String, footnote: String? = nil, footnoteToolTip: String? = nil) {
        valueLabel.stringValue = value
        valueLabel.setAccessibilityLabel("\(caption), \(value)")
        if let footnote, !footnote.isEmpty {
            footnoteLabel.stringValue = footnote
            footnoteLabel.toolTip = footnoteToolTip ?? footnote
            footnoteLabel.isHidden = false
            setAccessibilityLabel("\(caption), \(value), \(footnoteToolTip ?? footnote)")
        } else {
            footnoteLabel.stringValue = ""
            footnoteLabel.toolTip = nil
            footnoteLabel.isHidden = true
            setAccessibilityLabel("\(caption), \(value)")
        }
    }
}

final class StatisticsSummaryCard: InsightSurfaceView {
    let periodLabel = NSTextField(labelWithString: "")
    let rangeLabel = NSTextField(labelWithString: "")
    let timeMetric = StatisticsMetricView(caption: "Recorded time", value: "0m", accent: true)
    let playsMetric = StatisticsMetricView(caption: "Apple plays", value: "0")
    let skipsMetric = StatisticsMetricView(caption: "Apple skips", value: "0")
    let activeMetric = StatisticsMetricView(caption: "Active days", value: "0")
    let sourceLabel = NSTextField(labelWithString: "")
    private let coverageBadge = InsightBadgeLabel(
        text: "RECORDED · EXCLUDES RADIO",
        textColor: StatisticsTone.secondaryInk,
        background: StatisticsTone.softSurface,
        font: InsightType.system(9.5, .semibold),
        horizontalInset: 7.5, verticalInset: 3
    )
    private(set) var period: StatisticsPeriod?
    private let divider = NSView()
    private var columnDividers: [NSView] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cornerRadius = 16
        fillColor = InsightPalette.surface
        borderColor = StatisticsTone.hairline
        borderWidth = 0.5
        shadowOpacity = 0.032

        periodLabel.font = InsightType.system(18, .semibold)
        periodLabel.textColor = InsightPalette.graphite
        periodLabel.lineBreakMode = .byTruncatingTail
        periodLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        coverageBadge.setAccessibilityLabel("Recorded Daily Tracks audio, excluding explicit Apple radio stations")

        rangeLabel.font = InsightType.digits(12, .medium)
        rangeLabel.textColor = StatisticsTone.secondaryInk
        rangeLabel.alignment = .right
        rangeLabel.lineBreakMode = .byTruncatingTail
        rangeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        rangeLabel.setContentHuggingPriority(.required, for: .horizontal)

        let topRow = NSView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        periodLabel.translatesAutoresizingMaskIntoConstraints = false
        coverageBadge.translatesAutoresizingMaskIntoConstraints = false
        rangeLabel.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(periodLabel)
        topRow.addSubview(coverageBadge)
        topRow.addSubview(rangeLabel)

        let metricsRow = NSStackView(views: [
            timeMetric,
            makeColumnDivider(),
            playsMetric,
            makeColumnDivider(),
            skipsMetric,
            makeColumnDivider(),
            activeMetric
        ])
        metricsRow.orientation = .horizontal
        metricsRow.alignment = .top
        metricsRow.spacing = 16
        metricsRow.translatesAutoresizingMaskIntoConstraints = false

        divider.wantsLayer = true
        divider.translatesAutoresizingMaskIntoConstraints = false

        let sourceIcon = NSImageView(image: NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)!)
        sourceIcon.contentTintColor = StatisticsTone.mutedInk
        sourceIcon.symbolConfiguration = .init(pointSize: 10.5, weight: .medium)
        sourceIcon.translatesAutoresizingMaskIntoConstraints = false

        sourceLabel.font = InsightType.system(11.5, .regular)
        sourceLabel.textColor = StatisticsTone.secondaryInk
        sourceLabel.lineBreakMode = .byTruncatingMiddle
        sourceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sourceLabel.translatesAutoresizingMaskIntoConstraints = false

        let sourceRow = NSView()
        sourceRow.translatesAutoresizingMaskIntoConstraints = false
        sourceRow.addSubview(sourceIcon)
        sourceRow.addSubview(sourceLabel)

        let stack = NSStackView(views: [topRow, metricsRow, divider, sourceRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.setCustomSpacing(11, after: divider)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -15),

            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            metricsRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            divider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            divider.heightAnchor.constraint(equalToConstant: 0.5),
            sourceRow.widthAnchor.constraint(equalTo: stack.widthAnchor),

            timeMetric.widthAnchor.constraint(equalTo: playsMetric.widthAnchor),
            playsMetric.widthAnchor.constraint(equalTo: skipsMetric.widthAnchor),
            skipsMetric.widthAnchor.constraint(equalTo: activeMetric.widthAnchor),

            periodLabel.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            periodLabel.topAnchor.constraint(equalTo: topRow.topAnchor),
            periodLabel.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),
            coverageBadge.leadingAnchor.constraint(equalTo: periodLabel.trailingAnchor, constant: 10),
            coverageBadge.centerYAnchor.constraint(equalTo: periodLabel.centerYAnchor),
            rangeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: coverageBadge.trailingAnchor, constant: 12),
            rangeLabel.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            rangeLabel.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),

            sourceIcon.leadingAnchor.constraint(equalTo: sourceRow.leadingAnchor),
            sourceIcon.centerYAnchor.constraint(equalTo: sourceLabel.centerYAnchor),
            sourceIcon.widthAnchor.constraint(equalToConstant: 14),
            sourceIcon.heightAnchor.constraint(equalToConstant: 14),
            sourceLabel.leadingAnchor.constraint(equalTo: sourceIcon.trailingAnchor, constant: 6),
            sourceLabel.trailingAnchor.constraint(equalTo: sourceRow.trailingAnchor),
            sourceLabel.topAnchor.constraint(equalTo: sourceRow.topAnchor),
            sourceLabel.bottomAnchor.constraint(equalTo: sourceRow.bottomAnchor)
        ])
    }

    private func makeColumnDivider() -> NSView {
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = resolvedCGColor(StatisticsTone.hairline.withAlphaComponent(0.75))
        line.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            line.widthAnchor.constraint(equalToConstant: 0.5),
            line.heightAnchor.constraint(equalToConstant: 44)
        ])
        columnDividers.append(line)
        return line
    }

    override func refreshAppearance() {
        super.refreshAppearance()
        divider.layer?.backgroundColor = resolvedCGColor(StatisticsTone.hairline.withAlphaComponent(0.7))
        for line in columnDividers {
            line.layer?.backgroundColor = resolvedCGColor(StatisticsTone.hairline.withAlphaComponent(0.75))
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(period: StatisticsPeriod, sourceSummary: String, sourceToolTip: String?) {
        self.period = period
        let title = StatisticsPresentation.periodTitle(for: period.key)
        periodLabel.stringValue = title
        rangeLabel.stringValue = StatisticsPresentation.rangeLabel(for: period)

        let avgDuration = period.activeDays > 0
            ? FormatSupport.formatDuration(milliseconds: period.milliseconds / Int64(period.activeDays))
            : nil
        let timeFoot: String? = avgDuration.map { "Avg \($0) / day" }
        let timeFootTip: String? = avgDuration.map { "Avg \($0) per active day" }
        let playsFoot: String? = period.activeDays > 0
            ? String(format: "%.1f / day", Double(period.plays) / Double(period.activeDays))
            : nil
        let playsFootTip: String? = period.activeDays > 0
            ? String(format: "%.1f plays per active day", Double(period.plays) / Double(period.activeDays))
            : nil
        let totalEvents = period.plays + period.skips
        let skipsFoot: String? = totalEvents > 0
            ? String(format: "%.1f%% of events", (Double(period.skips) / Double(totalEvents)) * 100)
            : nil
        let skipsFootTip: String? = totalEvents > 0
            ? String(format: "%.1f%% of plays & skips", (Double(period.skips) / Double(totalEvents)) * 100)
            : nil
        let activeSpan: (short: String, full: String)? = {
            guard let first = CivilDate.parseISO(period.firstDay),
                  let last = CivilDate.parseISO(period.lastDay),
                  last.dayNumber >= first.dayNumber else { return nil }
            let spanDays = max(1, last.dayNumber - first.dayNumber + 1)
            let pct = Int((Double(min(period.activeDays, spanDays)) / Double(spanDays) * 100).rounded())
            return ("\(pct)% of \(spanDays)d span", "\(pct)% of \(spanDays)-day span")
        }()

        timeMetric.update(value: FormatSupport.formatDuration(milliseconds: period.milliseconds), footnote: timeFoot, footnoteToolTip: timeFootTip)
        playsMetric.update(value: Self.integer(period.plays), footnote: playsFoot, footnoteToolTip: playsFootTip)
        skipsMetric.update(value: Self.integer(period.skips), footnote: skipsFoot, footnoteToolTip: skipsFootTip)
        activeMetric.update(value: Self.integer(period.activeDays), footnote: activeSpan?.short, footnoteToolTip: activeSpan?.full)
        sourceLabel.stringValue = sourceSummary
        sourceLabel.toolTip = sourceToolTip
        setAccessibilityLabel("Statistics for \(title): \(rangeLabel.stringValue), \(FormatSupport.formatDuration(milliseconds: period.milliseconds)) recorded, \(period.plays) Apple plays, \(period.skips) Apple skips, \(period.activeDays) active days.")
    }

    private static func integer(_ value: Int) -> String {
        FormatSupport.groupedInteger(value)
    }
}

// MARK: - Mode switcher

enum StatisticsMode: Int, CaseIterable, Sendable {
    case rankings = 0
    case songExplorer = 1

    var title: String {
        switch self {
        case .rankings: return "Rankings"
        case .songExplorer: return "Song explorer"
        }
    }

    var symbolName: String {
        switch self {
        case .rankings: return "list.number"
        case .songExplorer: return "music.note.list"
        }
    }
}

/// Crisp pill-style mode switch matching InsightPalette tokens.
final class StatisticsModeControl: NSView, AppearanceRefreshable {
    var onSelect: ((StatisticsMode) -> Void)?
    private(set) var selectedMode: StatisticsMode = .rankings
    private(set) var songCount: Int?

    let rankingsButton = NSButton()
    let songExplorerButton = NSButton()
    private let rankingsTab = NSView()
    private let songExplorerTab = NSView()
    private let rankingsIcon = NSImageView()
    private let rankingsLabel = NSTextField(labelWithString: StatisticsMode.rankings.title)
    private let songIcon = NSImageView()
    private let songLabel = NSTextField(labelWithString: StatisticsMode.songExplorer.title)
    private let countBadge = InsightBadgeLabel(
        text: "",
        textColor: StatisticsTone.secondaryInk,
        background: StatisticsTone.softSurface,
        font: InsightType.digits(10, .semibold),
        horizontalInset: 6, verticalInset: 1.5
    )

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        setLayerBackground(InsightPalette.surfaceMuted)
        setLayerBorder(StatisticsTone.hairline)
        layer?.borderWidth = 0.5
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Statistics view mode")

        configureTab(
            tab: rankingsTab,
            button: rankingsButton,
            iconView: rankingsIcon,
            label: rankingsLabel,
            badge: nil,
            mode: .rankings,
            action: #selector(rankingsTapped)
        )
        configureTab(
            tab: songExplorerTab,
            button: songExplorerButton,
            iconView: songIcon,
            label: songLabel,
            badge: countBadge,
            mode: .songExplorer,
            action: #selector(songExplorerTapped)
        )
        countBadge.isHidden = true

        let stack = NSStackView(views: [rankingsTab, songExplorerTab])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            rankingsTab.heightAnchor.constraint(equalToConstant: 30),
            songExplorerTab.heightAnchor.constraint(equalToConstant: 30)
        ])

        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func configureTab(
        tab: NSView,
        button: NSButton,
        iconView: NSImageView,
        label: NSTextField,
        badge: InsightBadgeLabel?,
        mode: StatisticsMode,
        action: Selector
    ) {
        tab.wantsLayer = true
        tab.layer?.cornerRadius = 8.5
        tab.layer?.cornerCurve = .continuous
        tab.translatesAutoresizingMaskIntoConstraints = false

        iconView.image = NSImage(systemSymbolName: mode.symbolName, accessibilityDescription: nil)
        iconView.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        label.font = InsightType.system(12.5, .medium)
        label.lineBreakMode = .byTruncatingTail
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)

        let innerViews: [NSView] = badge.map { [iconView, label, $0] } ?? [iconView, label]
        let inner = NSStackView(views: innerViews)
        inner.orientation = .horizontal
        inner.alignment = .centerY
        inner.spacing = 6
        inner.translatesAutoresizingMaskIntoConstraints = false

        // Transparent overlay button handles clicks, keyboard focus, performClick, and VoiceOver
        // without AppKit's button layer interfering with the icon/label/badge stack.
        button.title = ""
        button.isBordered = false
        button.isTransparent = true
        button.focusRingType = .default
        button.setButtonType(.momentaryChange)
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setAccessibilityRole(.radioButton)
        button.setAccessibilityLabel(mode.title)

        tab.addSubview(inner)
        tab.addSubview(button)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: tab.leadingAnchor, constant: 12),
            inner.trailingAnchor.constraint(equalTo: tab.trailingAnchor, constant: -12),
            inner.centerYAnchor.constraint(equalTo: tab.centerYAnchor),

            button.leadingAnchor.constraint(equalTo: tab.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: tab.trailingAnchor),
            button.topAnchor.constraint(equalTo: tab.topAnchor),
            button.bottomAnchor.constraint(equalTo: tab.bottomAnchor)
        ])
    }

    func setSelectedMode(_ mode: StatisticsMode) {
        guard selectedMode != mode else { return }
        selectedMode = mode
        applyAppearance()
    }

    func setSongCount(_ count: Int?) {
        songCount = count
        if let count {
            let formatted = FormatSupport.groupedInteger(count)
            countBadge.text = formatted
            countBadge.isHidden = false
            songExplorerButton.setAccessibilityLabel("Song explorer, \(count) \(count == 1 ? "song" : "songs")")
        } else {
            countBadge.isHidden = true
            songExplorerButton.setAccessibilityLabel("Song explorer")
        }
        applyAppearance()
        invalidateIntrinsicContentSize()
    }

    func refreshAppearance() {
        if layer != nil {
            setLayerBackground(InsightPalette.surfaceMuted)
            setLayerBorder(StatisticsTone.hairline)
        }
        applyAppearance()
    }

    private func applyAppearance() {
        applyTabState(tab: rankingsTab, button: rankingsButton, iconView: rankingsIcon, label: rankingsLabel, selected: selectedMode == .rankings)
        applyTabState(tab: songExplorerTab, button: songExplorerButton, iconView: songIcon, label: songLabel, selected: selectedMode == .songExplorer)
        if !countBadge.isHidden {
            let selected = selectedMode == .songExplorer
            countBadge.setLayerBackground(selected ? InsightPalette.violetSoft : InsightPalette.border.withAlphaComponent(0.6))
        }
    }

    private func applyTabState(tab: NSView, button: NSButton, iconView: NSImageView, label: NSTextField, selected: Bool) {
        let ink = selected ? InsightPalette.violetDeep : StatisticsTone.secondaryInk
        iconView.contentTintColor = ink
        label.textColor = ink
        label.font = InsightType.system(12.5, selected ? .semibold : .medium)
        if selected {
            tab.setLayerBackground(InsightPalette.surface)
            tab.setLayerBorder(InsightPalette.violetBorder.withAlphaComponent(0.85))
        } else {
            tab.layer?.backgroundColor = NSColor.clear.cgColor
            tab.layer?.borderColor = NSColor.clear.cgColor
        }
        tab.layer?.borderWidth = selected ? 0.5 : 0
        tab.layer?.shadowColor = NSColor.black.cgColor
        tab.layer?.shadowOpacity = selected ? (isDarkAppearance ? 0.32 : 0.08) : 0
        tab.layer?.shadowRadius = 4
        tab.layer?.shadowOffset = CGSize(width: 0, height: -1)
        button.state = selected ? .on : .off
        button.setAccessibilityValue(selected ? 1 : 0)
    }

    @objc private func rankingsTapped() {
        guard selectedMode != .rankings else { return }
        selectedMode = .rankings
        applyAppearance()
        onSelect?(.rankings)
    }

    @objc private func songExplorerTapped() {
        guard selectedMode != .songExplorer else { return }
        selectedMode = .songExplorer
        applyAppearance()
        onSelect?(.songExplorer)
    }

    override func resetCursorRects() {
        addCursorRect(rankingsTab.frame.offsetBy(dx: 3, dy: 3), cursor: .pointingHand)
        addCursorRect(songExplorerTab.frame.offsetBy(dx: 3, dy: 3), cursor: .pointingHand)
    }
}

// MARK: - Ranked list cards

final class StatisticsRankRowView: NSView, AppearanceRefreshable {
    let rankLabel = NSTextField(labelWithString: "")
    let nameLabel = NSTextField(labelWithString: "")
    let metricsLabel = NSTextField(labelWithString: "")
    let timeLabel = NSTextField(labelWithString: "")
    private let barTrack = NSView()
    private let barFill = NSView()
    private var barFillWidthConstraint: NSLayoutConstraint?
    private let separator = NSView()
    private var isHovered = false
    private var trackingArea: NSTrackingArea?
    private(set) var rank: StatisticsRank?
    private(set) var position: Int = 0
    private var configuredSort: StatisticsSort = .plays
    private var configuredIsLast = false
    private var configuredRatio: Double = -1
    private var barFillFraction: CGFloat = 0.001
    private var formattedMetrics = ""
    private var formattedTime = ""
    private var formattedTooltip = ""
    private var formattedAccessibility = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        rankLabel.font = InsightType.digits(11.5, .semibold)
        rankLabel.textColor = StatisticsTone.mutedInk
        rankLabel.alignment = .right
        rankLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        rankLabel.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = InsightType.system(13, .semibold)
        nameLabel.textColor = InsightPalette.graphite
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        metricsLabel.font = InsightType.system(11, .regular)
        metricsLabel.textColor = StatisticsTone.secondaryInk
        metricsLabel.lineBreakMode = .byTruncatingTail
        metricsLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metricsLabel.translatesAutoresizingMaskIntoConstraints = false

        timeLabel.font = InsightType.digits(12.5, .semibold)
        timeLabel.textColor = InsightPalette.graphite
        timeLabel.alignment = .right
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.translatesAutoresizingMaskIntoConstraints = false

        barTrack.wantsLayer = true
        barTrack.layer?.cornerRadius = 2
        barTrack.translatesAutoresizingMaskIntoConstraints = false

        barFill.wantsLayer = true
        barFill.layer?.cornerRadius = 2
        barFill.translatesAutoresizingMaskIntoConstraints = false
        barTrack.addSubview(barFill)

        separator.wantsLayer = true
        separator.translatesAutoresizingMaskIntoConstraints = false
        refreshAppearance()

        for view in [rankLabel, nameLabel, metricsLabel, barTrack, timeLabel, separator] as [NSView] {
            addSubview(view)
        }

        let fillWidth = barFill.widthAnchor.constraint(equalToConstant: 0)
        barFillWidthConstraint = fillWidth

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 50),

            rankLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            rankLabel.widthAnchor.constraint(equalToConstant: 24),
            rankLabel.topAnchor.constraint(equalTo: topAnchor, constant: 9),

            nameLabel.leadingAnchor.constraint(equalTo: rankLabel.trailingAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: timeLabel.leadingAnchor, constant: -10),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 7),

            metricsLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            metricsLabel.trailingAnchor.constraint(lessThanOrEqualTo: timeLabel.leadingAnchor, constant: -10),
            metricsLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 1),

            barTrack.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            barTrack.trailingAnchor.constraint(equalTo: timeLabel.leadingAnchor, constant: -12),
            barTrack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            barTrack.heightAnchor.constraint(equalToConstant: 3.5),

            barFill.leadingAnchor.constraint(equalTo: barTrack.leadingAnchor),
            barFill.topAnchor.constraint(equalTo: barTrack.topAnchor),
            barFill.bottomAnchor.constraint(equalTo: barTrack.bottomAnchor),
            fillWidth,

            timeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            timeLabel.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            timeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: nameLabel.trailingAnchor, constant: 10),

            separator.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 0.5)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(rank: StatisticsRank, position: Int, ratio: Double = 0, sort: StatisticsSort = .plays, isLast: Bool = false) {
        if self.rank == rank, self.position == position, configuredSort == sort,
           configuredIsLast == isLast, configuredRatio == ratio {
            return
        }
        let rankChanged = !sameRank(self.rank, rank)
        let positionChanged = self.position != position
        self.rank = rank
        self.position = position
        configuredSort = sort
        configuredIsLast = isLast
        configuredRatio = ratio
        let clamped = CGFloat(max(0, min(1, ratio)))
        let positionText = "\(position)"
        if rankLabel.stringValue != positionText { rankLabel.stringValue = positionText }
        rankLabel.textColor = position <= 3 ? InsightPalette.violetDeep : StatisticsTone.mutedInk
        let duration: String
        if rankChanged {
            if nameLabel.stringValue != rank.name { nameLabel.stringValue = rank.name }
            duration = FormatSupport.formatDuration(milliseconds: rank.milliseconds)
            let playsWord = rank.plays == 1 ? "play" : "plays"
            let skipsWord = rank.skips == 1 ? "skip" : "skips"
            formattedMetrics = "\(Self.integer(rank.plays)) \(playsWord) · \(Self.integer(rank.skips)) \(skipsWord)"
            metricsLabel.stringValue = formattedMetrics
            formattedTime = duration
            timeLabel.stringValue = duration
            formattedTooltip = "\(rank.name)\n\(Self.integer(rank.plays)) \(playsWord) · \(Self.integer(rank.skips)) \(skipsWord) · \(duration)"
            formattedAccessibility = "Rank \(position), \(rank.name), \(rank.plays) \(playsWord), \(rank.skips) \(skipsWord), \(duration)"
        } else {
            duration = formattedTime
        }
        separator.isHidden = isLast

        applyBarColors()
        barTrack.isHidden = (sort == .name || clamped <= 0)
        barFillFraction = clamped > 0 ? max(0.025, clamped) : 0.001
        let width = max(0, barTrack.bounds.width) * barFillFraction
        if barFillWidthConstraint?.constant != width {
            barFillWidthConstraint?.constant = width
        }
        needsLayout = true

        if rankChanged || positionChanged {
            nameLabel.toolTip = formattedTooltip
            toolTip = formattedTooltip
            let positionLabel = "Rank \(position), \(rank.name), \(rank.plays) \(rank.plays == 1 ? "play" : "plays"), \(rank.skips) \(rank.skips == 1 ? "skip" : "skips"), \(duration)"
            if formattedAccessibility != positionLabel {
                formattedAccessibility = positionLabel
                setAccessibilityLabel(positionLabel)
            }
        }
    }

    private func applyBarColors() {
        barTrack.setLayerBackground(StatisticsTone.barTrack)
        separator.layer?.backgroundColor = resolvedCGColor(StatisticsTone.hairline.withAlphaComponent(0.6))
        let fillColor: NSColor
        if configuredSort == .skips {
            fillColor = position == 1 ? StatisticsTone.barSkipsTop : StatisticsTone.barSkips
        } else {
            fillColor = position == 1 ? StatisticsTone.barTop : StatisticsTone.barOther
        }
        barFill.layer?.backgroundColor = resolvedCGColor(fillColor)
        rankLabel.textColor = position <= 3 ? InsightPalette.violetDeep : StatisticsTone.mutedInk
        nameLabel.textColor = InsightPalette.graphite
        metricsLabel.textColor = StatisticsTone.secondaryInk
        timeLabel.textColor = InsightPalette.graphite
    }

    func refreshAppearance() {
        applyBarColors()
        if isHovered {
            setLayerBackground(StatisticsTone.rowHover)
        }
    }

    override func layout() {
        super.layout()
        let width = max(0, barTrack.bounds.width) * barFillFraction
        if let barFillWidthConstraint, barFillWidthConstraint.constant != width {
            barFillWidthConstraint.constant = width
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingArea == nil else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        Motion.animateBackground(self, color: StatisticsTone.rowHover, key: "motion.rowHover")
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        Motion.animateBackground(self, color: .clear, key: "motion.rowHover")
    }

    private static func integer(_ value: Int) -> String {
        FormatSupport.groupedInteger(value)
    }

    private func sameRank(_ lhs: StatisticsRank?, _ rhs: StatisticsRank) -> Bool {
        lhs?.name == rhs.name && lhs?.plays == rhs.plays && lhs?.skips == rhs.skips && lhs?.milliseconds == rhs.milliseconds
    }
}

final class StatisticsRankCardView: InsightSurfaceView {
    static let defaultVisibleLimit = 20

    let titleLabel = NSTextField(labelWithString: "")
    let countLabel = NSTextField(labelWithString: "")
    let rowsStack = NSStackView()
    let emptyLabel = NSTextField(wrappingLabelWithString: "")
    let toggleButton = NSButton()
    private let footerDivider = NSView()
    private let footerContainer = NSView()
    private let emptyContainer = NSView()
    private let emptyClearButton = InsightActionButton(title: "Clear search", style: .quiet)
    private var onClearSearch: (() -> Void)?
    private var onToggleExpanded: (() -> Void)?
    private(set) var isExpanded = false
    private(set) var rows: [StatisticsRankRowView] = []
    private var allRows: [StatisticsRankRowView] = []
    private(set) var rowViewCreationCount = 0
    var pooledRowCount: Int { max(0, allRows.count - rows.count) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cornerRadius = 16
        fillColor = InsightPalette.surface
        borderColor = StatisticsTone.hairline
        borderWidth = 0.5
        shadowOpacity = 0.032

        titleLabel.font = InsightType.system(15.5, .semibold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        countLabel.font = InsightType.digits(11.5, .medium)
        countLabel.textColor = StatisticsTone.mutedInk
        countLabel.alignment = .right
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        countLabel.setContentHuggingPriority(.required, for: .horizontal)

        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(titleLabel)
        headerRow.addSubview(countLabel)

        let emptyIcon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
        emptyIcon.contentTintColor = StatisticsTone.mutedInk
        emptyIcon.symbolConfiguration = .init(pointSize: 16, weight: .medium)
        emptyIcon.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = InsightType.system(12.5, .regular)
        emptyLabel.textColor = StatisticsTone.secondaryInk
        emptyLabel.maximumNumberOfLines = 0
        emptyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        emptyClearButton.target = self
        emptyClearButton.action = #selector(clearPressed)
        emptyClearButton.isHidden = true
        emptyClearButton.setAccessibilityLabel("Clear ranked list search")
        emptyClearButton.translatesAutoresizingMaskIntoConstraints = false

        emptyContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.isHidden = true
        let emptyStack = NSStackView(views: [emptyIcon, emptyLabel, emptyClearButton])
        emptyStack.orientation = .vertical
        emptyStack.alignment = .leading
        emptyStack.spacing = 6
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.addSubview(emptyStack)
        NSLayoutConstraint.activate([
            emptyStack.leadingAnchor.constraint(equalTo: emptyContainer.leadingAnchor, constant: 4),
            emptyStack.trailingAnchor.constraint(equalTo: emptyContainer.trailingAnchor, constant: -4),
            emptyStack.topAnchor.constraint(equalTo: emptyContainer.topAnchor, constant: 18),
            emptyStack.bottomAnchor.constraint(equalTo: emptyContainer.bottomAnchor, constant: -14),
            emptyLabel.widthAnchor.constraint(equalTo: emptyStack.widthAnchor)
        ])

        rowsStack.orientation = .vertical
        rowsStack.alignment = .width
        rowsStack.spacing = 0
        rowsStack.translatesAutoresizingMaskIntoConstraints = false

        footerDivider.wantsLayer = true
        footerDivider.translatesAutoresizingMaskIntoConstraints = false

        toggleButton.wantsLayer = true
        toggleButton.isBordered = false
        toggleButton.bezelStyle = .inline
        toggleButton.focusRingType = .default
        toggleButton.setButtonType(.momentaryChange)
        toggleButton.layer?.cornerRadius = 8
        toggleButton.layer?.cornerCurve = .continuous
        toggleButton.imagePosition = .imageTrailing
        toggleButton.imageHugsTitle = true
        toggleButton.imageScaling = .scaleProportionallyDown
        toggleButton.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        toggleButton.contentTintColor = InsightPalette.violetDeep
        toggleButton.target = self
        toggleButton.action = #selector(togglePressed)
        toggleButton.translatesAutoresizingMaskIntoConstraints = false

        footerContainer.translatesAutoresizingMaskIntoConstraints = false
        footerContainer.isHidden = true
        footerContainer.addSubview(footerDivider)
        footerContainer.addSubview(toggleButton)
        NSLayoutConstraint.activate([
            footerDivider.leadingAnchor.constraint(equalTo: footerContainer.leadingAnchor, constant: 4),
            footerDivider.trailingAnchor.constraint(equalTo: footerContainer.trailingAnchor, constant: -4),
            footerDivider.topAnchor.constraint(equalTo: footerContainer.topAnchor),
            footerDivider.heightAnchor.constraint(equalToConstant: 0.5),

            toggleButton.leadingAnchor.constraint(equalTo: footerContainer.leadingAnchor, constant: 2),
            toggleButton.trailingAnchor.constraint(equalTo: footerContainer.trailingAnchor, constant: -2),
            toggleButton.topAnchor.constraint(equalTo: footerDivider.bottomAnchor, constant: 7),
            toggleButton.bottomAnchor.constraint(equalTo: footerContainer.bottomAnchor, constant: -2),
            toggleButton.heightAnchor.constraint(equalToConstant: 30)
        ])

        let stack = NSStackView(views: [headerRow, rowsStack, emptyContainer, footerContainer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(4, after: rowsStack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            headerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            rowsStack.widthAnchor.constraint(equalTo: stack.widthAnchor),
            emptyContainer.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footerContainer.widthAnchor.constraint(equalTo: stack.widthAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor, constant: 4),
            titleLabel.topAnchor.constraint(equalTo: headerRow.topAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
            countLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 10),
            countLabel.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor, constant: -4),
            countLabel.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor)
        ])
    }

    override func refreshAppearance() {
        super.refreshAppearance()
        footerDivider.layer?.backgroundColor = resolvedCGColor(StatisticsTone.hairline.withAlphaComponent(0.75))
        toggleButton.setLayerBackground(InsightPalette.violetSoft.withAlphaComponent(0.55))
        toggleButton.contentTintColor = InsightPalette.violetDeep
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func clearPressed() {
        onClearSearch?()
    }

    @objc private func togglePressed() {
        onToggleExpanded?()
    }

    func update(
        title: String,
        ranks: [StatisticsRank],
        emptyMessage: String,
        totalCount: Int? = nil,
        query: String = "",
        sort: StatisticsSort = .plays,
        isExpanded: Bool = false,
        defaultLimit: Int = StatisticsRankCardView.defaultVisibleLimit,
        onClearSearch: (() -> Void)? = nil,
        onToggleExpanded: (() -> Void)? = nil
    ) {
        self.onClearSearch = onClearSearch
        self.onToggleExpanded = onToggleExpanded
        self.isExpanded = isExpanded
        titleLabel.stringValue = title
        let total = totalCount ?? ranks.count
        let canToggle = query.isEmpty && ranks.count > defaultLimit
        let visibleRanks: [StatisticsRank]
        if canToggle && !isExpanded {
            visibleRanks = Array(ranks.prefix(defaultLimit))
        } else {
            visibleRanks = ranks
        }

        if !query.isEmpty && total > 0 {
            countLabel.stringValue = "\(ranks.count) of \(total) \(total == 1 ? "entry" : "entries")"
        } else if canToggle && !isExpanded {
            countLabel.stringValue = "Top \(visibleRanks.count) of \(total)"
        } else {
            countLabel.stringValue = "\(ranks.count) \(ranks.count == 1 ? "entry" : "entries")"
        }

        // Keep created row views installed and toggle visibility so NSStackView
        // detaches hidden rows from layout without remove/re-add constraint churn.
        while allRows.count < visibleRanks.count {
            let row = StatisticsRankRowView()
            rowViewCreationCount += 1
            allRows.append(row)
        }
        for (index, row) in allRows.enumerated() {
            let visible = index < visibleRanks.count
            if visible {
                if row.superview == nil { rowsStack.addArrangedSubview(row) }
                if row.isHidden { row.isHidden = false }
            } else if !row.isHidden {
                row.isHidden = true
            }
        }
        if rows.count != visibleRanks.count {
            rows = Array(allRows.prefix(visibleRanks.count))
        }
        let maxMetric: Double = {
            switch sort {
            case .plays: return Double(ranks.map(\.plays).max() ?? 0)
            case .time: return Double(ranks.map(\.milliseconds).max() ?? 0)
            case .skips: return Double(ranks.map(\.skips).max() ?? 0)
            case .name: return 0
            }
        }()
        for (index, rank) in visibleRanks.enumerated() {
            let value: Double = {
                switch sort {
                case .plays: return Double(rank.plays)
                case .time: return Double(rank.milliseconds)
                case .skips: return Double(rank.skips)
                case .name: return 0
                }
            }()
            let ratio = maxMetric > 0 ? value / maxMetric : 0
            rows[index].configure(
                rank: rank,
                position: index + 1,
                ratio: ratio,
                sort: sort,
                isLast: index == visibleRanks.count - 1
            )
        }
        if emptyLabel.stringValue != emptyMessage {
            emptyLabel.stringValue = emptyMessage
        }
        let showEmpty = visibleRanks.isEmpty
        rowsStack.isHidden = showEmpty
        emptyContainer.isHidden = !showEmpty
        emptyLabel.isHidden = !showEmpty
        emptyClearButton.isHidden = !(showEmpty && !query.isEmpty && total > 0 && onClearSearch != nil)

        footerContainer.isHidden = !canToggle
        if canToggle {
            let toggleTitle = isExpanded ? "Show top \(defaultLimit)" : "Show all \(ranks.count)"
            let symbol = isExpanded ? "chevron.up" : "chevron.down"
            toggleButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            toggleButton.attributedTitle = NSAttributedString(string: toggleTitle, attributes: [
                .font: InsightType.system(11.5, .semibold),
                .foregroundColor: InsightPalette.violetDeep
            ])
            toggleButton.setAccessibilityLabel("\(toggleTitle) \(title.lowercased())")
        }
    }

    /// Detaches currently hidden row views from the hierarchy when the card is
    /// hidden or swapped out, so off-mode layout never pays for them; they stay
    /// retained and are reattached lazily if search widens the visible result.
    func parkHiddenRows() {
        for row in allRows where row.isHidden {
            if row.superview != nil { row.removeFromSuperview() }
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if !footerContainer.isHidden {
            let rect = toggleButton.convert(toggleButton.bounds, to: self)
            addCursorRect(rect, cursor: .pointingHand)
        }
    }
}

// MARK: - Statistics view

final class StatisticsView: NSView, NSSearchFieldDelegate, AppearanceRefreshable {
    private(set) var archive: StatisticsArchive?
    let sourcePath: String?
    private(set) var periods: [StatisticsPeriod] = []
    private(set) var selectedPeriodKey: String?
    private(set) var sort: StatisticsSort = .plays
    private(set) var mode: StatisticsMode = .rankings
    private(set) var searchQuery: String = ""
    private(set) var displayedArtists: [StatisticsRank] = []
    private(set) var displayedSongs: [StatisticsRank] = []
    private(set) var artistsExpanded = false
    private(set) var songsExpanded = false
    private var sortedArtists: [StatisticsRank] = []
    private var sortedSongs: [StatisticsRank] = []
    private struct PeriodRankings {
        let artists: [StatisticsRank]
        let songs: [StatisticsRank]
    }
    private var rankingsCache: [String: [StatisticsSort: PeriodRankings]] = [:]
    private var foldedRankNames: [String: String] = [:]
    private var periodMenuBase: [InsightPeriodMenuButton.InsightPeriodMenuItem] = []
    var cachedRankingPeriodCount: Int { rankingsCache.count }
    let missingStateView: StatisticsMissingStateView?
    private let periodControlGroup = NSView()

    let scrollView = NSScrollView()
    let document = FlippedView()
    let previousButton = InsightIconButton(symbolName: "chevron.left", accessibilityLabel: "Older period", toolTip: "Older period")
    let nextButton = InsightIconButton(symbolName: "chevron.right", accessibilityLabel: "Newer period", toolTip: "Newer period")
    let periodButton = InsightPeriodMenuButton()
    let modeControl = StatisticsModeControl()
    private let modeHintLabel = NSTextField(labelWithString: "")
    let sortControl = NSSegmentedControl(
        labels: StatisticsSort.allCases.map(\.title),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    let searchField = NSSearchField()
    private let clearSearchButton = InsightActionButton(title: "Clear", style: .quiet)
    let summaryCard = StatisticsSummaryCard()
    let artistsCard = StatisticsRankCardView()
    let songsCard = StatisticsRankCardView()
    let songExplorer: SongExplorerView
    let periodPositionLabel = NSTextField(labelWithString: "")
    let rankingCountLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "Statistics")
    private let subtitleLabel = NSTextField(labelWithString: "Recorded plays, skips and top listening patterns across periods.")
    let cardsRow = NSView()
    private let rankingsContainer = NSView()
    private let modeContentContainer = NSView()
    private var modeContentConstraints: [NSLayoutConstraint] = []
    private let contentStack = NSStackView()

    init(archive: StatisticsArchive?, sourcePath: String?, songsArchive: SongsArchive? = nil, loadSongsAsync: Bool = false) {
        let normalized = archive.flatMap { StatisticsArchive.normalized($0) }
        self.archive = normalized
        self.sourcePath = sourcePath
        let ordered = normalized?.periods ?? []
        if let songsArchive {
            self.songExplorer = SongExplorerView(archive: songsArchive, sourcePath: sourcePath)
        } else if loadSongsAsync {
            self.songExplorer = SongExplorerView(prepared: nil, sourcePath: sourcePath, loadAsync: true)
        } else {
            self.songExplorer = SongExplorerView(
                archive: SongsArchive.load(beside: sourcePath),
                sourcePath: sourcePath
            )
        }

        if ordered.isEmpty {
            let title: String
            let message: String
            if archive == nil {
                title = "Statistics not found"
                message = "Statistics summarize Daily Tracks audio, excluding explicit Apple radio stations. Place the private statistics.json (schema version 1) beside dashboard.json, then reopen this section."
            } else {
                title = "Statistics unavailable"
                message = "statistics.json could not be read as schema version 1. Rebuild it with dated periods, non-negative counts and valid rank entries."
            }
            missingStateView = StatisticsMissingStateView(title: title, message: message)
            super.init(frame: .zero)
            wantsLayer = true
            setLayerBackground(InsightPalette.ivory)
            setAccessibilityLabel("Statistics unavailable")
            let state = missingStateView!
            state.translatesAutoresizingMaskIntoConstraints = false
            addSubview(state)
            NSLayoutConstraint.activate([
                state.leadingAnchor.constraint(equalTo: leadingAnchor),
                state.trailingAnchor.constraint(equalTo: trailingAnchor),
                state.topAnchor.constraint(equalTo: topAnchor),
                state.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            return
        }

        missingStateView = nil
        super.init(frame: .zero)
        wantsLayer = true
        setLayerBackground(InsightPalette.ivory)
        setAccessibilityLabel("Statistics")
        periods = ordered
        selectedPeriodKey = (ordered.first { $0.key == "all" } ?? ordered.last)?.key
        buildContent()
        if let key = selectedPeriodKey {
            applyPeriod(key: key, scrollToTop: false, animated: false)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        if layer != nil { setLayerBackground(InsightPalette.ivory) }
        if periodControlGroup.layer != nil {
            periodControlGroup.setLayerBackground(InsightPalette.surface)
            periodControlGroup.setLayerBorder(StatisticsTone.hairline)
        }
        needsDisplay = true
    }

    var periodKeys: [String] { periods.map(\.key) }

    // MARK: Construction

    /// Cancels any pending background song history decoding when leaving Statistics.
    func cancelPendingLoads() {
        songExplorer.cancelLoading()
        artistsCard.parkHiddenRows()
        songsCard.parkHiddenRows()
    }

    /// Applies pre-decoded song explorer data produced off the main actor.
    func applyPreparedSongs(_ data: SongExplorerPreparedData) {
        songExplorer.applyPrepared(data)
    }

    private func buildContent() {
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.horizontalScrollElasticity = .none
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        document.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = document

        titleLabel.font = InsightType.system(28, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = InsightType.system(13, .regular)
        subtitleLabel.textColor = StatisticsTone.secondaryInk
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleStack = NSStackView(views: [titleLabel, subtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 4
        titleStack.translatesAutoresizingMaskIntoConstraints = false

        // Integrated border-light period navigator placed cleanly beside the title.
        periodControlGroup.wantsLayer = true
        periodControlGroup.layer?.cornerRadius = 12
        periodControlGroup.layer?.cornerCurve = .continuous
        periodControlGroup.setLayerBackground(InsightPalette.surface)
        periodControlGroup.setLayerBorder(StatisticsTone.hairline)
        periodControlGroup.layer?.borderWidth = 0.5
        periodControlGroup.translatesAutoresizingMaskIntoConstraints = false

        previousButton.target = self
        previousButton.action = #selector(showOlderPeriod)
        previousButton.translatesAutoresizingMaskIntoConstraints = false

        periodButton.translatesAutoresizingMaskIntoConstraints = false
        periodButton.onSelect = { [weak self] key in
            self?.selectPeriod(key: key)
        }
        periodButton.setContentHuggingPriority(.required, for: .horizontal)
        periodButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        nextButton.target = self
        nextButton.action = #selector(showNewerPeriod)
        nextButton.translatesAutoresizingMaskIntoConstraints = false

        periodControlGroup.addSubview(previousButton)
        periodControlGroup.addSubview(periodButton)
        periodControlGroup.addSubview(nextButton)
        NSLayoutConstraint.activate([
            periodControlGroup.heightAnchor.constraint(equalToConstant: 40),
            previousButton.leadingAnchor.constraint(equalTo: periodControlGroup.leadingAnchor, constant: 6),
            previousButton.centerYAnchor.constraint(equalTo: periodControlGroup.centerYAnchor),
            periodButton.leadingAnchor.constraint(equalTo: previousButton.trailingAnchor, constant: 6),
            periodButton.centerYAnchor.constraint(equalTo: periodControlGroup.centerYAnchor),
            periodButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 124),
            nextButton.leadingAnchor.constraint(equalTo: periodButton.trailingAnchor, constant: 6),
            nextButton.trailingAnchor.constraint(equalTo: periodControlGroup.trailingAnchor, constant: -6),
            nextButton.centerYAnchor.constraint(equalTo: periodControlGroup.centerYAnchor)
        ])

        periodPositionLabel.font = InsightType.digits(11, .medium)
        periodPositionLabel.textColor = StatisticsTone.mutedInk
        periodPositionLabel.alignment = .right
        periodPositionLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        periodPositionLabel.translatesAutoresizingMaskIntoConstraints = false

        let rightHeaderStack = NSStackView(views: [periodControlGroup, periodPositionLabel])
        rightHeaderStack.orientation = .vertical
        rightHeaderStack.alignment = .trailing
        rightHeaderStack.spacing = 4
        rightHeaderStack.translatesAutoresizingMaskIntoConstraints = false
        rightHeaderStack.setContentHuggingPriority(.required, for: .horizontal)
        rightHeaderStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(titleStack)
        headerRow.addSubview(rightHeaderStack)
        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            titleStack.trailingAnchor.constraint(lessThanOrEqualTo: rightHeaderStack.leadingAnchor, constant: -16),
            titleStack.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            titleStack.topAnchor.constraint(greaterThanOrEqualTo: headerRow.topAnchor),
            titleStack.bottomAnchor.constraint(lessThanOrEqualTo: headerRow.bottomAnchor),

            rightHeaderStack.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            rightHeaderStack.topAnchor.constraint(equalTo: headerRow.topAnchor),
            rightHeaderStack.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor)
        ])

        summaryCard.translatesAutoresizingMaskIntoConstraints = false

        // Crisp segmented mode bar right below the period summary card.
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        modeControl.setSongCount(songExplorer.archive?.songs.count)
        modeControl.onSelect = { [weak self] newMode in
            self?.setMode(newMode)
        }
        songExplorer.onArchiveUpdated = { [weak self] archive in
            self?.modeControl.setSongCount(archive?.songs.count)
        }

        modeHintLabel.font = InsightType.system(11.5, .regular)
        modeHintLabel.textColor = StatisticsTone.mutedInk
        modeHintLabel.lineBreakMode = .byTruncatingTail
        modeHintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        modeHintLabel.translatesAutoresizingMaskIntoConstraints = false

        let modeBarRow = NSView()
        modeBarRow.translatesAutoresizingMaskIntoConstraints = false
        modeBarRow.addSubview(modeControl)
        modeBarRow.addSubview(modeHintLabel)
        NSLayoutConstraint.activate([
            modeControl.leadingAnchor.constraint(equalTo: modeBarRow.leadingAnchor),
            modeControl.topAnchor.constraint(equalTo: modeBarRow.topAnchor),
            modeControl.bottomAnchor.constraint(equalTo: modeBarRow.bottomAnchor),
            modeHintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: modeControl.trailingAnchor, constant: 12),
            modeHintLabel.trailingAnchor.constraint(equalTo: modeBarRow.trailingAnchor),
            modeHintLabel.centerYAnchor.constraint(equalTo: modeControl.centerYAnchor)
        ])

        // Rankings header with sort within displayed results.
        let rankingsTitle = NSTextField(labelWithString: "Ranked artists & songs")
        rankingsTitle.font = InsightType.system(16.5, .semibold)
        rankingsTitle.textColor = InsightPalette.graphite
        rankingsTitle.lineBreakMode = .byTruncatingTail
        rankingsTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        rankingCountLabel.font = InsightType.system(12, .regular)
        rankingCountLabel.textColor = StatisticsTone.secondaryInk
        rankingCountLabel.lineBreakMode = .byTruncatingTail
        rankingCountLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let rankingsLeft = NSStackView(views: [rankingsTitle, rankingCountLabel])
        rankingsLeft.orientation = .vertical
        rankingsLeft.alignment = .leading
        rankingsLeft.spacing = 2
        rankingsLeft.translatesAutoresizingMaskIntoConstraints = false

        sortControl.target = self
        sortControl.action = #selector(sortChanged(_:))
        sortControl.segmentStyle = .rounded
        sortControl.controlSize = .regular
        sortControl.font = InsightType.system(11.5, .medium)
        sortControl.selectedSegment = StatisticsSort.plays.rawValue
        sortControl.setAccessibilityLabel("Sort displayed rankings")
        for (index, option) in StatisticsSort.allCases.enumerated() {
            sortControl.setWidth(60, forSegment: index)
            sortControl.setToolTip("Sort displayed top results by \(option.title.lowercased())", forSegment: index)
        }
        sortControl.translatesAutoresizingMaskIntoConstraints = false
        sortControl.setContentHuggingPriority(.required, for: .horizontal)
        sortControl.setContentCompressionResistancePriority(.required, for: .horizontal)

        let rankingsHeaderRow = NSView()
        rankingsHeaderRow.translatesAutoresizingMaskIntoConstraints = false
        rankingsHeaderRow.addSubview(rankingsLeft)
        rankingsHeaderRow.addSubview(sortControl)
        NSLayoutConstraint.activate([
            rankingsLeft.leadingAnchor.constraint(equalTo: rankingsHeaderRow.leadingAnchor),
            rankingsLeft.topAnchor.constraint(equalTo: rankingsHeaderRow.topAnchor),
            rankingsLeft.bottomAnchor.constraint(equalTo: rankingsHeaderRow.bottomAnchor),
            rankingsLeft.trailingAnchor.constraint(lessThanOrEqualTo: sortControl.leadingAnchor, constant: -12),
            sortControl.trailingAnchor.constraint(equalTo: rankingsHeaderRow.trailingAnchor),
            sortControl.centerYAnchor.constraint(equalTo: rankingsHeaderRow.centerYAnchor)
        ])

        // Native search stays scoped to the displayed top 100 per ranked list.
        searchField.placeholderString = "Search ranked artists & songs"
        searchField.controlSize = .regular
        searchField.font = InsightType.system(12.5, .regular)
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.delegate = self
        searchField.toolTip = "Search within the top 100 ranked artists and songs for the selected period"
        searchField.setAccessibilityLabel("Search ranked artists and songs within top 100")
        searchField.setAccessibilityHelp("Filters the ranked lists in the selected period. Search covers the top 100 entries for each list. Press Escape or use the clear button to restore all results.")
        searchField.translatesAutoresizingMaskIntoConstraints = false

        clearSearchButton.target = self
        clearSearchButton.action = #selector(clearSearch)
        clearSearchButton.isHidden = true
        clearSearchButton.toolTip = "Restore all ranked entries (Esc)"
        clearSearchButton.setAccessibilityLabel("Clear search filter")
        clearSearchButton.translatesAutoresizingMaskIntoConstraints = false

        let scopeBadge = InsightBadgeLabel(
            text: "Top 100 per list",
            textColor: StatisticsTone.secondaryInk,
            background: StatisticsTone.softSurface,
            font: InsightType.system(10.5, .medium),
            horizontalInset: 8, verticalInset: 3.5
        )
        scopeBadge.setAccessibilityLabel("Search scope: top 100 artists and top 100 songs")
        scopeBadge.translatesAutoresizingMaskIntoConstraints = false

        let searchRow = NSView()
        searchRow.translatesAutoresizingMaskIntoConstraints = false
        searchRow.addSubview(searchField)
        searchRow.addSubview(clearSearchButton)
        searchRow.addSubview(scopeBadge)

        let rankingsRow = NSView()
        rankingsRow.translatesAutoresizingMaskIntoConstraints = false
        rankingsRow.addSubview(rankingsHeaderRow)
        rankingsRow.addSubview(searchRow)
        let preferredSearchWidth = searchField.widthAnchor.constraint(equalToConstant: 360)
        preferredSearchWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            rankingsHeaderRow.leadingAnchor.constraint(equalTo: rankingsRow.leadingAnchor),
            rankingsHeaderRow.trailingAnchor.constraint(equalTo: rankingsRow.trailingAnchor),
            rankingsHeaderRow.topAnchor.constraint(equalTo: rankingsRow.topAnchor),
            searchRow.leadingAnchor.constraint(equalTo: rankingsRow.leadingAnchor),
            searchRow.trailingAnchor.constraint(equalTo: rankingsRow.trailingAnchor),
            searchRow.topAnchor.constraint(equalTo: rankingsHeaderRow.bottomAnchor, constant: 10),
            searchRow.bottomAnchor.constraint(equalTo: rankingsRow.bottomAnchor),

            searchField.leadingAnchor.constraint(equalTo: searchRow.leadingAnchor),
            searchField.centerYAnchor.constraint(equalTo: searchRow.centerYAnchor),
            searchField.heightAnchor.constraint(equalToConstant: 28),
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            preferredSearchWidth,
            clearSearchButton.leadingAnchor.constraint(equalTo: searchField.trailingAnchor, constant: 8),
            clearSearchButton.centerYAnchor.constraint(equalTo: searchRow.centerYAnchor),
            clearSearchButton.trailingAnchor.constraint(lessThanOrEqualTo: scopeBadge.leadingAnchor, constant: -10),
            scopeBadge.trailingAnchor.constraint(equalTo: searchRow.trailingAnchor),
            scopeBadge.centerYAnchor.constraint(equalTo: searchRow.centerYAnchor),
            searchRow.heightAnchor.constraint(equalToConstant: 28)
        ])

        artistsCard.translatesAutoresizingMaskIntoConstraints = false
        songsCard.translatesAutoresizingMaskIntoConstraints = false
        cardsRow.translatesAutoresizingMaskIntoConstraints = false
        cardsRow.addSubview(artistsCard)
        cardsRow.addSubview(songsCard)
        let artistsBottom = cardsRow.bottomAnchor.constraint(equalTo: artistsCard.bottomAnchor)
        artistsBottom.priority = .defaultHigh
        let songsBottom = cardsRow.bottomAnchor.constraint(equalTo: songsCard.bottomAnchor)
        songsBottom.priority = NSLayoutConstraint.Priority(749)
        NSLayoutConstraint.activate([
            artistsCard.leadingAnchor.constraint(equalTo: cardsRow.leadingAnchor),
            artistsCard.topAnchor.constraint(equalTo: cardsRow.topAnchor),
            songsCard.leadingAnchor.constraint(equalTo: artistsCard.trailingAnchor, constant: 16),
            songsCard.trailingAnchor.constraint(equalTo: cardsRow.trailingAnchor),
            songsCard.topAnchor.constraint(equalTo: cardsRow.topAnchor),
            songsCard.widthAnchor.constraint(equalTo: artistsCard.widthAnchor),
            cardsRow.bottomAnchor.constraint(greaterThanOrEqualTo: artistsCard.bottomAnchor),
            cardsRow.bottomAnchor.constraint(greaterThanOrEqualTo: songsCard.bottomAnchor),
            artistsBottom, songsBottom
        ])

        rankingsContainer.translatesAutoresizingMaskIntoConstraints = false
        rankingsRow.translatesAutoresizingMaskIntoConstraints = false
        cardsRow.translatesAutoresizingMaskIntoConstraints = false
        contentStack.setContentHuggingPriority(.required, for: .vertical)
        modeContentContainer.setContentHuggingPriority(.required, for: .vertical)
        rankingsContainer.setContentHuggingPriority(.required, for: .vertical)
        rankingsRow.setContentHuggingPriority(.required, for: .vertical)
        searchRow.setContentHuggingPriority(.required, for: .vertical)
        cardsRow.setContentHuggingPriority(.required, for: .vertical)
        rankingsContainer.addSubview(rankingsRow)
        rankingsContainer.addSubview(cardsRow)
        NSLayoutConstraint.activate([
            rankingsRow.leadingAnchor.constraint(equalTo: rankingsContainer.leadingAnchor),
            rankingsRow.trailingAnchor.constraint(equalTo: rankingsContainer.trailingAnchor),
            rankingsRow.topAnchor.constraint(equalTo: rankingsContainer.topAnchor),
            cardsRow.leadingAnchor.constraint(equalTo: rankingsContainer.leadingAnchor),
            cardsRow.trailingAnchor.constraint(equalTo: rankingsContainer.trailingAnchor),
            cardsRow.topAnchor.constraint(equalTo: rankingsRow.bottomAnchor, constant: 12),
            cardsRow.bottomAnchor.constraint(equalTo: rankingsContainer.bottomAnchor)
        ])

        modeContentContainer.translatesAutoresizingMaskIntoConstraints = false
        songExplorer.translatesAutoresizingMaskIntoConstraints = false

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        for view in [headerRow, summaryCard, modeBarRow, modeContentContainer] as [NSView] {
            contentStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        contentStack.setCustomSpacing(14, after: summaryCard)
        contentStack.setCustomSpacing(14, after: modeBarRow)
        document.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            document.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.contentView.heightAnchor),

            contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 20),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -28),
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 1080)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = .defaultHigh
        fill.isActive = true
        // Keep content top-aligned at its natural height. The required
        // `contentStack.bottom <= document.bottom - 28` above lets the scroll
        // document grow for long lists without stretching short search/empty
        // results to fill the viewport.
        let docFill = document.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor)
        docFill.priority = .init(200)
        docFill.isActive = true

        installModeContent(mode, scrollToTop: false)
    }

    // MARK: Mode switching

    /// Switches between the balanced Rankings cards and the full-area Song
    /// explorer without cancelling any in-flight background song load.
    func setMode(_ newMode: StatisticsMode, scrollToTop: Bool = true) {
        let changed = mode != newMode
        if mode == .rankings && newMode != .rankings {
            artistsCard.parkHiddenRows()
            songsCard.parkHiddenRows()
        }
        mode = newMode
        modeControl.setSelectedMode(newMode)
        if changed || modeContentContainer.subviews.isEmpty {
            installModeContent(newMode, scrollToTop: scrollToTop)
            if changed {
                Motion.pulse(
                    modeContentContainer,
                    from: 0.8,
                    duration: Motion.quick,
                    curve: .enter,
                    key: "motion.mode"
                )
            }
        } else if scrollToTop, scrollView.documentVisibleRect.minY > 0 {
            document.scroll(.zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    private func installModeContent(_ activeMode: StatisticsMode, scrollToTop: Bool) {
        NSLayoutConstraint.deactivate(modeContentConstraints)
        modeContentConstraints.removeAll()
        for subview in modeContentContainer.subviews {
            subview.removeFromSuperview()
        }
        let targetView: NSView = activeMode == .rankings ? rankingsContainer : songExplorer
        modeContentContainer.addSubview(targetView)
        let constraints = [
            targetView.leadingAnchor.constraint(equalTo: modeContentContainer.leadingAnchor),
            targetView.trailingAnchor.constraint(equalTo: modeContentContainer.trailingAnchor),
            targetView.topAnchor.constraint(equalTo: modeContentContainer.topAnchor),
            targetView.bottomAnchor.constraint(equalTo: modeContentContainer.bottomAnchor)
        ]
        NSLayoutConstraint.activate(constraints)
        modeContentConstraints = constraints
        updateModeHint()

        if scrollToTop, scrollView.documentVisibleRect.minY > 0 {
            document.scroll(.zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        needsLayout = true
    }

    private func updateModeHint() {
        switch mode {
        case .rankings:
            modeHintLabel.stringValue = "Period-scoped top 100 · showing top \(StatisticsRankCardView.defaultVisibleLimit) by default"
        case .songExplorer:
            modeHintLabel.stringValue = "All-time searchable catalog beyond the top 100"
        }
    }

    /// Expands or collapses the Ranked artists card to show all entries or top 20.
    func setArtistsExpanded(_ expanded: Bool) {
        guard artistsExpanded != expanded else { return }
        artistsExpanded = expanded
        refreshRankings()
    }

    /// Expands or collapses the Ranked songs card to show all entries or top 20.
    func setSongsExpanded(_ expanded: Bool) {
        guard songsExpanded != expanded else { return }
        songsExpanded = expanded
        refreshRankings()
    }

    // MARK: Period and sorting state

    func selectPeriod(key: String) {
        guard let period = periods.first(where: { $0.key == key }) else { return }
        applyPeriod(key: period.key, scrollToTop: true, animated: true)
    }

    /// Negative steps older, positive newer in chronological picker order.
    @discardableResult
    func stepPeriod(_ delta: Int) -> Bool {
        guard let key = selectedPeriodKey,
              let index = periods.firstIndex(where: { $0.key == key }),
              periods.indices.contains(index + delta) else { return false }
        applyPeriod(key: periods[index + delta].key, scrollToTop: true, animated: true)
        return true
    }

    /// Sorts only the currently displayed top results; does not re-rank from
    /// entries beyond the top 100.
    func setSort(_ newSort: StatisticsSort) {
        guard sort != newSort || sortControl.selectedSegment != newSort.rawValue else { return }
        sort = newSort
        sortControl.selectedSegment = newSort.rawValue
        refreshRankings()
        Motion.pulse(cardsRow, from: 0.88, duration: Motion.micro, curve: .enter, key: "motion.sort")
    }

    private func applyPeriod(key: String, scrollToTop: Bool, animated: Bool) {
        guard let index = periods.firstIndex(where: { $0.key == key }) else { return }
        let period = periods[index]
        if selectedPeriodKey != key {
            artistsExpanded = false
            songsExpanded = false
        }
        selectedPeriodKey = key
        let title = StatisticsPresentation.periodTitle(for: key)
        periodButton.setTitle(title)

        if periodMenuBase.isEmpty {
            var menuPeriods = periods.filter { $0.key == "all" }
            menuPeriods.append(contentsOf: periods.filter { $0.key != "all" }.reversed())
            periodMenuBase = menuPeriods.map { item in
                let itemTitle = StatisticsPresentation.periodTitle(for: item.key)
                let duration = FormatSupport.formatDuration(milliseconds: item.milliseconds)
                return InsightPeriodMenuButton.InsightPeriodMenuItem(
                    key: item.key,
                    title: "\(itemTitle) · \(item.plays) plays · \(duration)",
                    selected: false
                )
            }
        }
        periodButton.menuItems = periodMenuBase.map { item in
            InsightPeriodMenuButton.InsightPeriodMenuItem(
                key: item.key,
                title: item.title,
                selected: item.key == key
            )
        }
        previousButton.isEnabled = index > 0
        nextButton.isEnabled = index < periods.count - 1
        periodPositionLabel.stringValue = "Period \(index + 1) of \(periods.count)"

        let sourceSummary = StatisticsPresentation.sourceSummary(
            sourcePath: sourcePath,
            through: archive?.through ?? "",
            periodCount: periods.count
        )
        let tooltip: String? = sourcePath.map {
            "\($0)\n\(StatisticsArchive.fileName) in the same folder · Daily Tracks audio excluding explicit Apple radio stations"
        }
        summaryCard.update(period: period, sourceSummary: sourceSummary, sourceToolTip: tooltip)
        refreshRankings(for: period)

        if scrollToTop {
            document.scroll(.zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        guard animated, !Motion.systemReduceMotion else {
            Motion.settle(summaryCard)
            Motion.settle(cardsRow)
            return
        }
        Motion.pulse(summaryCard, from: 0.78, duration: Motion.quick, curve: .enter)
        Motion.pulse(cardsRow, from: 0.78, duration: Motion.quick, curve: .enter)
    }

    private func rankings(for period: StatisticsPeriod) -> [StatisticsSort: PeriodRankings] {
        if let cached = rankingsCache[period.key] { return cached }
        var prepared: [StatisticsSort: PeriodRankings] = [:]
        for option in StatisticsSort.allCases {
            prepared[option] = PeriodRankings(
                artists: StatisticsPresentation.sort(period.artists, by: option),
                songs: StatisticsPresentation.sort(period.songs, by: option)
            )
        }
        rankingsCache[period.key] = prepared
        return prepared
    }

    private func refreshRankings(for period: StatisticsPeriod? = nil) {
        guard let current = period ?? periods.first(where: { $0.key == selectedPeriodKey }) else { return }
        let currentRankings = rankings(for: current)
        if let selected = currentRankings[sort] {
            sortedArtists = selected.artists
            sortedSongs = selected.songs
        } else {
            sortedArtists = []
            sortedSongs = []
        }
        displayedArtists = filtered(sortedArtists)
        displayedSongs = filtered(sortedSongs)
        let periodTitle = StatisticsPresentation.periodTitle(for: current.key)
        let hideClear = searchQuery.isEmpty
        if clearSearchButton.isHidden != hideClear {
            clearSearchButton.isHidden = hideClear
        }

        let clearHandler: (() -> Void)? = { [weak self] in self?.clearSearch() }

        let artistsMessage: String
        if !displayedArtists.isEmpty {
            artistsMessage = ""
        } else if sortedArtists.isEmpty {
            artistsMessage = "No ranked artists for \(periodTitle)."
        } else {
            artistsMessage = "No ranked artists match \"\(searchQuery)\" for \(periodTitle). Search covers the top 100 ranked artists."
        }
        artistsCard.update(
            title: "Ranked artists",
            ranks: displayedArtists,
            emptyMessage: artistsMessage,
            totalCount: sortedArtists.count,
            query: searchQuery,
            sort: sort,
            isExpanded: artistsExpanded,
            onClearSearch: clearHandler,
            onToggleExpanded: { [weak self] in
                guard let self else { return }
                self.setArtistsExpanded(!self.artistsExpanded)
            }
        )

        let songsMessage: String
        if !displayedSongs.isEmpty {
            songsMessage = ""
        } else if sortedSongs.isEmpty {
            songsMessage = "No ranked songs for \(periodTitle)."
        } else {
            songsMessage = "No ranked songs match \"\(searchQuery)\" for \(periodTitle). Search covers the top 100 ranked songs."
        }
        songsCard.update(
            title: "Ranked songs",
            ranks: displayedSongs,
            emptyMessage: songsMessage,
            totalCount: sortedSongs.count,
            query: searchQuery,
            sort: sort,
            isExpanded: songsExpanded,
            onClearSearch: clearHandler,
            onToggleExpanded: { [weak self] in
                guard let self else { return }
                self.setSongsExpanded(!self.songsExpanded)
            }
        )

        if searchQuery.isEmpty {
            let limit = StatisticsRankCardView.defaultVisibleLimit
            let artistsTruncated = !artistsExpanded && displayedArtists.count > limit
            let songsTruncated = !songsExpanded && displayedSongs.count > limit
            if artistsTruncated || songsTruncated {
                let shownArtists = artistsTruncated ? limit : displayedArtists.count
                let shownSongs = songsTruncated ? limit : displayedSongs.count
                rankingCountLabel.stringValue = "Showing top \(shownArtists) of \(current.artists.count) artists · top \(shownSongs) of \(current.songs.count) songs"
            } else {
                rankingCountLabel.stringValue = "Top \(current.artists.count) artists · Top \(current.songs.count) songs · sorted in displayed results"
            }
        } else {
            rankingCountLabel.stringValue = "\(displayedArtists.count) of \(sortedArtists.count) artists · \(displayedSongs.count) of \(sortedSongs.count) songs · search within top 100"
        }
    }

    private func filtered(_ ranks: [StatisticsRank]) -> [StatisticsRank] {
        guard !searchQuery.isEmpty else { return ranks }
        let needle = searchQuery.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return ranks.filter { rank in
            let folded: String
            if let cached = foldedRankNames[rank.name] {
                folded = cached
            } else {
                folded = rank.name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                foldedRankNames[rank.name] = folded
            }
            return folded.contains(needle)
        }
    }

    /// Updates the native search field and filters both ranked lists in place,
    /// preserving the current period and sort selection.
    func setSearchQuery(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if searchField.stringValue != query {
            searchField.stringValue = query
        }
        guard searchQuery != trimmed else { return }
        searchQuery = trimmed
        refreshRankings()
    }

    /// Clears the search and restores the full sorted top results for the
    /// currently selected period.
    @objc func clearSearch() {
        setSearchQuery("")
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchField else { return }
        setSearchQuery(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchField, commandSelector == #selector(NSResponder.cancelOperation(_:)) else {
            return false
        }
        let hadText = !searchQuery.isEmpty || !searchField.stringValue.isEmpty
        if hadText {
            clearSearch()
            window?.makeFirstResponder(nil)
            return true
        }
        window?.makeFirstResponder(nil)
        return false
    }

    // MARK: Actions

    @objc private func showOlderPeriod() {
        _ = stepPeriod(-1)
    }

    @objc private func showNewerPeriod() {
        _ = stepPeriod(1)
    }

    @objc private func sortChanged(_ sender: NSSegmentedControl) {
        guard let option = StatisticsSort(rawValue: sender.selectedSegment) else { return }
        setSort(option)
    }

    @objc func searchChanged(_ sender: NSSearchField) {
        setSearchQuery(sender.stringValue)
    }
}

extension StatisticsMetricView {
    func refreshAppearance() {
        dotView.layer?.backgroundColor = resolvedCGColor(InsightPalette.violet)
        valueLabel.textColor = isAccent ? InsightPalette.violetDeep : InsightPalette.graphite
        footnoteLabel.textColor = StatisticsTone.mutedInk
    }
}
