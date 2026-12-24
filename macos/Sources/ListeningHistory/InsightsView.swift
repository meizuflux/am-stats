import AppKit

// MARK: - Insight card

final class InsightCardView: InsightSurfaceView {
    let insight: ListeningInsight
    let rank: Int
    let openButton = InsightActionButton(title: "Open Replay", symbolName: "play.fill", style: .secondary)
    var onOpenReplay: ((ListeningInsight) -> Void)?

    private let rankBadge: InsightBadgeLabel
    private let kindBadge: InsightBadgeLabel
    let titleLabel: NSTextField
    let detailLabel: NSTextField
    let comparisonView: NSView?
    let comparisonLabel: NSTextField?
    let evidenceLabel: NSTextField
    private let scoreLabel: NSTextField

    init(insight: ListeningInsight, rank: Int) {
        self.insight = insight
        self.rank = rank
        rankBadge = InsightBadgeLabel(
            text: "#\(rank)",
            textColor: .white,
            background: InsightPalette.violet,
            font: InsightType.digits(10.5, .bold),
            horizontalInset: 8, verticalInset: 3.5
        )
        kindBadge = InsightBadgeLabel(
            text: InsightPresentation.kindLabel(insight.kind),
            textColor: InsightPalette.violetDeep,
            background: InsightPalette.violetSoft,
            border: InsightPalette.violetBorder.withAlphaComponent(0.65)
        )
        titleLabel = NSTextField(labelWithString: insight.title)
        detailLabel = NSTextField(wrappingLabelWithString: insight.detail)
        evidenceLabel = NSTextField(wrappingLabelWithString: insight.evidence)

        if let comparison = insight.comparison, !comparison.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let box = InsightSurfaceView()
            box.cornerRadius = 10
            box.fillColor = InsightPalette.violetSoft.withAlphaComponent(0.7)
            box.borderColor = InsightPalette.violetBorder.withAlphaComponent(0.55)
            box.shadowOpacity = 0
            box.translatesAutoresizingMaskIntoConstraints = false
            let label = NSTextField(wrappingLabelWithString: comparison)
            label.font = InsightType.system(12, .medium)
            label.textColor = InsightPalette.violetDeep
            label.maximumNumberOfLines = 0
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 11),
                label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -11),
                label.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
                label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8)
            ])
            comparisonView = box
            comparisonLabel = label
        } else {
            comparisonView = nil
            comparisonLabel = nil
        }

        scoreLabel = NSTextField(labelWithString: "")
        super.init(frame: .zero)
        cornerRadius = 16
        borderColor = InsightPalette.border
        fillColor = InsightPalette.surface
        shadowOpacity = 0.03

        rankBadge.translatesAutoresizingMaskIntoConstraints = false
        kindBadge.translatesAutoresizingMaskIntoConstraints = false
        kindBadge.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        scoreLabel.font = InsightType.digits(10.5, .medium)
        scoreLabel.textColor = InsightPalette.tertiary
        scoreLabel.stringValue = String(format: "Score %.2f", insight.score)
        scoreLabel.toolTip = "Insights are ranked by score, highest first."
        scoreLabel.setContentHuggingPriority(.required, for: .horizontal)
        scoreLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        scoreLabel.translatesAutoresizingMaskIntoConstraints = false

        let topRow = NSView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(rankBadge)
        topRow.addSubview(kindBadge)
        topRow.addSubview(scoreLabel)

        titleLabel.font = InsightType.system(17.5, .semibold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        detailLabel.font = InsightType.system(13, .regular)
        detailLabel.textColor = InsightPalette.secondary
        detailLabel.maximumNumberOfLines = 0
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let evidenceBox = InsightSurfaceView()
        evidenceBox.translatesAutoresizingMaskIntoConstraints = false
        evidenceBox.cornerRadius = 11
        evidenceBox.fillColor = InsightPalette.surfaceMuted.withAlphaComponent(0.75)
        evidenceBox.borderColor = InsightPalette.borderSubtle
        evidenceBox.shadowOpacity = 0

        let evidenceTitle = NSTextField(labelWithString: "EVIDENCE")
        evidenceTitle.attributedStringValue = NSAttributedString(string: "EVIDENCE", attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightPalette.tertiary,
            .kern: 0.9
        ])
        evidenceTitle.translatesAutoresizingMaskIntoConstraints = false

        evidenceLabel.font = InsightType.system(12.5, .regular)
        evidenceLabel.textColor = InsightPalette.graphite
        evidenceLabel.maximumNumberOfLines = 0
        evidenceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        evidenceLabel.translatesAutoresizingMaskIntoConstraints = false

        evidenceBox.addSubview(evidenceTitle)
        evidenceBox.addSubview(evidenceLabel)

        let footerRow = NSView()
        footerRow.translatesAutoresizingMaskIntoConstraints = false
        openButton.target = self
        openButton.action = #selector(openReplay)
        openButton.translatesAutoresizingMaskIntoConstraints = false
        openButton.setAccessibilityLabel("Open Replay for \(InsightPresentation.periodTitle(for: insight.period))")
        openButton.toolTip = "Open Replay at \(InsightPresentation.periodTitle(for: insight.period))"
        footerRow.addSubview(openButton)

        let stack = NSStackView(views: [topRow, titleLabel, detailLabel])
        if let comparisonView { stack.addArrangedSubview(comparisonView) }
        stack.addArrangedSubview(evidenceBox)
        stack.addArrangedSubview(footerRow)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),

            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            titleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            evidenceBox.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),

            rankBadge.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            rankBadge.topAnchor.constraint(equalTo: topRow.topAnchor),
            rankBadge.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),
            kindBadge.leadingAnchor.constraint(equalTo: rankBadge.trailingAnchor, constant: 8),
            kindBadge.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            scoreLabel.leadingAnchor.constraint(greaterThanOrEqualTo: kindBadge.trailingAnchor, constant: 10),
            scoreLabel.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            scoreLabel.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),

            evidenceTitle.leadingAnchor.constraint(equalTo: evidenceBox.leadingAnchor, constant: 13),
            evidenceTitle.trailingAnchor.constraint(lessThanOrEqualTo: evidenceBox.trailingAnchor, constant: -13),
            evidenceTitle.topAnchor.constraint(equalTo: evidenceBox.topAnchor, constant: 10),
            evidenceLabel.leadingAnchor.constraint(equalTo: evidenceBox.leadingAnchor, constant: 13),
            evidenceLabel.trailingAnchor.constraint(equalTo: evidenceBox.trailingAnchor, constant: -13),
            evidenceLabel.topAnchor.constraint(equalTo: evidenceTitle.bottomAnchor, constant: 4),
            evidenceLabel.bottomAnchor.constraint(equalTo: evidenceBox.bottomAnchor, constant: -11),

            openButton.trailingAnchor.constraint(equalTo: footerRow.trailingAnchor),
            openButton.topAnchor.constraint(equalTo: footerRow.topAnchor),
            openButton.bottomAnchor.constraint(equalTo: footerRow.bottomAnchor),
            openButton.leadingAnchor.constraint(greaterThanOrEqualTo: footerRow.leadingAnchor)
        ])

        if let comparisonView {
            comparisonView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        setAccessibilityLabel("Insight \(rank): \(insight.title)")
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func openReplay() {
        onOpenReplay?(insight)
    }
}

