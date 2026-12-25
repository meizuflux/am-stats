import AppKit
import QuartzCore

// Local accessible ink tokens (>= 4.5:1 contrast on #FFFFFF and #F7F7F3)
enum StatisticsTone {
    static let mutedInk = InsightPalette.mutedInk
    static let secondaryInk = InsightPalette.secondaryInk
    static var hairline: NSColor { InsightPalette.hairline }
    static let softSurface = InsightPalette.surfaceMuted
    static let rowHover = InsightPalette.surfaceHover
    static let barTrack = InsightPalette.surfaceMuted
    static let barTop = InsightPalette.violet
    static let barOther = Theme.barMuted
    static let barSkips = NSColor(hex: 0xE09A82, alpha: 0.75)
    static let barSkipsTop = NSColor(hex: 0xD98A6A)
}

// MARK: - Missing guidance

/// Full-size missing state for the optional private statistics handoff.
final class StatisticsMissingStateView: MissingStateHostView {
    var pathLabel: NSTextField { commandLabel }

    init(title: String, message: String) {
        super.init(
            title: title,
            message: message,
            symbolName: "chart.bar.xaxis",
            commandText: "analysis/local/statistics.json",
            prompt: nil,
            caption: StatePresentation.pathCaption,
            copyAccessibilityLabel: "Copy expected statistics path",
            accessibilityLabel: "Statistics unavailable",
            accessibilityHelp: "\(title). \(message)"
        )
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Summary card

final class StatisticsMetricView: NSView {
    private let captionLabel = NSTextField(labelWithString: "")
    let valueLabel = NSTextField(labelWithString: "")
    let footnoteLabel = NSTextField(labelWithString: "")
    let caption: String

    init(caption: String, value: String, accent: Bool = false) {
        self.caption = caption
        super.init(frame: .zero)

        captionLabel.attributedStringValue = NSAttributedString(string: caption.uppercased(), attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: accent ? InsightPalette.violetDeep : StatisticsTone.mutedInk,
            .kern: 0.7
        ])
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        captionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        valueLabel.font = InsightType.digits(accent ? 24 : 21, .semibold)
        valueLabel.textColor = accent ? InsightPalette.violetDeep : InsightPalette.graphite
        valueLabel.stringValue = value
        valueLabel.lineBreakMode = .byTruncatingTail
        // Keep metric values readable before equal-width distribution kicks in,
        // without forcing unsatisfiable conflicts on very narrow layouts.
        valueLabel.setContentCompressionResistancePriority(.init(760), for: .horizontal)
        valueLabel.setContentHuggingPriority(.required, for: .vertical)
        valueLabel.setAccessibilityLabel("\(caption), \(value)")

        footnoteLabel.font = InsightType.system(11, .regular)
        footnoteLabel.textColor = StatisticsTone.mutedInk
        footnoteLabel.usesSingleLineMode = false
        footnoteLabel.cell?.wraps = true
        footnoteLabel.cell?.isScrollable = false
        footnoteLabel.lineBreakMode = .byWordWrapping
        footnoteLabel.maximumNumberOfLines = 2
        footnoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footnoteLabel.setContentHuggingPriority(.required, for: .vertical)
        footnoteLabel.isHidden = true

        let stack = NSStackView(views: [captionLabel, valueLabel, footnoteLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.setCustomSpacing(2, after: valueLabel)
        stack.setHuggingPriority(.required, for: .vertical)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            captionLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            valueLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            footnoteLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor)
        ])
        setContentHuggingPriority(.required, for: .vertical)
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
        metricsRow.distribution = .fill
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

        let equalWidthConstraints = [
            timeMetric.widthAnchor.constraint(equalTo: playsMetric.widthAnchor),
            playsMetric.widthAnchor.constraint(equalTo: skipsMetric.widthAnchor),
            skipsMetric.widthAnchor.constraint(equalTo: activeMetric.widthAnchor)
        ]
        for constraint in equalWidthConstraints {
            // Stay above default label hugging (250) for balanced wide columns,
            // but yield to valueLabel compression resistance (760) when narrow.
            constraint.priority = .init(260)
        }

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

            equalWidthConstraints[0],
            equalWidthConstraints[1],
            equalWidthConstraints[2],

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
        sourceLabel.setAccessibilityLabel("Statistics source: \(sourceToolTip ?? sourceSummary)")
        setAccessibilityLabel("Statistics for \(title): \(rangeLabel.stringValue), \(FormatSupport.formatDuration(milliseconds: period.milliseconds)) recorded, \(period.plays) Apple plays, \(period.skips) Apple skips, \(period.activeDays) active days.")
    }

    private static func integer(_ value: Int) -> String {
        FormatSupport.groupedInteger(value)
    }
}

// MARK: - Ranked list cards

enum StatisticsRankKind: Equatable {
    case artist
    case song
}

