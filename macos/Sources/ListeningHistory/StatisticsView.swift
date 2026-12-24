import AppKit
import QuartzCore

// MARK: - Missing guidance

/// Full-size missing state for the optional private statistics handoff.
final class StatisticsMissingStateView: NSView {
    let titleText: String
    let messageText: String
    let pathLabel = NSTextField(labelWithString: "analysis/local/statistics.json")
    private let card = InsightSurfaceView()

    init(title: String, message: String) {
        titleText = title
        messageText = message
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = InsightPalette.ivory.cgColor
        setAccessibilityLabel("Statistics unavailable")

        card.translatesAutoresizingMaskIntoConstraints = false
        card.cornerRadius = 20
        addSubview(card)

        let icon = NSImageView(image: NSImage(systemSymbolName: "chart.bar.xaxis", accessibilityDescription: nil)!)
        icon.contentTintColor = InsightPalette.violet
        icon.symbolConfiguration = .init(pointSize: 22, weight: .semibold)
        icon.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = InsightType.system(20, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let detailLabel = NSTextField(wrappingLabelWithString: message)
        detailLabel.font = InsightType.system(13, .regular)
        detailLabel.textColor = InsightPalette.secondary
        detailLabel.maximumNumberOfLines = 0
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let pathBox = NSView()
        pathBox.wantsLayer = true
        pathBox.layer?.cornerRadius = 10
        pathBox.layer?.cornerCurve = .continuous
        pathBox.layer?.backgroundColor = InsightPalette.violetSoft.cgColor
        pathBox.layer?.borderColor = InsightPalette.violetBorder.cgColor
        pathBox.layer?.borderWidth = 1
        pathBox.translatesAutoresizingMaskIntoConstraints = false

        let caption = NSTextField(labelWithString: "PRIVATE HANDOFF")
        caption.attributedStringValue = NSAttributedString(string: "PRIVATE HANDOFF", attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightPalette.violetDeep,
            .kern: 0.8
        ])
        caption.translatesAutoresizingMaskIntoConstraints = false

        pathLabel.font = InsightType.digits(12.5, .semibold)
        pathLabel.textColor = InsightPalette.graphite
        pathLabel.isSelectable = true
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setAccessibilityLabel("Expected path \(pathLabel.stringValue)")
        pathLabel.translatesAutoresizingMaskIntoConstraints = false

        pathBox.addSubview(caption)
        pathBox.addSubview(pathLabel)

        let stack = NSStackView(views: [icon, titleLabel, detailLabel, pathBox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 560),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 32),
            card.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -32),

            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 26),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -26),

            titleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            pathBox.widthAnchor.constraint(equalTo: stack.widthAnchor),
            caption.leadingAnchor.constraint(equalTo: pathBox.leadingAnchor, constant: 14),
            caption.trailingAnchor.constraint(lessThanOrEqualTo: pathBox.trailingAnchor, constant: -14),
            caption.topAnchor.constraint(equalTo: pathBox.topAnchor, constant: 10),
            pathLabel.leadingAnchor.constraint(equalTo: pathBox.leadingAnchor, constant: 14),
            pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: pathBox.trailingAnchor, constant: -14),
            pathLabel.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 4),
            pathLabel.bottomAnchor.constraint(equalTo: pathBox.bottomAnchor, constant: -11)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Summary card

final class StatisticsMetricView: NSView {
    private let captionLabel = NSTextField(labelWithString: "")
    let valueLabel = NSTextField(labelWithString: "")
    let caption: String

    init(caption: String, value: String) {
        self.caption = caption
        super.init(frame: .zero)
        captionLabel.attributedStringValue = NSAttributedString(string: caption.uppercased(), attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightPalette.tertiary,
            .kern: 0.75
        ])
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        valueLabel.font = InsightType.digits(19, .semibold)
        valueLabel.textColor = InsightPalette.graphite
        valueLabel.stringValue = value
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        valueLabel.setAccessibilityLabel("\(caption), \(value)")