// MARK: - Coverage card

final class InsightMetricView: NSView {
    private let captionLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")

    init(caption: String, value: String) {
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

    func update(caption: String, value: String) {
        captionLabel.attributedStringValue = NSAttributedString(string: caption.uppercased(), attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightPalette.tertiary,
            .kern: 0.75
        ])
        valueLabel.stringValue = value
        setAccessibilityLabel("\(caption), \(value)")
    }
}

final class InsightCoverageCard: InsightSurfaceView {
    let periodLabel = NSTextField(labelWithString: "")
    let rangeLabel = NSTextField(labelWithString: "")
    private let partialBadge = InsightBadgeLabel(
        text: "Partial",
        textColor: InsightPalette.violetDeep,
        background: InsightPalette.violetSoft,
        border: InsightPalette.violetBorder.withAlphaComponent(0.7)
    )
    private let recordedMetric = InsightMetricView(caption: "Recorded", value: "0m")
    private let activeMetric = InsightMetricView(caption: "Active days", value: "0 / 0")
    private let playsMetric = InsightMetricView(caption: "Plays", value: "0")
    private let artistsMetric = InsightMetricView(caption: "Artists", value: "0")
    private let songsMetric = InsightMetricView(caption: "Songs", value: "0")
    let sourceLabel = NSTextField(labelWithString: "")
    private(set) var coverage: InsightCoverage?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cornerRadius = 16
        fillColor = InsightPalette.surface
        borderColor = InsightPalette.border
        shadowOpacity = 0.03

