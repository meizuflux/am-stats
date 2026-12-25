import AppKit
import QuartzCore

// MARK: - Insights view

final class InsightsView: NSView {
    let archive: ReplayArchive?
    let allInsights: [ListeningInsight]
    let sourcePath: String?
    var onOpenReplay: ((String) -> Void)?
    var onOpenStatistics: (() -> Void)?
    var onOpenArtist: ((MusicRoute) -> Void)? {
        didSet {
            for card in cards { card.onOpenArtist = onOpenArtist }
            for list in cachedCardsByPeriod.values {
                for card in list { card.onOpenArtist = onOpenArtist }
            }
        }
    }

    private(set) var periods: [ReplayPeriod] = []
    private(set) var selectedPeriodKey: String?
    private(set) var selectedKindFilter: String?
    private(set) var displayedInsights: [ListeningInsight] = []
    private(set) var cards: [InsightCardView] = []
    let missingStateView: InsightMissingStateView?

    let scrollView = NSScrollView()
    let document = FlippedView()
    let openReplayButton = InsightReplayButton(title: "Open Replay", symbolName: "play.fill", style: .primary)
    let openStatisticsButton = InsightReplayButton(title: "Statistics", symbolName: "chart.bar", style: .quiet)
    let missingStatisticsButton = InsightReplayButton(title: "Open Statistics", symbolName: "chart.bar", style: .quiet)
    let previousButton = InsightIconButton(symbolName: "chevron.left", accessibilityLabel: "Older period", toolTip: "Older period (←)")
    let nextButton = InsightIconButton(symbolName: "chevron.right", accessibilityLabel: "Newer period", toolTip: "Newer period (→)")
    let periodButton = PeriodPickerButton()
    let coverageDisclosure = NSButton()
    let coverageSummary = NSTextField(labelWithString: "")
    let coverageCard = InsightCoverageCard()
    let cardsStack = NSStackView()
    let emptyPeriodCard = InsightSurfaceView()
    let emptyPeriodTitle = NSTextField(labelWithString: "")
    let emptyPeriodDetail = NSTextField(wrappingLabelWithString: "")
    private let emptyJumpButton = InsightReplayButton(title: "", style: .quiet)
    private var emptyJumpTargetKey: String?

    private var rankedByPeriod: [String: [ListeningInsight]] = [:]
    private var cachedCardsByPeriod: [String: [InsightCardView]] = [:]
    private var cachedCardPeriodOrder: [String] = []
    private let filterRow = InsightFilterRow()
    private var showsAll = false
    private let clearFilterButton = InsightReplayButton(title: "Clear filter", style: .quiet)

    private let titleLabel = NSTextField(labelWithString: "Insights")
    private let contentStack = NSStackView()
    private var isCompactLayout = false
    private var contentTopConstraint: NSLayoutConstraint?