        let stack = NSStackView(views: [captionLabel, valueLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            captionLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            valueLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor)
        ])
        setAccessibilityLabel("\(caption), \(value)")
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(value: String) {
        valueLabel.stringValue = value
        valueLabel.setAccessibilityLabel("\(caption), \(value)")
        setAccessibilityLabel("\(caption), \(value)")
    }
}

final class StatisticsSummaryCard: InsightSurfaceView {
    let periodLabel = NSTextField(labelWithString: "")
    let rangeLabel = NSTextField(labelWithString: "")
    let timeMetric = StatisticsMetricView(caption: "Recorded time", value: "0m")
    let playsMetric = StatisticsMetricView(caption: "Apple plays", value: "0")
    let skipsMetric = StatisticsMetricView(caption: "Apple skips", value: "0")
    let activeMetric = StatisticsMetricView(caption: "Active days", value: "0")
    let sourceLabel = NSTextField(labelWithString: "")
    private(set) var period: StatisticsPeriod?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cornerRadius = 16
        fillColor = InsightPalette.surface
        borderColor = InsightPalette.border
        shadowOpacity = 0.03

        periodLabel.font = InsightType.system(17, .semibold)
        periodLabel.textColor = InsightPalette.graphite
        periodLabel.lineBreakMode = .byTruncatingTail
        periodLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        rangeLabel.font = InsightType.system(12.5, .medium)
        rangeLabel.textColor = InsightPalette.secondary
        rangeLabel.alignment = .right
        rangeLabel.lineBreakMode = .byTruncatingTail
        rangeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        rangeLabel.setContentHuggingPriority(.required, for: .horizontal)

        let topRow = NSView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        periodLabel.translatesAutoresizingMaskIntoConstraints = false
        rangeLabel.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(periodLabel)
        topRow.addSubview(rangeLabel)

        let metricsRow = NSStackView(views: [timeMetric, playsMetric, skipsMetric, activeMetric])
        metricsRow.orientation = .horizontal
        metricsRow.distribution = .fillEqually
        metricsRow.alignment = .top
        metricsRow.spacing = 14
        metricsRow.translatesAutoresizingMaskIntoConstraints = false

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = InsightPalette.borderSubtle.cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false

        let sourceIcon = NSImageView(image: NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)!)
        sourceIcon.contentTintColor = InsightPalette.tertiary
        sourceIcon.symbolConfiguration = .init(pointSize: 10.5, weight: .medium)
        sourceIcon.translatesAutoresizingMaskIntoConstraints = false

        sourceLabel.font = InsightType.system(11.5, .regular)
        sourceLabel.textColor = InsightPalette.secondary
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
        stack.spacing = 13
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 17),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -15),

            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            metricsRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            divider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            sourceRow.widthAnchor.constraint(equalTo: stack.widthAnchor),

            periodLabel.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            periodLabel.topAnchor.constraint(equalTo: topRow.topAnchor),
            periodLabel.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),
            rangeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: periodLabel.trailingAnchor, constant: 12),
            rangeLabel.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            rangeLabel.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            rangeLabel.topAnchor.constraint(greaterThanOrEqualTo: topRow.topAnchor),
            rangeLabel.bottomAnchor.constraint(lessThanOrEqualTo: topRow.bottomAnchor),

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

    required init?(coder: NSCoder) { fatalError() }

    func update(period: StatisticsPeriod, sourceSummary: String, sourceToolTip: String?) {
        self.period = period
        let title = StatisticsPresentation.periodTitle(for: period.key)
        periodLabel.stringValue = title
        rangeLabel.stringValue = StatisticsPresentation.rangeLabel(for: period)
        timeMetric.update(value: FormatSupport.formatDuration(milliseconds: period.milliseconds))
        playsMetric.update(value: Self.integer(period.plays))
        skipsMetric.update(value: Self.integer(period.skips))
        activeMetric.update(value: Self.integer(period.activeDays))
        sourceLabel.stringValue = sourceSummary
        sourceLabel.toolTip = sourceToolTip
        setAccessibilityLabel("Statistics for \(title): \(rangeLabel.stringValue), \(FormatSupport.formatDuration(milliseconds: period.milliseconds)) recorded, \(period.plays) Apple plays, \(period.skips) Apple skips, \(period.activeDays) active days.")
    }

    private static func integer(_ value: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }
}