final class StatisticsRankRowView: NSView {
    let cover = AlbumArtView(cornerStyle: .rounded(radius: 4))
    let rankLabel = NSTextField(labelWithString: "")
    let nameLabel = NSTextField(labelWithString: "")
    let metricsLabel = NSTextField(labelWithString: "")
    let timeLabel = NSTextField(labelWithString: "")
    private var configuredCoverKind: StatisticsRankKind?
    private var configuredCoverName: String?
    private var configuredCovers: CoverLibrary?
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
    var onOpen: (() -> Void)?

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

        cover.translatesAutoresizingMaskIntoConstraints = false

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

        for view in [rankLabel, cover, nameLabel, metricsLabel, barTrack, timeLabel, separator] as [NSView] {
            addSubview(view)
        }

        let fillWidth = barFill.widthAnchor.constraint(equalToConstant: 0)
        barFillWidthConstraint = fillWidth

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 50),

            rankLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            rankLabel.widthAnchor.constraint(equalToConstant: 24),
            rankLabel.topAnchor.constraint(equalTo: topAnchor, constant: 9),

            cover.leadingAnchor.constraint(equalTo: rankLabel.trailingAnchor, constant: 6),
            cover.centerYAnchor.constraint(equalTo: centerYAnchor),
            cover.widthAnchor.constraint(equalToConstant: 28),
            cover.heightAnchor.constraint(equalToConstant: 28),

            nameLabel.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 8),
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

    func configure(
        rank: StatisticsRank,
        position: Int,
        ratio: Double = 0,
        sort: StatisticsSort = .plays,
        isLast: Bool = false,
        kind: StatisticsRankKind = .artist,
        covers: CoverLibrary? = nil,
        representativeSong: SongRecord? = nil
    ) {
        updateCover(
            rank: rank,
            kind: kind,
            covers: covers,
            representativeSong: representativeSong
        )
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
        } else {
            duration = formattedTime
        }
        separator.isHidden = isLast

        applyBarColors()
        barTrack.isHidden = (clamped <= 0)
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
            setAccessibilityLabel(positionLabel)
        }
    }

    private func updateCover(
        rank: StatisticsRank,
        kind: StatisticsRankKind,
        covers: CoverLibrary?,
        representativeSong: SongRecord?
    ) {
        if configuredCoverKind != kind || configuredCoverName != rank.name || configuredCovers !== covers {
            configuredCoverKind = kind
            configuredCoverName = rank.name
            configuredCovers = covers
            switch kind {
            case .artist:
                cover.display(using: covers, artist: rank.name)
            case .song:
                cover.display(using: covers, title: rank.name)
            }
        }
        let tooltip: String
        let accessibility: String
        switch kind {
        case .artist:
            if let song = representativeSong {
                let artist = song.displayArtist ?? rank.name
                tooltip = "Representative song cover: \(song.title) · \(artist)"
                accessibility = "Representative song cover for \(song.title) by \(artist)"
            } else {
                tooltip = "Cover for \(rank.name)"
                accessibility = "Cover for \(rank.name)"
            }
        case .song:
            if let song = representativeSong {
                let artist = song.displayArtist ?? "Unknown artist"
                tooltip = "Song cover: \(song.title) · \(artist)"
                accessibility = "Song cover for \(song.title) by \(artist)"
            } else {
                tooltip = "Cover for \(rank.name)"
                accessibility = "Cover for \(rank.name)"
            }
        }
        if cover.toolTip != tooltip { cover.toolTip = tooltip }
        if cover.accessibilityText != accessibility { cover.accessibilityText = accessibility }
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

    override func mouseDown(with event: NSEvent) {
        if let onOpen {
            onOpen()
        } else {
            super.mouseDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onOpen else { return super.accessibilityPerformPress() }
        onOpen()
        return true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if onOpen != nil {
            addCursorRect(bounds, cursor: .pointingHand)
        }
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
    var onOpenRank: ((StatisticsRank) -> Void)?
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
        kind: StatisticsRankKind = .artist,
        covers: CoverLibrary? = nil,
        catalog: ArtworkCatalogIndex? = nil,
        onClearSearch: (() -> Void)? = nil,
        onToggleExpanded: (() -> Void)? = nil,
        onOpen: ((StatisticsRank) -> Void)? = nil
    ) {
        self.onClearSearch = onClearSearch
        self.onToggleExpanded = onToggleExpanded
        self.onOpenRank = onOpen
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
            }
        }()
        for (index, rank) in visibleRanks.enumerated() {
            let value: Double = {
                switch sort {
                case .plays: return Double(rank.plays)
                case .time: return Double(rank.milliseconds)
                case .skips: return Double(rank.skips)
                }
            }()
            let ratio = maxMetric > 0 ? value / maxMetric : 0
            let representativeSong: SongRecord?
            switch kind {
            case .artist:
                representativeSong = catalog?.resolve(title: nil, artist: rank.name)
            case .song:
                representativeSong = catalog?.resolve(title: rank.name, artist: nil)
            }
            rows[index].configure(
                rank: rank,
                position: index + 1,
                ratio: ratio,
                sort: sort,
                isLast: index == visibleRanks.count - 1,
                kind: kind,
                covers: covers,
                representativeSong: representativeSong
            )
            rows[index].onOpen = onOpen.map { callback in
                { callback(rank) }
            }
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
