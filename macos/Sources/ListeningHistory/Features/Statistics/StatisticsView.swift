import AppKit
import QuartzCore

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
    private(set) var artistsExpanded = false
    private(set) var songsExpanded = false
    private lazy var covers: CoverLibrary? = CoverLibrary(sourcePath: sourcePath)
    private var artworkCatalog: ArtworkCatalogIndex?
    private var artworkCatalogTask: Task<Void, Never>?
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
    var onOpenDetail: ((MusicRoute) -> Void)?

    let scrollView = NSScrollView()
    let document = FlippedView()
    let previousButton = InsightIconButton(symbolName: "chevron.left", accessibilityLabel: "Older period", toolTip: "Older period")
    let nextButton = InsightIconButton(symbolName: "chevron.right", accessibilityLabel: "Newer period", toolTip: "Newer period")
    let periodButton = InsightPeriodMenuButton()
    let sortControl = UtilityRangeControl(
        labels: StatisticsSort.allCases.map(\.title),
        accessibilityLabels: StatisticsSort.allCases.map { "Sort by \($0.title.lowercased())" },
        segmentWidths: [CGFloat](repeating: 60, count: StatisticsSort.allCases.count),
        height: UtilityRangeControl.controlHeight
    )
    let searchField = NSSearchField()
    private let clearSearchButton = InsightActionButton(title: "Clear", style: .quiet)
    let summaryCard = StatisticsSummaryCard()
    let artistsCard = StatisticsRankCardView()
    let songsCard = StatisticsRankCardView()
    let periodPositionLabel = NSTextField(labelWithString: "")
    let rankingCountLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "Statistics")
    private let subtitleLabel = NSTextField(labelWithString: "Recorded plays, skips and top listening patterns across periods.")
    let cardsRow = NSView()
    private let rankingsContainer = NSView()
    private let contentStack = NSStackView()

    init(archive: StatisticsArchive?, sourcePath: String?) {
        let normalized = archive.flatMap { StatisticsArchive.normalized($0) }
        self.archive = normalized
        self.sourcePath = sourcePath
        let ordered = normalized?.periods ?? []

        if ordered.isEmpty {
            let title: String
            let message: String
            let unreadable = archive != nil || HandoffContract.siblingExists(StatisticsArchive.fileName, beside: sourcePath)
            if unreadable {
                title = "Statistics unavailable"
                message = "statistics.json could not be read as schema version 1. Rebuild it beside dashboard.json with dated periods, non-negative counts and valid rank entries."
            } else {
                title = "Statistics not found"
                message = "Statistics summarize Daily Tracks audio, excluding explicit Apple radio stations. Place the private statistics.json (schema version 1) beside dashboard.json, then reopen this section."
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
        startArtworkCatalogLoad()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        artworkCatalogTask?.cancel()
    }

    private func startArtworkCatalogLoad() {
        artworkCatalogTask?.cancel()
        let path = sourcePath
        artworkCatalogTask = Task { [weak self] in
            let catalog = await ArtworkCatalogIndex.load(beside: path)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.artworkCatalog = catalog
                if catalog != nil {
                    self.refreshRankings()
                }
            }
        }
    }

    func refreshAppearance() {
        if layer != nil { setLayerBackground(InsightPalette.ivory) }
        if periodControlGroup.layer != nil {
            periodControlGroup.setLayerBackground(InsightPalette.surface)
            periodControlGroup.setLayerBorder(StatisticsTone.hairline)
        }
        sortControl.refreshAppearance()
        needsDisplay = true
    }

    var periodKeys: [String] { periods.map(\.key) }

    // MARK: Construction

    /// Parks off-mode ranking rows when leaving Statistics.
    func cancelPendingLoads() {
        artistsCard.parkHiddenRows()
        songsCard.parkHiddenRows()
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
        sortControl.selectedSegment = StatisticsSort.plays.rawValue
        sortControl.setAccessibilityLabel("Sort displayed rankings")
        sortControl.setAccessibilityHelp("Sort displayed top artists and songs by plays, time, or skips.")
        for (index, option) in StatisticsSort.allCases.enumerated() {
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

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        for view in [headerRow, summaryCard, rankingsContainer] as [NSView] {
            contentStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        contentStack.setCustomSpacing(14, after: summaryCard)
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

        let through = archive?.through ?? ""
        let throughText = CivilDate.parseISO(through)?.monthDayYear ?? through
        let periodLabel = "\(periods.count) \(periods.count == 1 ? "period" : "periods")"
        let sourceSummary = "Through \(throughText) · \(periodLabel)"
        let provenance = StatisticsPresentation.sourceSummary(
            sourcePath: sourcePath,
            through: through,
            periodCount: periods.count
        )
        let tooltip = sourcePath.map {
            "\(provenance)\n\($0)\n\(StatisticsArchive.fileName) in the same folder · Daily Tracks audio excluding explicit Apple radio stations"
        } ?? provenance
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
            kind: .artist,
            covers: covers,
            catalog: artworkCatalog,
            onClearSearch: clearHandler,
            onToggleExpanded: { [weak self] in
                guard let self else { return }
                self.setArtistsExpanded(!self.artistsExpanded)
            },
            onOpen: { [weak self] rank in
                guard let self, let route = MusicRoute.artistLink(rank.name) else { return }
                self.onOpenDetail?(route)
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
            kind: .song,
            covers: covers,
            catalog: artworkCatalog,
            onClearSearch: clearHandler,
            onToggleExpanded: { [weak self] in
                guard let self else { return }
                self.setSongsExpanded(!self.songsExpanded)
            },
            onOpen: { [weak self] rank in
                guard let self,
                      let route = MusicRoute.songLink(id: nil, title: rank.name, artist: nil) else { return }
                self.onOpenDetail?(route)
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
        let needle = FormatSupport.fold(searchQuery)
        return ranks.filter { rank in
            let folded: String
            if let cached = foldedRankNames[rank.name] {
                folded = cached
            } else {
                folded = FormatSupport.fold(rank.name)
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