// MARK: - Ranked list cards

final class StatisticsRankRowView: NSView {
    let rankLabel = NSTextField(labelWithString: "")
    let nameLabel = NSTextField(labelWithString: "")
    let metricsLabel = NSTextField(labelWithString: "")
    let timeLabel = NSTextField(labelWithString: "")
    private let separator = NSView()
    private(set) var rank: StatisticsRank?
    private(set) var position: Int = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false

        rankLabel.font = InsightType.digits(11.5, .medium)
        rankLabel.textColor = InsightPalette.tertiary
        rankLabel.alignment = .right
        rankLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        rankLabel.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = InsightType.system(13, .medium)
        nameLabel.textColor = InsightPalette.graphite
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        metricsLabel.font = InsightType.system(11.5, .regular)
        metricsLabel.textColor = InsightPalette.secondary
        metricsLabel.lineBreakMode = .byTruncatingTail
        metricsLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metricsLabel.translatesAutoresizingMaskIntoConstraints = false

        timeLabel.font = InsightType.digits(12.5, .semibold)
        timeLabel.textColor = InsightPalette.graphite
        timeLabel.alignment = .right
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.translatesAutoresizingMaskIntoConstraints = false

        separator.wantsLayer = true
        separator.layer?.backgroundColor = InsightPalette.borderSubtle.cgColor
        separator.translatesAutoresizingMaskIntoConstraints = false

        for view in [rankLabel, nameLabel, metricsLabel, timeLabel, separator] as [NSView] {
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 43),
            rankLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            rankLabel.widthAnchor.constraint(equalToConstant: 26),
            rankLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),

            nameLabel.leadingAnchor.constraint(equalTo: rankLabel.trailingAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: timeLabel.leadingAnchor, constant: -8),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),

            metricsLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            metricsLabel.trailingAnchor.constraint(lessThanOrEqualTo: timeLabel.leadingAnchor, constant: -8),
            metricsLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),

            timeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            timeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            timeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: nameLabel.trailingAnchor, constant: 8),

            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(rank: StatisticsRank, position: Int) {
        self.rank = rank
        self.position = position
        rankLabel.stringValue = "\(position)"
        nameLabel.stringValue = rank.name
        nameLabel.toolTip = rank.name
        metricsLabel.stringValue = "\(rank.plays) \(rank.plays == 1 ? "play" : "plays") · \(rank.skips) \(rank.skips == 1 ? "skip" : "skips")"
        timeLabel.stringValue = FormatSupport.formatDuration(milliseconds: rank.milliseconds)
        setAccessibilityLabel("Rank \(position), \(rank.name), \(rank.plays) plays, \(rank.skips) skips, \(FormatSupport.formatDuration(milliseconds: rank.milliseconds))")
    }
}

final class StatisticsRankCardView: InsightSurfaceView {
    let titleLabel = NSTextField(labelWithString: "")
    let countLabel = NSTextField(labelWithString: "")
    let rowsStack = NSStackView()
    let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var rows: [StatisticsRankRowView] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cornerRadius = 16
        fillColor = InsightPalette.surface
        borderColor = InsightPalette.border
        shadowOpacity = 0.03