        periodLabel.font = InsightType.system(17, .semibold)
        periodLabel.textColor = InsightPalette.graphite
        periodLabel.setContentHuggingPriority(.required, for: .horizontal)
        periodLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        partialBadge.translatesAutoresizingMaskIntoConstraints = false
        partialBadge.setContentHuggingPriority(.required, for: .horizontal)
        partialBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        rangeLabel.font = InsightType.system(12.5, .medium)
        rangeLabel.textColor = InsightPalette.secondary
        rangeLabel.alignment = .right
        rangeLabel.lineBreakMode = .byTruncatingTail
        rangeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        rangeLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let topRow = NSView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        periodLabel.translatesAutoresizingMaskIntoConstraints = false
        rangeLabel.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(periodLabel)
        topRow.addSubview(partialBadge)
        topRow.addSubview(rangeLabel)

        let metricsRow = NSStackView(views: [recordedMetric, activeMetric, playsMetric, artistsMetric, songsMetric])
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
            partialBadge.leadingAnchor.constraint(equalTo: periodLabel.trailingAnchor, constant: 9),
            partialBadge.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            rangeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: partialBadge.trailingAnchor, constant: 12),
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

    required init?(coder: NSCoder) { fatalError() }

    func update(period: ReplayPeriod, sourceSummary: String, sourceToolTip: String?) {
        let coverage = InsightCoverage(period: period)
        self.coverage = coverage
        periodLabel.stringValue = coverage.periodTitle
        rangeLabel.stringValue = coverage.rangeText
        partialBadge.isHidden = !coverage.isPartial
        recordedMetric.update(caption: "Recorded", value: coverage.recordedText)
        activeMetric.update(caption: coverage.activeDaysCaption, value: coverage.activeDaysText)
        playsMetric.update(caption: "Plays", value: coverage.playsText)
        artistsMetric.update(caption: "Artists", value: coverage.artistsText)
        songsMetric.update(caption: "Songs", value: coverage.songsText)
        sourceLabel.stringValue = sourceSummary
        sourceLabel.toolTip = sourceToolTip
        setAccessibilityLabel("Coverage for \(coverage.periodTitle): \(coverage.rangeText), \(coverage.recordedText) recorded, \(coverage.activeDaysText) active days, \(coverage.playsText) plays.")
    }
}

// MARK: - Insights view

final class InsightsView: NSView {
    let archive: ReplayArchive?
    let allInsights: [ListeningInsight]
    let sourcePath: String?
    var onOpenReplay: ((String) -> Void)?

    private(set) var periods: [ReplayPeriod] = []
    private(set) var selectedPeriodKey: String?
    private(set) var displayedInsights: [ListeningInsight] = []
    private(set) var cards: [InsightCardView] = []
    let missingStateView: InsightMissingStateView?