    init(archive: ReplayArchive?, insights: [ListeningInsight], sourcePath: String?, insightsReadable: Bool? = nil) {
        self.archive = archive
        self.allInsights = insights
        self.sourcePath = sourcePath
        let orderedPeriods = (archive?.periods ?? []).sorted { $0.key < $1.key }
        let hasInsights = archive != nil && !insights.isEmpty

        if orderedPeriods.isEmpty || !hasInsights {
            let title: String
            let message: String
            if orderedPeriods.isEmpty {
                if HandoffContract.siblingExists("replay.json", beside: sourcePath) {
                    title = "Replay archive could not be read"
                    message = "replay.json beside dashboard.json could not be read as schema version 1. Rebuild it from the repository root:"
                } else {
                    title = "Insights need Replay data"
                    message = "Generate the Replay archive and ranked insights beside dashboard.json. Run this from the repository root:"
                }
            } else {
                let readable = insightsReadable
                    ?? archive.map { $0.loadInsights(beside: sourcePath).isReadable } ?? false
                if archive != nil,
                   HandoffContract.siblingExists("insights.json", beside: sourcePath),
                   !readable {
                    title = "Ranked insights unavailable"
                    message = "insights.json beside dashboard.json could not be read or has no matching entries. Rebuild the archive and insights from the repository root:"
                } else {
                    title = "No ranked insights yet"
                    message = "The Replay archive is ready, but insights.json has no matching entries. Rebuild the archive and insights from the repository root:"
                }
            }
            missingStateView = InsightMissingStateView(title: title, message: message, symbolName: "sparkles")
            super.init(frame: .zero)
            wantsLayer = true
            setLayerBackground(InsightsTone.canvas)
            setAccessibilityLabel("Insights unavailable")
            let missing = missingStateView!
            missing.translatesAutoresizingMaskIntoConstraints = false
            addSubview(missing)

            let privacyNote = NSTextField(labelWithString: "Private by default · stays offline on this Mac")
            privacyNote.font = InsightType.system(11.5, .medium)
            privacyNote.textColor = InsightsTone.tertiary
            privacyNote.translatesAutoresizingMaskIntoConstraints = false
            addSubview(privacyNote)

            missingStatisticsButton.target = self
            missingStatisticsButton.action = #selector(openStatistics)
            missingStatisticsButton.setAccessibilityLabel("Open Statistics")
            missingStatisticsButton.toolTip = "Historical plays, skips and ranked artists and songs"
            missingStatisticsButton.translatesAutoresizingMaskIntoConstraints = false
            addSubview(missingStatisticsButton)

            NSLayoutConstraint.activate([
                missing.leadingAnchor.constraint(equalTo: leadingAnchor),
                missing.trailingAnchor.constraint(equalTo: trailingAnchor),
                missing.topAnchor.constraint(equalTo: topAnchor),
                missing.bottomAnchor.constraint(equalTo: bottomAnchor),
                missingStatisticsButton.centerXAnchor.constraint(equalTo: centerXAnchor),
                missingStatisticsButton.bottomAnchor.constraint(equalTo: privacyNote.topAnchor, constant: -14),
                privacyNote.centerXAnchor.constraint(equalTo: centerXAnchor),
                privacyNote.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24)
            ])
            clipsToBounds = true
            layer?.masksToBounds = true
            setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            return
        }

        missingStateView = nil
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        layer?.masksToBounds = true
        setLayerBackground(InsightsTone.canvas)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        setAccessibilityLabel("Insights")
        periods = orderedPeriods
        selectedPeriodKey = orderedPeriods.last?.key
        for period in orderedPeriods {
            rankedByPeriod[period.key] = InsightPresentation.rankedInsights(allInsights, periodKey: period.key)
        }
        buildContent()
        if let key = selectedPeriodKey {
            applyPeriod(key: key, scrollToTop: false, animated: false)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        if layer != nil { setLayerBackground(InsightsTone.canvas) }
        periodButton.refreshAppearance()
        needsDisplay = true
    }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { true }

    override func keyDown(with event: NSEvent) {
        let blocked: NSEvent.ModifierFlags = [.command, .option, .control]
        if event.modifierFlags.intersection(blocked).isEmpty, missingStateView == nil {
            switch event.keyCode {
            case 123: // Left arrow
                if stepPeriod(-1) { return }
            case 124: // Right arrow
                if stepPeriod(1) { return }
            case 33: // [
                if stepPeriod(-1) { return }
            case 30: // ]
                if stepPeriod(1) { return }
            default:
                break
            }
        }
        super.keyDown(with: event)
    }

    private func refocus() {
        if let window, window.firstResponder !== self {
            window.makeFirstResponder(self)
        }
    }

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