        titleLabel.font = InsightType.system(15.5, .semibold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        countLabel.font = InsightType.system(11.5, .medium)
        countLabel.textColor = InsightPalette.tertiary
        countLabel.alignment = .right
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        countLabel.setContentHuggingPriority(.required, for: .horizontal)

        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(titleLabel)
        headerRow.addSubview(countLabel)

        emptyLabel.font = InsightType.system(12.5, .regular)
        emptyLabel.textColor = InsightPalette.secondary
        emptyLabel.maximumNumberOfLines = 0
        emptyLabel.isHidden = true

        rowsStack.orientation = .vertical
        rowsStack.alignment = .width
        rowsStack.spacing = 0
        rowsStack.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [headerRow, rowsStack])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            headerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            rowsStack.widthAnchor.constraint(equalTo: stack.widthAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: headerRow.topAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
            countLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 10),
            countLabel.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            countLabel.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            countLabel.topAnchor.constraint(greaterThanOrEqualTo: headerRow.topAnchor),
            countLabel.bottomAnchor.constraint(lessThanOrEqualTo: headerRow.bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(title: String, ranks: [StatisticsRank], emptyMessage: String, totalCount: Int? = nil, query: String = "") {
        titleLabel.stringValue = title
        let total = totalCount ?? ranks.count
        if !query.isEmpty && total > 0 {
            countLabel.stringValue = "\(ranks.count) of \(total) \(total == 1 ? "entry" : "entries")"
        } else {
            countLabel.stringValue = "\(ranks.count) \(ranks.count == 1 ? "entry" : "entries")"
        }
        for view in rowsStack.arrangedSubviews {
            rowsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        rows = ranks.enumerated().map { index, rank in
            let row = StatisticsRankRowView()
            row.configure(rank: rank, position: index + 1)
            rowsStack.addArrangedSubview(row)
            return row
        }
        emptyLabel.stringValue = emptyMessage
        if ranks.isEmpty {
            rowsStack.addArrangedSubview(emptyLabel)
            rowsStack.alignment = .leading
        } else {
            rowsStack.alignment = .width
        }
    }
}

// MARK: - Statistics view

final class StatisticsView: NSView, NSSearchFieldDelegate {
    private(set) var archive: StatisticsArchive?
    let sourcePath: String?
    private(set) var periods: [StatisticsPeriod] = []
    private(set) var selectedPeriodKey: String?
    private(set) var sort: StatisticsSort = .plays
    private(set) var searchQuery: String = ""
    private(set) var displayedArtists: [StatisticsRank] = []
    private(set) var displayedSongs: [StatisticsRank] = []
    private var sortedArtists: [StatisticsRank] = []
    private var sortedSongs: [StatisticsRank] = []
    let missingStateView: StatisticsMissingStateView?

    let scrollView = NSScrollView()
    let document = FlippedView()
    let previousButton = InsightIconButton(symbolName: "chevron.left", accessibilityLabel: "Older period", toolTip: "Older period")
    let nextButton = InsightIconButton(symbolName: "chevron.right", accessibilityLabel: "Newer period", toolTip: "Newer period")
    let periodButton = InsightPeriodMenuButton()
    let sortControl = NSSegmentedControl(
        labels: StatisticsSort.allCases.map(\.title),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    let searchField = NSSearchField()
    let summaryCard = StatisticsSummaryCard()
    let artistsCard = StatisticsRankCardView()
    let songsCard = StatisticsRankCardView()
    let songExplorer: SongExplorerView
    let periodPositionLabel = NSTextField(labelWithString: "")
    let rankingCountLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "Statistics")
    private let subtitleLabel = NSTextField(labelWithString: "Historical plays, skips and ranked artists and songs from Daily Tracks audio.")
    let cardsRow = NSView()
    private let contentStack = NSStackView()

    init(archive: StatisticsArchive?, sourcePath: String?, songsArchive: SongsArchive? = nil) {
        let normalized = archive.flatMap { StatisticsArchive.normalized($0) }
        self.archive = normalized
        self.sourcePath = sourcePath
        let ordered = normalized?.periods ?? []
        self.songExplorer = SongExplorerView(
            archive: songsArchive ?? SongsArchive.load(beside: sourcePath),
            sourcePath: sourcePath
        )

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
            layer?.backgroundColor = InsightPalette.ivory.cgColor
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
        layer?.backgroundColor = InsightPalette.ivory.cgColor
        setAccessibilityLabel("Statistics")
        periods = ordered
        selectedPeriodKey = (ordered.first { $0.key == "all" } ?? ordered.last)?.key
        buildContent()
        if let key = selectedPeriodKey {
            applyPeriod(key: key, scrollToTop: false, animated: false)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    var periodKeys: [String] { periods.map(\.key) }

    // MARK: Construction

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

        titleLabel.font = InsightType.system(30, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = InsightType.system(13, .regular)
        subtitleLabel.textColor = InsightPalette.secondary
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleStack = NSStackView(views: [titleLabel, subtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 5
        titleStack.translatesAutoresizingMaskIntoConstraints = false

        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(titleStack)
        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            titleStack.trailingAnchor.constraint(lessThanOrEqualTo: headerRow.trailingAnchor),
            titleStack.topAnchor.constraint(equalTo: headerRow.topAnchor),
            titleStack.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor)
        ])

        // Historical period picker.
        let periodBar = InsightSurfaceView()
        periodBar.cornerRadius = 14
        periodBar.fillColor = InsightPalette.surface
        periodBar.borderColor = InsightPalette.border
        periodBar.shadowOpacity = 0.025
        periodBar.translatesAutoresizingMaskIntoConstraints = false

        previousButton.target = self
        previousButton.action = #selector(showOlderPeriod)
        previousButton.translatesAutoresizingMaskIntoConstraints = false

        periodButton.translatesAutoresizingMaskIntoConstraints = false
        periodButton.onSelect = { [weak self] key in
            self?.selectPeriod(key: key)
        }

        nextButton.target = self
        nextButton.action = #selector(showNewerPeriod)
        nextButton.translatesAutoresizingMaskIntoConstraints = false

        periodPositionLabel.font = InsightType.digits(11.5, .medium)
        periodPositionLabel.textColor = InsightPalette.tertiary
        periodPositionLabel.alignment = .right
        periodPositionLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        periodPositionLabel.translatesAutoresizingMaskIntoConstraints = false

        periodBar.addSubview(previousButton)
        periodBar.addSubview(periodButton)
        periodBar.addSubview(nextButton)
        periodBar.addSubview(periodPositionLabel)
        NSLayoutConstraint.activate([
            periodBar.heightAnchor.constraint(equalToConstant: 54),
            previousButton.leadingAnchor.constraint(equalTo: periodBar.leadingAnchor, constant: 12),
            previousButton.centerYAnchor.constraint(equalTo: periodBar.centerYAnchor),
            periodButton.leadingAnchor.constraint(equalTo: previousButton.trailingAnchor, constant: 8),
            periodButton.centerYAnchor.constraint(equalTo: periodBar.centerYAnchor),
            nextButton.leadingAnchor.constraint(equalTo: periodButton.trailingAnchor, constant: 8),
            nextButton.centerYAnchor.constraint(equalTo: periodBar.centerYAnchor),
            periodPositionLabel.leadingAnchor.constraint(greaterThanOrEqualTo: nextButton.trailingAnchor, constant: 12),
            periodPositionLabel.trailingAnchor.constraint(equalTo: periodBar.trailingAnchor, constant: -16),
            periodPositionLabel.centerYAnchor.constraint(equalTo: periodBar.centerYAnchor)
        ])

        summaryCard.translatesAutoresizingMaskIntoConstraints = false

        // Rankings header with sort within displayed results.
        let rankingsTitle = NSTextField(labelWithString: "Ranked artists & songs")
        rankingsTitle.font = InsightType.system(16, .semibold)
        rankingsTitle.textColor = InsightPalette.graphite
        rankingsTitle.lineBreakMode = .byTruncatingTail
        rankingsTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        rankingCountLabel.font = InsightType.system(12, .regular)
        rankingCountLabel.textColor = InsightPalette.secondary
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
        sortControl.selectedSegmentBezelColor = InsightPalette.violet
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

        let scopeLabel = NSTextField(labelWithString: "Top 100 per list")
        scopeLabel.font = InsightType.system(11, .medium)
        scopeLabel.textColor = InsightPalette.tertiary
        scopeLabel.alignment = .right
        scopeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        scopeLabel.setContentHuggingPriority(.required, for: .horizontal)
        scopeLabel.setAccessibilityLabel("Search scope: top 100 artists and top 100 songs")
        scopeLabel.translatesAutoresizingMaskIntoConstraints = false

        let searchRow = NSView()
        searchRow.translatesAutoresizingMaskIntoConstraints = false
        searchRow.addSubview(searchField)
        searchRow.addSubview(scopeLabel)

        let rankingsRow = NSView()
        rankingsRow.translatesAutoresizingMaskIntoConstraints = false
        rankingsRow.addSubview(rankingsHeaderRow)
        rankingsRow.addSubview(searchRow)
        let preferredSearchWidth = searchField.widthAnchor.constraint(equalToConstant: 320)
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
            searchField.trailingAnchor.constraint(lessThanOrEqualTo: scopeLabel.leadingAnchor, constant: -12),
            scopeLabel.trailingAnchor.constraint(equalTo: searchRow.trailingAnchor),
            scopeLabel.centerYAnchor.constraint(equalTo: searchRow.centerYAnchor),
            scopeLabel.topAnchor.constraint(greaterThanOrEqualTo: searchRow.topAnchor),
            scopeLabel.bottomAnchor.constraint(lessThanOrEqualTo: searchRow.bottomAnchor),
            searchRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 28)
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
            songsCard.leadingAnchor.constraint(equalTo: artistsCard.trailingAnchor, constant: 14),
            songsCard.trailingAnchor.constraint(equalTo: cardsRow.trailingAnchor),
            songsCard.topAnchor.constraint(equalTo: cardsRow.topAnchor),
            songsCard.widthAnchor.constraint(equalTo: artistsCard.widthAnchor),
            cardsRow.bottomAnchor.constraint(greaterThanOrEqualTo: artistsCard.bottomAnchor),
            cardsRow.bottomAnchor.constraint(greaterThanOrEqualTo: songsCard.bottomAnchor),
            artistsBottom, songsBottom
        ])

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 18
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        songExplorer.translatesAutoresizingMaskIntoConstraints = false
        for view in [headerRow, periodBar, summaryCard, rankingsRow, cardsRow, songExplorer] as [NSView] {
            contentStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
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

            contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 26),
            contentStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -30),
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 1080)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = .defaultHigh
        fill.isActive = true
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
    }

    private func applyPeriod(key: String, scrollToTop: Bool, animated: Bool) {
        guard let index = periods.firstIndex(where: { $0.key == key }) else { return }
        let period = periods[index]
        selectedPeriodKey = key
        let title = StatisticsPresentation.periodTitle(for: key)
        periodButton.setTitle(title)

        var menuPeriods = periods.filter { $0.key == "all" }
        menuPeriods.append(contentsOf: periods.filter { $0.key != "all" }.reversed())
        periodButton.menuItems = menuPeriods.map { item in
            let itemTitle = StatisticsPresentation.periodTitle(for: item.key)
            let duration = FormatSupport.formatDuration(milliseconds: item.milliseconds)
            return InsightPeriodMenuButton.InsightPeriodMenuItem(
                key: item.key,
                title: "\(itemTitle) · \(item.plays) plays · \(duration)",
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

        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            summaryCard.alphaValue = 1
            cardsRow.alphaValue = 1
            return
        }
        summaryCard.alphaValue = 0
        cardsRow.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            summaryCard.animator().alphaValue = 1
            cardsRow.animator().alphaValue = 1
        }
    }

    private func refreshRankings(for period: StatisticsPeriod? = nil) {
        guard let current = period ?? periods.first(where: { $0.key == selectedPeriodKey }) else { return }
        sortedArtists = StatisticsPresentation.sort(current.artists, by: sort)
        sortedSongs = StatisticsPresentation.sort(current.songs, by: sort)
        displayedArtists = filtered(sortedArtists)
        displayedSongs = filtered(sortedSongs)
        let periodTitle = StatisticsPresentation.periodTitle(for: current.key)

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
            query: searchQuery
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
            query: searchQuery
        )

        if searchQuery.isEmpty {
            rankingCountLabel.stringValue = "Top \(current.artists.count) artists · Top \(current.songs.count) songs · sorted in displayed results"
        } else {
            rankingCountLabel.stringValue = "\(displayedArtists.count) of \(sortedArtists.count) artists · \(displayedSongs.count) of \(sortedSongs.count) songs · search within top 100"
        }
    }

    private func filtered(_ ranks: [StatisticsRank]) -> [StatisticsRank] {
        guard !searchQuery.isEmpty else { return ranks }
        return ranks.filter { rank in
            rank.name.range(of: searchQuery, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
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