    let scrollView = NSScrollView()
    let document = FlippedView()
    let openReplayButton = InsightActionButton(title: "Open Replay", symbolName: "play.fill", style: .primary)
    let previousButton = InsightIconButton(symbolName: "chevron.left", accessibilityLabel: "Older period", toolTip: "Older period")
    let nextButton = InsightIconButton(symbolName: "chevron.right", accessibilityLabel: "Newer period", toolTip: "Newer period")
    let periodButton = InsightPeriodMenuButton()
    let coverageCard = InsightCoverageCard()
    let cardsStack = NSStackView()
    let emptyPeriodCard = InsightSurfaceView()
    let emptyPeriodTitle = NSTextField(labelWithString: "")
    let emptyPeriodDetail = NSTextField(wrappingLabelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "Listening insights")
    private let subtitleLabel = NSTextField(labelWithString: "Patterns, shifts and standouts ranked from your Replay archive.")
    private let periodPositionLabel = NSTextField(labelWithString: "")
    private let sectionCountLabel = NSTextField(labelWithString: "")
    private let rankHintLabel = NSTextField(labelWithString: "Strongest signals first")
    private let contentStack = NSStackView()

    init(archive: ReplayArchive?, insights: [ListeningInsight], sourcePath: String?) {
        self.archive = archive
        self.allInsights = insights
        self.sourcePath = sourcePath
        let orderedPeriods = (archive?.periods ?? []).sorted { $0.key < $1.key }
        let hasInsights = archive != nil && !insights.isEmpty

        if orderedPeriods.isEmpty || !hasInsights {
            let title: String
            let message: String
            if orderedPeriods.isEmpty {
                title = "Insights need Replay data"
                message = "Generate the Replay archive and ranked insights beside dashboard.json. Run this from the repository root:"
            } else {
                title = "No ranked insights yet"
                message = "The Replay archive is ready, but insights.json has no matching entries. Rebuild the archive and insights from the repository root:"
            }
            missingStateView = InsightMissingStateView(title: title, message: message, symbolName: "sparkles")
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = InsightPalette.ivory.cgColor
            setAccessibilityLabel("Insights unavailable")
            let missing = missingStateView!
            missing.translatesAutoresizingMaskIntoConstraints = false
            addSubview(missing)
            NSLayoutConstraint.activate([
                missing.leadingAnchor.constraint(equalTo: leadingAnchor),
                missing.trailingAnchor.constraint(equalTo: trailingAnchor),
                missing.topAnchor.constraint(equalTo: topAnchor),
                missing.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            return
        }

        missingStateView = nil
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = InsightPalette.ivory.cgColor
        setAccessibilityLabel("Insights")
        periods = orderedPeriods
        selectedPeriodKey = orderedPeriods.last?.key
        buildContent()
        if let key = selectedPeriodKey {
            applyPeriod(key: key, scrollToTop: false, animated: false)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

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

        // Header: editorial scale with a single primary action.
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

        openReplayButton.target = self
        openReplayButton.action = #selector(openCurrentReplay)
        openReplayButton.translatesAutoresizingMaskIntoConstraints = false
        openReplayButton.setContentHuggingPriority(.required, for: .horizontal)
        openReplayButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(titleStack)
        headerRow.addSubview(openReplayButton)
        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            titleStack.topAnchor.constraint(equalTo: headerRow.topAnchor),
            titleStack.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
            titleStack.trailingAnchor.constraint(lessThanOrEqualTo: openReplayButton.leadingAnchor, constant: -16),
            openReplayButton.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            openReplayButton.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor)
        ])

        // Period browser.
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

        coverageCard.translatesAutoresizingMaskIntoConstraints = false

        // Section heading.
        let sectionTitle = NSTextField(labelWithString: "Ranked insights")
        sectionTitle.font = InsightType.system(16, .semibold)
        sectionTitle.textColor = InsightPalette.graphite

        sectionCountLabel.font = InsightType.system(12.5, .regular)
        sectionCountLabel.textColor = InsightPalette.secondary
        sectionCountLabel.lineBreakMode = .byTruncatingTail
        sectionCountLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        rankHintLabel.font = InsightType.system(11.5, .medium)
        rankHintLabel.textColor = InsightPalette.tertiary
        rankHintLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let sectionRow = NSView()
        sectionRow.translatesAutoresizingMaskIntoConstraints = false
        let sectionLeft = NSStackView(views: [sectionTitle, sectionCountLabel])
        sectionLeft.orientation = .horizontal
        sectionLeft.alignment = .firstBaseline
        sectionLeft.spacing = 10
        sectionLeft.translatesAutoresizingMaskIntoConstraints = false
        rankHintLabel.translatesAutoresizingMaskIntoConstraints = false
        sectionRow.addSubview(sectionLeft)
        sectionRow.addSubview(rankHintLabel)
        NSLayoutConstraint.activate([
            sectionLeft.leadingAnchor.constraint(equalTo: sectionRow.leadingAnchor),
            sectionLeft.topAnchor.constraint(equalTo: sectionRow.topAnchor),
            sectionLeft.bottomAnchor.constraint(equalTo: sectionRow.bottomAnchor),
            sectionLeft.trailingAnchor.constraint(lessThanOrEqualTo: rankHintLabel.leadingAnchor, constant: -12),
            rankHintLabel.trailingAnchor.constraint(equalTo: sectionRow.trailingAnchor),
            rankHintLabel.centerYAnchor.constraint(equalTo: sectionRow.centerYAnchor)
        ])

        cardsStack.orientation = .vertical
        cardsStack.alignment = .leading
        cardsStack.spacing = 14
        cardsStack.translatesAutoresizingMaskIntoConstraints = false

        buildEmptyPeriodCard()

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 20
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        let arranged: [NSView] = [headerRow, periodBar, coverageCard, sectionRow, cardsStack, emptyPeriodCard]
        for view in arranged {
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

            contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 26),
            contentStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -30),
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 960),
            sectionRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = .defaultHigh
        fill.isActive = true
    }

    private func buildEmptyPeriodCard() {
        emptyPeriodCard.cornerRadius = 16
        emptyPeriodCard.fillColor = InsightPalette.surface
        emptyPeriodCard.borderColor = InsightPalette.border
        emptyPeriodCard.shadowOpacity = 0.02
        emptyPeriodCard.translatesAutoresizingMaskIntoConstraints = false
        emptyPeriodCard.isHidden = true

        let icon = NSImageView(image: NSImage(systemSymbolName: "chart.line.uptrend.xyaxis", accessibilityDescription: nil)!)
        icon.contentTintColor = InsightPalette.violet
        icon.symbolConfiguration = .init(pointSize: 16, weight: .medium)

        emptyPeriodTitle.font = InsightType.system(14.5, .semibold)
        emptyPeriodTitle.textColor = InsightPalette.graphite
        emptyPeriodTitle.lineBreakMode = .byWordWrapping
        emptyPeriodTitle.maximumNumberOfLines = 0

        emptyPeriodDetail.font = InsightType.system(12.5, .regular)
        emptyPeriodDetail.textColor = InsightPalette.secondary
        emptyPeriodDetail.maximumNumberOfLines = 0
        emptyPeriodDetail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textStack = NSStackView(views: [emptyPeriodTitle, emptyPeriodDetail])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 4

        let row = NSStackView(views: [icon, textStack])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        emptyPeriodCard.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: emptyPeriodCard.leadingAnchor, constant: 20),
            row.trailingAnchor.constraint(equalTo: emptyPeriodCard.trailingAnchor, constant: -20),
            row.topAnchor.constraint(equalTo: emptyPeriodCard.topAnchor, constant: 18),
            row.bottomAnchor.constraint(equalTo: emptyPeriodCard.bottomAnchor, constant: -18),
            emptyPeriodTitle.widthAnchor.constraint(lessThanOrEqualTo: textStack.widthAnchor),
            emptyPeriodDetail.widthAnchor.constraint(equalTo: textStack.widthAnchor)
        ])
    }

    // MARK: Period state

    var periodKeys: [String] { periods.map(\.key) }

    func selectPeriod(key: String) {
        guard periods.contains(where: { $0.key == key }) else { return }
        applyPeriod(key: key, scrollToTop: true, animated: true)
    }

    /// Negative step moves to an older period; positive moves newer.
    @discardableResult
    func stepPeriod(_ delta: Int) -> Bool {
        guard let key = selectedPeriodKey, let index = periods.firstIndex(where: { $0.key == key }) else { return false }
        let target = index + delta
        guard periods.indices.contains(target) else { return false }
        applyPeriod(key: periods[target].key, scrollToTop: true, animated: true)
        return true
    }

    private func applyPeriod(key: String, scrollToTop: Bool, animated: Bool) {
        guard let index = periods.firstIndex(where: { $0.key == key }) else { return }
        let period = periods[index]
        selectedPeriodKey = key
        let title = InsightPresentation.periodTitle(for: key)
        periodButton.setTitle(title)
        periodButton.menuItems = periods.reversed().map { item in
            let count = InsightPresentation.rankedInsights(allInsights, periodKey: item.key).count
            let suffix = "\(count) \(count == 1 ? "insight" : "insights")"
            return InsightPeriodMenuButton.InsightPeriodMenuItem(
                key: item.key,
                title: "\(InsightPresentation.periodTitle(for: item.key)) · \(suffix)",
                selected: item.key == key
            )
        }
        previousButton.isEnabled = index > 0
        nextButton.isEnabled = index < periods.count - 1
        periodPositionLabel.stringValue = "Period \(index + 1) of \(periods.count)"

        let sourceSummary = InsightPresentation.sourceSummary(
            sourcePath: sourcePath,
            through: archive?.through ?? "",
            insightCount: allInsights.count
        )
        let tooltip: String? = sourcePath.map { "\($0)\nreplay.json + insights.json in the same folder" }
        coverageCard.update(period: period, sourceSummary: sourceSummary, sourceToolTip: tooltip)

        displayedInsights = InsightPresentation.rankedInsights(allInsights, periodKey: key)
        for view in cardsStack.arrangedSubviews {
            cardsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        cards = displayedInsights.enumerated().map { index, insight in
            let card = InsightCardView(insight: insight, rank: index + 1)
            card.onOpenReplay = { [weak self] item in
                self?.onOpenReplay?(item.period)
            }
            cardsStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: cardsStack.widthAnchor).isActive = true
            return card
        }
        let count = displayedInsights.count
        sectionCountLabel.stringValue = "\(count) \(count == 1 ? "signal" : "signals") for \(title)"
        cardsStack.isHidden = count == 0
        emptyPeriodCard.isHidden = count > 0
        emptyPeriodTitle.stringValue = "No ranked insights for \(title)"
        emptyPeriodDetail.stringValue = "Browse another period or open Replay for this period to explore its history."
        openReplayButton.setAccessibilityLabel("Open Replay for \(title)")
        openReplayButton.toolTip = "Open Replay at \(title)"

        if scrollToTop {
            document.scroll(.zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            cardsStack.alphaValue = 1
            emptyPeriodCard.alphaValue = 1
            return
        }
        cardsStack.alphaValue = 0
        emptyPeriodCard.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            cardsStack.animator().alphaValue = 1
            emptyPeriodCard.animator().alphaValue = 1
        }
    }

    // MARK: Actions

    @objc private func showOlderPeriod() {
        _ = stepPeriod(-1)
    }

    @objc private func showNewerPeriod() {
        _ = stepPeriod(1)
    }

    @objc private func openCurrentReplay() {
        guard let key = selectedPeriodKey else { return }
        onOpenReplay?(key)
    }
}