        titleLabel.font = InsightType.system(28, .bold)
        titleLabel.textColor = InsightsTone.ink
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        openReplayButton.target = self
        openReplayButton.action = #selector(openCurrentReplay)
        openReplayButton.translatesAutoresizingMaskIntoConstraints = false
        openReplayButton.setContentHuggingPriority(.required, for: .horizontal)
        openReplayButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        openStatisticsButton.target = self
        openStatisticsButton.action = #selector(openStatistics)
        openStatisticsButton.setAccessibilityLabel("Open Statistics")
        openStatisticsButton.toolTip = "Historical plays, skips and ranked artists and songs"
        openStatisticsButton.translatesAutoresizingMaskIntoConstraints = false
        openStatisticsButton.setContentHuggingPriority(.required, for: .horizontal)
        openStatisticsButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let headerActions = NSStackView(views: [openStatisticsButton, openReplayButton])
        headerActions.orientation = .horizontal
        headerActions.alignment = .centerY
        headerActions.spacing = 8
        headerActions.translatesAutoresizingMaskIntoConstraints = false

        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(titleLabel)
        headerRow.addSubview(headerActions)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: headerRow.topAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerActions.leadingAnchor, constant: -16),
            headerActions.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            headerActions.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor)
        ])

        previousButton.target = self
        previousButton.action = #selector(showOlderPeriod)
        previousButton.translatesAutoresizingMaskIntoConstraints = false

        periodButton.translatesAutoresizingMaskIntoConstraints = false
        periodButton.onSelect = { [weak self] key in
            self?.selectPeriod(key: key)
            self?.refocus()
        }

        nextButton.target = self
        nextButton.action = #selector(showNewerPeriod)
        nextButton.translatesAutoresizingMaskIntoConstraints = false

        coverageDisclosure.bezelStyle = .disclosure
        coverageDisclosure.setButtonType(.pushOnPushOff)
        coverageDisclosure.title = ""
        coverageDisclosure.state = .off
        coverageDisclosure.target = self
        coverageDisclosure.action = #selector(toggleCoverage)
        coverageDisclosure.setAccessibilityLabel("Listening coverage details")
        coverageDisclosure.toolTip = "Show or hide listening coverage details"
        coverageSummary.font = InsightType.system(12, .regular)
        coverageSummary.textColor = InsightsTone.secondary
        coverageSummary.setContentHuggingPriority(.init(100), for: .horizontal)
        coverageSummary.lineBreakMode = .byTruncatingTail
        coverageSummary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        coverageCard.translatesAutoresizingMaskIntoConstraints = false
        coverageCard.isHidden = true

        let periodBar = NSStackView(views: [
            previousButton, periodButton, nextButton, coverageDisclosure, coverageSummary
        ])
        periodBar.orientation = .horizontal
        periodBar.alignment = .centerY
        periodBar.spacing = 8
        periodBar.setCustomSpacing(16, after: nextButton)
        periodBar.translatesAutoresizingMaskIntoConstraints = false

        filterRow.translatesAutoresizingMaskIntoConstraints = false
        clearFilterButton.target = self
        clearFilterButton.action = #selector(clearFilter)
        clearFilterButton.isHidden = true


        cardsStack.orientation = .vertical
        cardsStack.alignment = .leading
        cardsStack.spacing = 14
        cardsStack.translatesAutoresizingMaskIntoConstraints = false

        buildEmptyPeriodCard()

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 15
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        let arranged: [NSView] = [headerRow, periodBar, coverageCard, filterRow, cardsStack, emptyPeriodCard]
        for view in arranged {
            contentStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        document.addSubview(contentStack)

        let contentTop = contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 18)
        contentTopConstraint = contentTop

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            contentTop,
            contentStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -24),
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 960)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = .defaultHigh
        fill.isActive = true
    }

    private func buildEmptyPeriodCard() {
        emptyPeriodCard.cornerRadius = StatePresentation.cardRadius
        emptyPeriodCard.fillColor = StatePresentation.surface
        emptyPeriodCard.borderColor = StatePresentation.border
        emptyPeriodCard.borderWidth = StatePresentation.cardBorderWidth
        emptyPeriodCard.shadowOpacity = StatePresentation.cardShadowOpacity
        emptyPeriodCard.translatesAutoresizingMaskIntoConstraints = false
        emptyPeriodCard.isHidden = true

        let iconWell = NSView()
        iconWell.wantsLayer = true
        iconWell.layer?.cornerRadius = StatePresentation.iconWellRadius
        iconWell.layer?.cornerCurve = .continuous
        iconWell.setLayerBackground(StatePresentation.accentSoft)
        iconWell.translatesAutoresizingMaskIntoConstraints = false
        let icon = StateSymbolView(image: NSImage(systemSymbolName: "chart.line.uptrend.xyaxis", accessibilityDescription: nil)!)
        icon.contentTintColor = StatePresentation.accent
        icon.symbolConfiguration = .init(pointSize: StatePresentation.iconPointSize, weight: .semibold)
        icon.imageScaling = .scaleProportionallyDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconWell.addSubview(icon)

        emptyPeriodTitle.font = InsightType.system(17, .semibold)
        emptyPeriodTitle.textColor = StatePresentation.ink
        emptyPeriodTitle.lineBreakMode = .byWordWrapping
        emptyPeriodTitle.maximumNumberOfLines = 0

        emptyPeriodDetail.font = InsightType.system(13, .regular)
        emptyPeriodDetail.textColor = StatePresentation.secondary
        emptyPeriodDetail.maximumNumberOfLines = 0
        emptyPeriodDetail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        emptyJumpButton.target = self
        emptyJumpButton.action = #selector(performEmptyJump)

        let actions = NSStackView(views: [emptyJumpButton])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = 10

        let textStack = NSStackView(views: [emptyPeriodTitle, emptyPeriodDetail, actions])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 6
        textStack.setCustomSpacing(12, after: emptyPeriodDetail)

        let row = NSStackView(views: [iconWell, textStack])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        emptyPeriodCard.addSubview(row)
        NSLayoutConstraint.activate([
            iconWell.widthAnchor.constraint(equalToConstant: 36),
            iconWell.heightAnchor.constraint(equalToConstant: 36),
            icon.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),
            row.leadingAnchor.constraint(equalTo: emptyPeriodCard.leadingAnchor, constant: 22),
            row.trailingAnchor.constraint(equalTo: emptyPeriodCard.trailingAnchor, constant: -22),
            row.topAnchor.constraint(equalTo: emptyPeriodCard.topAnchor, constant: 20),
            row.bottomAnchor.constraint(equalTo: emptyPeriodCard.bottomAnchor, constant: -20),
            emptyPeriodTitle.widthAnchor.constraint(lessThanOrEqualTo: textStack.widthAnchor),
            emptyPeriodDetail.widthAnchor.constraint(equalTo: textStack.widthAnchor)
        ])
    }

    private func updateCompactLayout() {
        guard missingStateView == nil, bounds.width > 0, bounds.height > 0 else { return }
        let compact = bounds.width <= 760 || bounds.height <= 700
        guard compact != isCompactLayout else { return }
        isCompactLayout = compact
        titleLabel.font = InsightType.system(compact ? 24 : 28, .bold)
        contentTopConstraint?.constant = compact ? 12 : 18
        contentStack.spacing = compact ? 10 : 15
        coverageCard.setCompact(compact)
    }

    override func layout() {
        updateCompactLayout()
        super.layout()
    }

    // MARK: Period & filter state

    var periodKeys: [String] { periods.map(\.key) }

    func selectPeriod(key: String) {
        guard periods.contains(where: { $0.key == key }) else { return }
        applyPeriod(key: key, scrollToTop: true, animated: true)
    }

    func setKindFilter(_ kind: String?) {
        showsAll = false
        let normalized = kind?.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = (normalized?.isEmpty == true) ? nil : normalized
        guard target != selectedKindFilter else {
            selectedKindFilter = nil
            renderCurrentPeriodInsights(animated: true)
            return
        }
        selectedKindFilter = target
        renderCurrentPeriodInsights(animated: true)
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
            let count = rankedByPeriod[item.key]?.count ?? 0
            let suffix = count == 0 ? "no insights" : "\(count) \(count == 1 ? "insight" : "insights")"
            let kindTag = InsightPresentation.isYearKey(item.key) ? " · Year" : ""
            let partialTag = item.partial ? " · Partial" : ""
            return PeriodPickerItem(
                key: item.key,
                title: "\(InsightPresentation.periodTitle(for: item.key))\(kindTag)\(partialTag) · \(suffix)",
                selected: item.key == key
            )
        }
        previousButton.isEnabled = index > 0
        nextButton.isEnabled = index < periods.count - 1
        let through = archive?.through ?? ""
        let throughText = InsightPresentation.formattedDate(through)
        let countLabel = "\(allInsights.count) \(allInsights.count == 1 ? "insight" : "insights")"
        let sourceSummary = "Through \(throughText) · \(countLabel)"
        let provenance = InsightPresentation.sourceSummary(
            sourcePath: sourcePath,
            through: through,
            insightCount: allInsights.count
        )
        let tooltip = sourcePath.map {
            "\(provenance)\n\($0)\nreplay.json (recorded totals) + insights.json (derived signals)"
        } ?? provenance
        coverageCard.update(period: period, sourceSummary: sourceSummary, sourceToolTip: tooltip)
        if let coverage = coverageCard.coverage {
            let prefix = coverage.isPartial ? "Partial · " : ""
            coverageSummary.stringValue = "\(prefix)\(coverage.rangeText) · \(coverage.activeDaysText) active days"
            coverageSummary.toolTip = coverageSummary.stringValue
        }

        // Reset filter only if switching periods leaves the active filter with zero results across this period.
        let ranked = rankedByPeriod[key] ?? []
        if let activeFilter = selectedKindFilter,
           InsightPresentation.filterInsights(ranked, kind: activeFilter).isEmpty {
            selectedKindFilter = nil
        }

        openReplayButton.setAccessibilityLabel("Open Replay for \(title)")
        openReplayButton.toolTip = "Open Replay at \(title)"

        renderCurrentPeriodInsights(animated: animated)

        if scrollToTop {
            document.scroll(.zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    private func renderCurrentPeriodInsights(animated: Bool) {
        guard let key = selectedPeriodKey else { return }
        let title = InsightPresentation.periodTitle(for: key)
        let ranked = rankedByPeriod[key] ?? []
        let kinds = InsightPresentation.availableKinds(in: ranked)

        // Capture the currently displayed hero fractions before the card set
        // changes so a period or filter switch can spring from what was visible.
        var previousComparisonFractions: [String: InsightComparisonFractions] = [:]
        if animated && !InsightMetalRuntime.reduceMotion {
            for card in cards where previousComparisonFractions[card.insight.kind] == nil {
                if let fractions = card.visibleComparisonFractions {
                    previousComparisonFractions[card.insight.kind] = fractions
                }
            }
        }

        let highlights = InsightPresentation.highlights(ranked)
        let curated = selectedKindFilter == nil && !showsAll
        rebuildFilterBar(kinds: kinds, totalCount: ranked.count, hasMore: highlights.count < ranked.count)
        displayedInsights = curated ? highlights : InsightPresentation.filterInsights(ranked, kind: selectedKindFilter)
        cardsStack.setAccessibilityLabel(InsightPresentation.sectionCountText(
            displayed: displayedInsights.count, total: ranked.count,
            filterName: selectedKindFilter.map(InsightPresentation.kindLabel), title: title))
        for view in cardsStack.arrangedSubviews {
            cardsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let periodIsPartial = periods.first(where: { $0.key == key })?.partial ?? false
        if curated, let cached = cachedCardsByPeriod[key], cached.count == displayedInsights.count {
            cards = cached
        } else {
            let built = displayedInsights.enumerated().map { index, insight -> InsightCardView in
                InsightCardView(insight: insight, rank: index + 1, periodIsPartial: periodIsPartial,
                                showsReplayAction: false)
            }
            if curated {
                cachedCardsByPeriod[key] = built
                cachedCardPeriodOrder.removeAll { $0 == key }
                cachedCardPeriodOrder.append(key)
                while cachedCardPeriodOrder.count > 4 {
                    let evicted = cachedCardPeriodOrder.removeFirst()
                    cachedCardsByPeriod.removeValue(forKey: evicted)
                }
            }
            cards = built
        }
        for card in cards {
            card.onOpenArtist = onOpenArtist
            cardsStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: cardsStack.widthAnchor).isActive = true
        }
        if !previousComparisonFractions.isEmpty {
            for card in cards {
                if let from = previousComparisonFractions[card.insight.kind] {
                    card.applyComparisonMorph(from: from, animated: animated)
                }
            }
        }

        let count = displayedInsights.count
        cardsStack.isHidden = count == 0
        emptyPeriodCard.isHidden = count > 0

        if curated && !ranked.isEmpty && count == 0 {
            emptyPeriodTitle.stringValue = "No highlights for \(title)"
            emptyPeriodDetail.stringValue = "Browse all insights for this period."
            emptyJumpTargetKey = nil
            emptyJumpButton.title = "Show all insights"
            emptyJumpButton.isHidden = false
        } else if let filter = selectedKindFilter, ranked.count > 0 {
            emptyPeriodTitle.stringValue = "No \(InsightPresentation.kindLabel(filter)) insights for \(title)"
            emptyPeriodDetail.stringValue = "Clear the active filter to view all \(ranked.count) ranked insights for this period."
            emptyJumpTargetKey = nil
            emptyJumpButton.title = "Show all signals"
            emptyJumpButton.isHidden = false
        } else {
            emptyPeriodTitle.stringValue = "No ranked insights for \(title)"
            emptyPeriodDetail.stringValue = "Browse another period or open Replay for this period to explore its recorded listening history."
            if let nearest = InsightPresentation.nearestPeriodWithInsights(from: key, in: periods, insights: allInsights) {
                emptyJumpTargetKey = nearest.key
                emptyJumpButton.title = "Jump to \(InsightPresentation.periodTitle(for: nearest.key)) →"
                emptyJumpButton.isHidden = false
                emptyJumpButton.invalidateIntrinsicContentSize()
            } else {
                emptyJumpTargetKey = nil
                emptyJumpButton.isHidden = true
            }
        }

        guard animated, !Motion.systemReduceMotion else {
            Motion.settle(cardsStack)
            Motion.settle(emptyPeriodCard)
            return
        }
        Motion.pulse(cardsStack, from: 0.72, duration: Motion.quick, curve: .enter)
        Motion.pulse(emptyPeriodCard, from: 0.72, duration: Motion.quick, curve: .enter)
    }

    private func rebuildFilterBar(kinds: [String], totalCount: Int, hasMore: Bool) {
        filterRow.subviews.forEach { $0.removeFromSuperview() }
        filterRow.needsLayout = true
        guard hasMore || kinds.count > 1 || showsAll else {
            filterRow.isHidden = true
            return
        }
        filterRow.isHidden = false
        let highlights = InsightFilterPill(title: "Highlights", filterKey: nil)
        highlights.setAccessibilityLabel("Show highlights")
        highlights.isSelectedPill = !showsAll && selectedKindFilter == nil
        highlights.target = self
        highlights.action = #selector(clearFilter)
        filterRow.addSubview(highlights)

        let allPill = InsightFilterPill(title: "All (\(totalCount))", filterKey: nil)
        allPill.isSelectedPill = showsAll
        allPill.target = self
        allPill.action = #selector(showAll)
        if hasMore || showsAll { filterRow.addSubview(allPill) }

        for kind in kinds {
            let pill = InsightFilterPill(title: InsightPresentation.kindLabel(kind), filterKey: kind)
            pill.isSelectedPill = selectedKindFilter == kind
            pill.target = self
            pill.action = #selector(selectFilterPill(_:))
            filterRow.addSubview(pill)
        }
        if selectedKindFilter != nil {
            clearFilterButton.isHidden = false
            filterRow.addSubview(clearFilterButton)
        } else {
            clearFilterButton.isHidden = true
        }
    }

    /// Restores the newest-period default state used when the section is entered.
    func resetForReentry() {
        guard let latest = periods.last?.key else { return }
        if selectedPeriodKey == latest && selectedKindFilter == nil && !showsAll { return }
        showsAll = false
        selectedKindFilter = nil
        applyPeriod(key: latest, scrollToTop: false, animated: false)
    }

    // MARK: Actions

    @objc private func showOlderPeriod() {
        _ = stepPeriod(-1)
        refocus()
    }

    @objc private func showNewerPeriod() {
        _ = stepPeriod(1)
        refocus()
    }

    @objc private func toggleCoverage() {
        coverageCard.isHidden = coverageDisclosure.state != .on
    }

    @objc private func selectFilterPill(_ sender: InsightFilterPill) {
        setKindFilter(sender.filterKey)
        refocus()
    }

    @objc private func clearFilter() {
        setKindFilter(nil)
        refocus()
    }

    @objc private func showAll() {
        showsAll = true
        selectedKindFilter = nil
        renderCurrentPeriodInsights(animated: true)
        refocus()
    }

    @objc private func performEmptyJump() {
        if let target = emptyJumpTargetKey {
            selectPeriod(key: target)
        } else {
            showAll()
        }
        refocus()
    }

    @objc private func openCurrentReplay() {
        guard let key = selectedPeriodKey else { return }
        onOpenReplay?(key)
    }

    @objc private func openStatistics() {
        onOpenStatistics?()
    }
}
