import AppKit
import QuartzCore

// MARK: - Direct window key equivalents

enum DashboardShortcutCommand: Equatable {
    case range(TimeRange)
    case reset
}

enum DashboardShortcuts {
    /// Pure resolver shared by the window's direct key-equivalent handler and tests.
    static func resolve(keyEquivalent: String, modifiers: NSEvent.ModifierFlags) -> DashboardShortcutCommand? {
        let relevant = modifiers.intersection([.command, .option, .control, .shift])
        guard relevant == .command else { return nil }
        switch keyEquivalent {
        case "1": return .range(.days7)
        case "2": return .range(.days30)
        case "3": return .range(.days90)
        case "4": return .range(.allTime)
        case "0": return .reset
        default: return nil
        }
    }

    static func command(for event: NSEvent) -> DashboardShortcutCommand? {
        guard event.type == .keyDown else { return nil }
        return resolve(
            keyEquivalent: event.charactersIgnoringModifiers ?? "",
            modifiers: event.modifierFlags
        )
    }
}

final class DashboardWindow: NSWindow {
    weak var dashboardScrollView: NSScrollView?

    // The dashboard has one scrolling surface. Keep the same target across
    // charts, labels and controls, including the momentum phase of a swipe.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel, let scroll = dashboardScrollView,
           !scroll.isHidden, scroll.alphaValue > 0.01,
           scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) {
            scroll.scrollWheel(with: event)
            return
        }
        super.sendEvent(event)
    }

    var onEscapePressed: (() -> Bool)?
    var onShortcut: ((DashboardShortcutCommand) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "f",
           let nav = contentView?.subviews.compactMap({ $0 as? HistoryNavigation }).first,
           nav.currentSection.isDashboard, !nav.artist.isHidden {
            nav.artist.selectText(nil)
            return true
        }
        if let shortcut = DashboardShortcuts.command(for: event), onShortcut?(shortcut) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, onEscapePressed?() == true { // Escape
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - Window controller

final class DashboardWindowController: NSWindowController {
    let store: DashboardStore
    let barChartView = MetalBarChartView()
    let donutChartView = MetalDonutChartView()

    // Header controls
    private let spanLabel = NSTextField(labelWithString: "")
    private let subtitleSep = NSTextField(labelWithString: "·")
    private let subtitleTail = NSTextField(labelWithString: "Provisional recorded time")
    private let filterChip = FilterChipButton()
    private let resetButton = AccentButton(title: "Reset")
    private let rangeControl = NSSegmentedControl(
        labels: TimeRange.allCases.map(\.label),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )

    // KPI cards
    private let kpiTotal = KpiCardView(title: "RECORDED TIME", accent: true)
    private let kpiArtists = KpiCardView(title: "UNIQUE ARTISTS", accent: false)
    private let kpiAverage = KpiCardView(title: "DAILY AVERAGE", accent: false)
    private let kpiPeak = KpiCardView(title: "PEAK DAY", accent: false)

    // Daily chart card header
    private let chartTitleLabel = NSTextField(labelWithString: "Daily Recorded Time")
    private let chartSubtitleLabel = NSTextField(labelWithString: "Recorded time per day — hover any day for details")
    private let minutesAxisLabel = NSTextField(labelWithString: "Minutes")
    private let avgLegendLabel = NSTextField(labelWithString: "Avg 0m")

    // Ranked artists card
    private let artistsSubtitleLabel = NSTextField(labelWithString: "Click any artist to filter chart and stats")
    private let showAllButton = AccentButton(title: "Show All")
    private let artistsListStack = NSStackView()
    private let unassignedSection = NSStackView()
    private let unassignedRow = UnassignedArtistRowControl()
    private let unassignedNoteLabel = NSTextField(wrappingLabelWithString: "")
    private var artistRowViews: [ArtistRowControl] = []

    // Genre card
    private let genreSubtitleLabel = NSTextField(labelWithString: "Share of recorded time across genres")
    private let genreRowsStack = NSStackView()
    private let genreNoteBox = NSView()
    private let genreNoteLabel = NSTextField(wrappingLabelWithString: "")
    private var genreRowViews: [GenreRowView] = []

    // Menu hook to keep Reset menu item enabled state synced
    weak var resetMenuItem: NSMenuItem?

    private(set) var currentSection: HistorySection = .overview
    private(set) var insightsView: InsightsView?
    private(set) var replayView: NSView?
    private(set) var activeReplayInitialPeriod: String?
    private(set) var statisticsView: StatisticsView?
    private var insightsHost: NSView?
    private var replayHost: NSView?
    private var statisticsHost: NSView?
    private var pendingReplayPeriod: String?

    private lazy var navigation = HistoryNavigation(store: store)
    private let heading = NSTextField(labelWithString: "Overview")
    private let scrollView = NSScrollView()
    private let scrollDocument = FlippedView()

    init(store: DashboardStore) {
        self.store = store

        let window = DashboardWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1140, height: 854),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Listening History"
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = Theme.canvas
        window.minSize = NSSize(width: 900, height: 660)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)

        window.onEscapePressed = { [weak self] in
            self?.handleEscape() ?? false
        }
        window.onShortcut = { [weak self] command in
            guard let self else { return false }
            switch command {
            case .range(let range):
                self.setRange(range)
                return true
            case .reset:
                self.resetView()
                return true
            }
        }

        if let error = store.loadError {
            buildErrorUI(message: error)
        } else {
            buildDashboardUI()
            render(store.snapshot)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Actions

    @objc func rangeSegmentChanged(_ sender: NSSegmentedControl) {
        guard sender.selectedSegment >= 0,
              sender.selectedSegment < TimeRange.allCases.count else { return }
        setRange(TimeRange.allCases[sender.selectedSegment])
    }

    @objc func resetAction(_ sender: Any?) {
        resetView()
    }

    @objc func clearArtistAction(_ sender: Any?) {
        clearArtistFilter()
    }

    func setRange(_ range: TimeRange) {
        if !currentSection.isDashboard { navigation.select(.overview) }
        guard store.setRange(range) else { return }
        render(store.snapshot)
    }

    func toggleArtist(index: Int) {
        guard store.toggleArtist(index: index) else { return }
        render(store.snapshot)
    }

    func toggleArtist(_ name: String) {
        guard store.toggleArtist(named: name) else { return }
        render(store.snapshot)
    }

    @discardableResult
    func clearArtistFilter() -> Bool {
        guard store.clearArtistFilter() else { return false }
        render(store.snapshot)
        return true
    }

    func resetView() {
        if !currentSection.isDashboard {
            navigation.select(.overview)
            return
        }
        guard store.reset() else { return }
        render(store.snapshot)
    }

    @discardableResult
    private func handleEscape() -> Bool {
        if !currentSection.isDashboard {
            navigation.select(.overview)
            return true
        }
        return clearArtistFilter()
    }

    /// Opens Replay at a matching archive period, replacing the Replay view.
    func openReplay(period: String? = nil) {
        pendingReplayPeriod = period
        navigation.select(.replay)
    }

    /// Forces synchronous GPU draw frames for verification screenshots.
    func redrawChartsNow() {
        barChartView.redrawNow()
        donutChartView.redrawNow()
    }

    // MARK: - UI Construction

    private func buildErrorUI(message: String) {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true
        content.layer?.backgroundColor = Theme.canvas.cgColor

        let card = CardView()
        card.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(card)

        let title = NSTextField(labelWithString: "Dashboard Snapshot Not Loaded")
        title.font = FontSupport.system(size: 19, weight: .semibold)
        title.textColor = Theme.textPrimary
        title.translatesAutoresizingMaskIntoConstraints = false

        let detail = NSTextField(wrappingLabelWithString: message)
        detail.font = FontSupport.system(size: 12.5)
        detail.textColor = Theme.textSecondary
        detail.alignment = .left
        detail.isSelectable = true
        detail.maximumNumberOfLines = 0
        detail.translatesAutoresizingMaskIntoConstraints = false

        let footer = NSTextField(labelWithString: "No listening data is bundled with this app.")
        footer.font = FontSupport.system(size: 11.5, weight: .medium)
        footer.textColor = Theme.textTertiary
        footer.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(title)
        card.addSubview(detail)
        card.addSubview(footer)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 660),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 28),
            card.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -28),

            title.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 26),
            title.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -26),
            title.topAnchor.constraint(equalTo: card.topAnchor, constant: 24),

            detail.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 26),
            detail.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -26),
            detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 12),

            footer.leadingAnchor.constraint(equalTo: detail.leadingAnchor),
            footer.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -26),
            footer.topAnchor.constraint(equalTo: detail.bottomAnchor, constant: 16),
            footer.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -20)
        ])
    }

    @objc private func beginScrolling() {
        barChartView.suspendHover = true
        donutChartView.suspendHover = true
        for row in genreRowViews {
            row.suspendHover = true
            row.setHighlighted(false)
        }
        barChartView.setHoveredIndex(nil)
        donutChartView.setHoveredGenre(nil, notify: true)
    }

    @objc private func endScrolling() {
        barChartView.suspendHover = false
        donutChartView.suspendHover = false
        for row in genreRowViews { row.suspendHover = false }
    }

    private func buildDashboardUI() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true
        content.layer?.backgroundColor = Theme.canvas.cgColor

        navigation.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(navigation)
        navigation.onPeriod = { [weak self] period in
            guard let self else { return }
            if let period {
                self.store.selectPeriod(period)
            } else {
                self.store.reset()
            }
            self.render(self.store.snapshot)
            self.scrollDocument.scroll(.zero)
        }
        navigation.onArtist = { [weak self] index in
            guard let self else { return }
            if self.store.selectedArtistIndex != index { self.toggleArtist(index: index) }
            self.scrollDocument.scroll(.zero)
        }
        navigation.onSection = { [weak self] section in
            self?.show(section: section)
        }
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .none
        (window as? DashboardWindow)?.dashboardScrollView = scrollView
        scrollView.hasVerticalScroller = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(beginScrolling),
            name: NSScrollView.willStartLiveScrollNotification, object: scrollView
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(endScrolling),
            name: NSScrollView.didEndLiveScrollNotification, object: scrollView
        )
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scrollView)

        let insightsHost = NSView()
        let replayHost = NSView()
        let statisticsHost = NSView()
        insightsHost.translatesAutoresizingMaskIntoConstraints = false
        replayHost.translatesAutoresizingMaskIntoConstraints = false
        statisticsHost.translatesAutoresizingMaskIntoConstraints = false
        replayHost.wantsLayer = true
        replayHost.layer?.backgroundColor = InsightPalette.ink.cgColor
        insightsHost.isHidden = true
        replayHost.isHidden = true
        statisticsHost.isHidden = true
        content.addSubview(insightsHost)
        content.addSubview(replayHost)
        content.addSubview(statisticsHost)
        self.insightsHost = insightsHost
        self.replayHost = replayHost
        self.statisticsHost = statisticsHost
        for host in [insightsHost, replayHost, statisticsHost] {
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                host.topAnchor.constraint(equalTo: navigation.bottomAnchor),
                host.bottomAnchor.constraint(equalTo: content.bottomAnchor)
            ])
        }

        scrollDocument.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = scrollDocument

        let headerSection = makeHeaderSection()
        let kpiSection = makeKpiSection()
        let chartCard = makeDailyChartCard()
        let bottomSection = makeBottomSplitSection()

        let mainStack = NSStackView(views: [
            headerSection,
            navigation.previews,
            navigation.insight,
            kpiSection,
            chartCard,
            bottomSection
        ])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 16
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        scrollDocument.addSubview(mainStack)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            navigation.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            navigation.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            navigation.topAnchor.constraint(equalTo: content.topAnchor),
            scrollView.topAnchor.constraint(equalTo: navigation.bottomAnchor),
            navigation.insight.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            navigation.previews.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor),

            scrollDocument.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            scrollDocument.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            scrollDocument.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            scrollDocument.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            mainStack.topAnchor.constraint(equalTo: scrollDocument.topAnchor, constant: 24),
            mainStack.bottomAnchor.constraint(equalTo: scrollDocument.bottomAnchor, constant: -26),
            mainStack.centerXAnchor.constraint(equalTo: scrollDocument.centerXAnchor),
            mainStack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollDocument.leadingAnchor, constant: 28),
            mainStack.trailingAnchor.constraint(lessThanOrEqualTo: scrollDocument.trailingAnchor, constant: -28),
            mainStack.widthAnchor.constraint(lessThanOrEqualToConstant: 1320),

            headerSection.leadingAnchor.constraint(equalTo: mainStack.leadingAnchor),
            headerSection.trailingAnchor.constraint(equalTo: mainStack.trailingAnchor),
            kpiSection.leadingAnchor.constraint(equalTo: mainStack.leadingAnchor),
            kpiSection.trailingAnchor.constraint(equalTo: mainStack.trailingAnchor),
            chartCard.leadingAnchor.constraint(equalTo: mainStack.leadingAnchor),
            chartCard.trailingAnchor.constraint(equalTo: mainStack.trailingAnchor),
            bottomSection.leadingAnchor.constraint(equalTo: mainStack.leadingAnchor),
            bottomSection.trailingAnchor.constraint(equalTo: mainStack.trailingAnchor)
        ])

        // Keep horizontal margins tight up to max readable width.
        let fillWidth = mainStack.widthAnchor.constraint(equalTo: scrollDocument.widthAnchor, constant: -56)
        fillWidth.priority = .defaultHigh
        fillWidth.isActive = true

        // Sync hover from Metal donut directly to reused genre legend rows.
        donutChartView.onHoverGenreChanged = { [weak self] key in
            guard let self else { return }
            for row in self.genreRowViews {
                row.setHighlighted(key != nil && row.genreKey == key)
            }
        }
    }

    private func makeHeaderSection() -> NSView {
        heading.font = InsightType.system(28, .bold)
        heading.textColor = InsightPalette.graphite
        heading.lineBreakMode = .byTruncatingTail
        heading.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        filterChip.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true
        filterChip.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        filterChip.cell?.lineBreakMode = .byTruncatingTail

        spanLabel.font = InsightType.system(13, .medium)
        spanLabel.textColor = InsightPalette.secondary

        subtitleSep.font = InsightType.system(13, .medium)
        subtitleSep.textColor = InsightPalette.tertiary

        subtitleTail.font = InsightType.system(13, .regular)
        subtitleTail.textColor = InsightPalette.tertiary

        filterChip.target = self
        filterChip.action = #selector(clearArtistAction(_:))
        filterChip.isHidden = true

        let subtitleRow = NSStackView(views: [spanLabel, subtitleSep, subtitleTail, filterChip])
        subtitleRow.orientation = .horizontal
        subtitleRow.alignment = .centerY
        subtitleRow.spacing = 6

        let leftTextStack = NSStackView(views: [heading, subtitleRow])
        leftTextStack.orientation = .vertical
        leftTextStack.alignment = .leading
        leftTextStack.spacing = 5

        let leftGroup = leftTextStack


        // Native NSSegmentedControl for time range selection
        rangeControl.target = self
        rangeControl.action = #selector(rangeSegmentChanged(_:))
        rangeControl.segmentStyle = .rounded
        rangeControl.controlSize = .regular
        rangeControl.font = FontSupport.system(size: 12, weight: .medium)
        rangeControl.selectedSegmentBezelColor = InsightPalette.violet
        for i in 0..<TimeRange.allCases.count {
            rangeControl.setWidth(68, forSegment: i)
        }
        rangeControl.selectedSegment = 1 // 30 Days default
        rangeControl.setAccessibilityLabel("Time range")

        resetButton.target = self
        resetButton.action = #selector(resetAction(_:))
        resetButton.toolTip = "Reset to 30 days and all artists (⌘0)"

        let rightGroup = NSStackView(views: [rangeControl, resetButton])
        rightGroup.orientation = .horizontal
        rightGroup.alignment = .centerY
        rightGroup.spacing = 10

        let container = NSView()
        leftGroup.translatesAutoresizingMaskIntoConstraints = false
        rightGroup.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(leftGroup)
        container.addSubview(rightGroup)

        NSLayoutConstraint.activate([
            leftGroup.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            leftGroup.topAnchor.constraint(equalTo: container.topAnchor),
            leftGroup.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            rightGroup.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            rightGroup.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            rightGroup.leadingAnchor.constraint(greaterThanOrEqualTo: leftGroup.trailingAnchor, constant: 16)
        ])

        return container
    }

    private func makeKpiSection() -> NSView {
        let row = NSStackView(views: [kpiTotal, kpiArtists, kpiAverage, kpiPeak])
        row.orientation = .horizontal
        row.distribution = .fillEqually
        row.spacing = 14
        return row
    }

    private func makeDailyChartCard() -> NSView {
        let card = CardView()

        chartTitleLabel.font = FontSupport.system(size: 15, weight: .semibold)
        chartTitleLabel.textColor = Theme.textPrimary

        chartSubtitleLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        chartSubtitleLabel.textColor = Theme.textSecondary

        let titleStack = NSStackView(views: [chartTitleLabel, chartSubtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 2

        minutesAxisLabel.font = FontSupport.system(size: 11.5, weight: .medium)
        minutesAxisLabel.textColor = Theme.textSecondary

        avgLegendLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .medium)
        avgLegendLabel.textColor = Theme.textSecondary

        let minutesLegend = NSStackView(views: [LegendSwatchView(style: .solidBar), minutesAxisLabel])
        minutesLegend.orientation = .horizontal
        minutesLegend.alignment = .centerY
        minutesLegend.spacing = 5

        let avgLegend = NSStackView(views: [LegendSwatchView(style: .dashedLine), avgLegendLabel])
        avgLegend.orientation = .horizontal
        avgLegend.alignment = .centerY
        avgLegend.spacing = 5

        let legendGroup = NSStackView(views: [minutesLegend, avgLegend])
        legendGroup.orientation = .horizontal
        legendGroup.alignment = .centerY
        legendGroup.spacing = 14

        let headerRow = NSView()
        titleStack.translatesAutoresizingMaskIntoConstraints = false
        legendGroup.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(titleStack)
        headerRow.addSubview(legendGroup)

        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            titleStack.topAnchor.constraint(equalTo: headerRow.topAnchor),
            titleStack.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),

            legendGroup.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            legendGroup.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            legendGroup.leadingAnchor.constraint(greaterThanOrEqualTo: titleStack.trailingAnchor, constant: 12)
        ])

        barChartView.translatesAutoresizingMaskIntoConstraints = false
        barChartView.heightAnchor.constraint(equalToConstant: 196).isActive = true

        headerRow.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(headerRow)
        card.addSubview(barChartView)

        NSLayoutConstraint.activate([
            headerRow.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            headerRow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            headerRow.topAnchor.constraint(equalTo: card.topAnchor, constant: 15),

            barChartView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            barChartView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            barChartView.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 10),
            barChartView.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12)
        ])

        return card
    }

    private func makeBottomSplitSection() -> NSView {
        let artistsCard = makeRankedArtistsCard()
        let genreCard = makeGenreBreakdownCard()

        let split = NSView()
        artistsCard.translatesAutoresizingMaskIntoConstraints = false
        genreCard.translatesAutoresizingMaskIntoConstraints = false
        split.addSubview(artistsCard)
        split.addSubview(genreCard)

        NSLayoutConstraint.activate([
            artistsCard.leadingAnchor.constraint(equalTo: split.leadingAnchor),
            artistsCard.topAnchor.constraint(equalTo: split.topAnchor),
            artistsCard.bottomAnchor.constraint(equalTo: split.bottomAnchor),

            genreCard.leadingAnchor.constraint(equalTo: artistsCard.trailingAnchor, constant: 16),
            genreCard.trailingAnchor.constraint(equalTo: split.trailingAnchor),
            genreCard.topAnchor.constraint(equalTo: split.topAnchor),
            genreCard.bottomAnchor.constraint(equalTo: split.bottomAnchor),

            genreCard.widthAnchor.constraint(greaterThanOrEqualToConstant: 310),
            genreCard.widthAnchor.constraint(lessThanOrEqualToConstant: 390),
            genreCard.widthAnchor.constraint(equalTo: artistsCard.widthAnchor, multiplier: 0.52).withPriority(.defaultLow)
        ])

        return split
    }

    private func makeRankedArtistsCard() -> NSView {
        let card = CardView()

        let title = NSTextField(labelWithString: "Ranked Artists")
        title.font = FontSupport.system(size: 15, weight: .semibold)
        title.textColor = Theme.textPrimary

        artistsSubtitleLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        artistsSubtitleLabel.textColor = Theme.textSecondary
        artistsSubtitleLabel.lineBreakMode = .byTruncatingTail

        let titleStack = NSStackView(views: [title, artistsSubtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 2

        showAllButton.activeStyle = true
        showAllButton.target = self
        showAllButton.action = #selector(clearArtistAction(_:))
        showAllButton.isHidden = true

        let header = NSView()
        titleStack.translatesAutoresizingMaskIntoConstraints = false
        showAllButton.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(titleStack)
        header.addSubview(showAllButton)

        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            titleStack.topAnchor.constraint(equalTo: header.topAnchor),
            titleStack.bottomAnchor.constraint(equalTo: header.bottomAnchor),

            showAllButton.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            showAllButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            showAllButton.leadingAnchor.constraint(greaterThanOrEqualTo: titleStack.trailingAnchor, constant: 10)
        ])

        artistsListStack.orientation = .vertical
        artistsListStack.alignment = .width
        artistsListStack.spacing = 2
        artistsListStack.translatesAutoresizingMaskIntoConstraints = false

        unassignedNoteLabel.font = FontSupport.system(size: 10.5, weight: .regular)
        unassignedNoteLabel.textColor = Theme.textSecondary
        unassignedNoteLabel.lineBreakMode = .byWordWrapping
        unassignedNoteLabel.maximumNumberOfLines = 0
        unassignedNoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        unassignedSection.orientation = .vertical
        unassignedSection.alignment = .width
        unassignedSection.spacing = 4
        unassignedSection.translatesAutoresizingMaskIntoConstraints = false
        unassignedSection.addArrangedSubview(unassignedRow)
        unassignedSection.addArrangedSubview(unassignedNoteLabel)
        unassignedSection.isHidden = true

        let artistsBodyStack = NSStackView(views: [artistsListStack, unassignedSection])
        artistsBodyStack.orientation = .vertical
        artistsBodyStack.alignment = .width
        artistsBodyStack.spacing = 6
        artistsBodyStack.translatesAutoresizingMaskIntoConstraints = false

        header.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(header)
        card.addSubview(artistsBodyStack)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            header.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            header.topAnchor.constraint(equalTo: card.topAnchor, constant: 15),

            artistsBodyStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            artistsBodyStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            artistsBodyStack.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
            artistsBodyStack.bottomAnchor.constraint(lessThanOrEqualTo: card.bottomAnchor, constant: -12)
        ])

        return card
    }

    private func makeGenreBreakdownCard() -> NSView {
        let card = CardView()

        let title = NSTextField(labelWithString: "Genre Breakdown")
        title.font = FontSupport.system(size: 15, weight: .semibold)
        title.textColor = Theme.textPrimary

        genreSubtitleLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        genreSubtitleLabel.textColor = Theme.textSecondary
        genreSubtitleLabel.lineBreakMode = .byTruncatingTail

        let titleStack = NSStackView(views: [title, genreSubtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 2
        titleStack.translatesAutoresizingMaskIntoConstraints = false

        donutChartView.translatesAutoresizingMaskIntoConstraints = false
        donutChartView.heightAnchor.constraint(equalToConstant: 146).isActive = true

        genreRowsStack.orientation = .vertical
        genreRowsStack.alignment = .width
        genreRowsStack.spacing = 4
        genreRowsStack.translatesAutoresizingMaskIntoConstraints = false

        genreNoteBox.wantsLayer = true
        genreNoteBox.layer?.backgroundColor = Theme.surfaceSubtle.withAlphaComponent(0.75).cgColor
        genreNoteBox.layer?.cornerRadius = 9
        genreNoteBox.layer?.cornerCurve = .continuous
        genreNoteBox.isHidden = true
        genreNoteBox.translatesAutoresizingMaskIntoConstraints = false

        genreNoteLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        genreNoteLabel.textColor = Theme.textSecondary
        genreNoteLabel.translatesAutoresizingMaskIntoConstraints = false
        genreNoteBox.addSubview(genreNoteLabel)

        card.addSubview(titleStack)
        card.addSubview(donutChartView)
        card.addSubview(genreRowsStack)
        card.addSubview(genreNoteBox)

        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            titleStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            titleStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),

            donutChartView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            donutChartView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            donutChartView.topAnchor.constraint(equalTo: titleStack.bottomAnchor, constant: 6),

            genreRowsStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            genreRowsStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            genreRowsStack.topAnchor.constraint(equalTo: donutChartView.bottomAnchor, constant: 6),

            genreNoteBox.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            genreNoteBox.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            genreNoteBox.topAnchor.constraint(equalTo: genreRowsStack.bottomAnchor, constant: 8),
            genreNoteBox.bottomAnchor.constraint(lessThanOrEqualTo: card.bottomAnchor, constant: -12),

            genreNoteLabel.leadingAnchor.constraint(equalTo: genreNoteBox.leadingAnchor, constant: 10),
            genreNoteLabel.trailingAnchor.constraint(equalTo: genreNoteBox.trailingAnchor, constant: -10),
            genreNoteLabel.topAnchor.constraint(equalTo: genreNoteBox.topAnchor, constant: 8),
            genreNoteLabel.bottomAnchor.constraint(equalTo: genreNoteBox.bottomAnchor, constant: -8),

            genreRowsStack.bottomAnchor.constraint(lessThanOrEqualTo: card.bottomAnchor, constant: -12)
        ])

        return card
    }

    // MARK: - Sections

    private func show(section: HistorySection) {
        currentSection = section
        if !section.isDashboard, let window {
            window.makeFirstResponder(nil)
        }
        switch section {
        case .overview, .years, .eras:
            insightsHost?.isHidden = true
            replayHost?.isHidden = true
            statisticsHost?.isHidden = true
            if scrollView.isHidden {
                scrollView.isHidden = false
                reveal(scrollView)
            } else {
                scrollView.alphaValue = 1
            }
        case .insights:
            scrollView.isHidden = true
            replayHost?.isHidden = true
            statisticsHost?.isHidden = true
            loadInsightsView()
            insightsHost?.isHidden = false
            reveal(insightsHost)
        case .replay:
            scrollView.isHidden = true
            insightsHost?.isHidden = true
            statisticsHost?.isHidden = true
            loadReplayView()
            replayHost?.isHidden = false
            reveal(replayHost)
        case .statistics:
            scrollView.isHidden = true
            insightsHost?.isHidden = true
            replayHost?.isHidden = true
            loadStatisticsView()
            statisticsHost?.isHidden = false
            reveal(statisticsHost)
        }
    }

    private func reveal(_ view: NSView?) {
        guard let view else { return }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            view.alphaValue = 1
            return
        }
        view.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            view.animator().alphaValue = 1
        }
    }

    private func pin(_ child: NSView, to host: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            child.topAnchor.constraint(equalTo: host.topAnchor),
            child.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
    }

    private func loadInsightsView() {
        guard let host = insightsHost else { return }
        for view in host.subviews { view.removeFromSuperview() }
        let archive = ReplayArchive.load(beside: store.sourcePath)
        let insights = archive?.insights(beside: store.sourcePath) ?? []
        let view = InsightsView(archive: archive, insights: insights, sourcePath: store.sourcePath)
        view.onOpenReplay = { [weak self] key in
            self?.openReplay(period: key)
        }
        pin(view, to: host)
        insightsView = view
    }

    private func loadReplayView() {
        guard let host = replayHost else { return }
        for view in host.subviews { view.removeFromSuperview() }
        replayView = nil
        activeReplayInitialPeriod = nil
        let requested = pendingReplayPeriod
        pendingReplayPeriod = nil
        guard let archive = ReplayArchive.load(beside: store.sourcePath) else {
            let missing = InsightMissingStateView(
                title: "Replay archive not found",
                message: "Build the historical Replay archive beside dashboard.json. Run this from the repository root:",
                symbolName: "play.circle",
                style: .ink
            )
            pin(missing, to: host)
            return
        }
        let insights = archive.insights(beside: store.sourcePath)
        let initial = requested.flatMap { key in
            archive.periods.contains(where: { $0.key == key }) ? key : nil
        }
        let view = ReplayView(archive: archive, insights: insights, initialPeriod: initial)
        pin(view, to: host)
        replayView = view
        activeReplayInitialPeriod = initial
    }

    private func loadStatisticsView() {
        guard let host = statisticsHost else { return }
        for view in host.subviews { view.removeFromSuperview() }
        let archive = StatisticsArchive.load(beside: store.sourcePath)
        let view = StatisticsView(archive: archive, sourcePath: store.sourcePath)
        pin(view, to: host)
        statisticsView = view
    }

    // MARK: - State Rendering

    private func render(_ s: DashboardSnapshot) {
        // Header
        navigation.update(s)
        rangeControl.isHidden = store.period != nil
        heading.stringValue = store.period.map { $0.kind == .year ? "Your \($0.title)" : "\($0.title)   ·   \($0.span)" } ?? "Listening overview"
        subtitleTail.stringValue = store.period?.note ?? "Recorded time"
        if let period = store.period {
            spanLabel.stringValue = period.kind == .year ? period.span : "Exploratory"
        } else if s.range.isAllTime {
            spanLabel.stringValue = s.dateSpanLabel
        } else {
            spanLabel.stringValue = s.dateSpanLabel
        }
        subtitleSep.isHidden = s.selectedArtist != nil
        if let artist = s.selectedArtist {
            subtitleTail.isHidden = true
            filterChip.setArtist(artist)
            filterChip.isHidden = false
        } else {
            subtitleTail.isHidden = false
            filterChip.isHidden = true
        }

        if let idx = TimeRange.allCases.firstIndex(of: s.range) {
            rangeControl.selectedSegment = idx
        }

        let isDefault = store.isDefaultState
        resetButton.isEnabled = !isDefault
        resetButton.activeStyle = !isDefault
        resetMenuItem?.isEnabled = !isDefault

        // KPI Cards — every displayed duration rounds aggregated milliseconds once.
        let totalFootnote: String = s.selectedArtist != nil
            ? "\(FormatSupport.formatMinutesShort(milliseconds: s.totalMilliseconds)) · \(FormatSupport.formatPercent(s.selectedArtistShareOfWindow)) of window"
            : (s.range.isAllTime
                ? "\(FormatSupport.formatMinutes(milliseconds: s.totalMilliseconds)) across \(s.dayCount) days · \(s.activeDaysCount) active"
                : "\(FormatSupport.formatMinutes(milliseconds: s.totalMilliseconds)) across \(s.dayCount) days")
        kpiTotal.update(value: FormatSupport.formatDuration(milliseconds: s.totalMilliseconds), footnote: totalFootnote)

        let artistsFootnote: String = {
            if s.selectedArtistIsUnknown {
                return "Unassigned bucket · not a unique artist"
            }
            if let genre = s.selectedArtistGenre, let rank = s.selectedArtistRank {
                return "\(genre) · Rank #\(rank) of \(s.totalRankedArtistCount)"
            }
            return "Across \(s.windowGenreCount) genres"
        }()
        let artistsSuffix: String? = s.selectedArtist != nil ? "of \(s.windowUniqueArtistsCount)" : nil
        kpiArtists.update(
            value: "\(s.uniqueArtistsCount)",
            suffix: artistsSuffix,
            footnote: artistsFootnote
        )

        let activePct = s.dayCount > 0 ? Double(s.activeDaysCount) / Double(s.dayCount) : 0
        let avgFootnote = "Active \(s.activeDaysCount) of \(s.dayCount) days (\(FormatSupport.formatWholePercent(activePct)))"
        kpiAverage.update(
            value: FormatSupport.formatDuration(milliseconds: Int64(s.dailyAverageMilliseconds.rounded())),
            suffix: "/ day",
            footnote: avgFootnote
        )

        if let peak = s.peakDay, peak.milliseconds > 0 {
            let peakLabel: String
            if s.range.isAllTime {
                peakLabel = "\(peak.shortLabel), \(String(peak.isoDay.prefix(4)))"
            } else {
                peakLabel = peak.shortLabel
            }
            kpiPeak.update(value: peakLabel, footnote: FormatSupport.formatMinutes(milliseconds: peak.milliseconds))
        } else {
            kpiPeak.update(value: "—", footnote: "No recorded time in range")
        }

        // Adaptive Metal Bar Chart (daily, monthly, or yearly buckets)
        let chartBaseTitle = "\(s.chartGranularity.titleAdjective) listening"
        chartTitleLabel.stringValue = s.selectedArtist.map { "\(chartBaseTitle) · \($0)" } ?? chartBaseTitle
        chartSubtitleLabel.stringValue = "Recorded time per \(s.chartGranularity.noun) — hover any \(s.chartGranularity.noun) for details"
        minutesAxisLabel.stringValue = s.chartGranularity == .day ? "Minutes" : "Minutes / \(s.chartGranularity.noun)"
        let avgRounded = FormatSupport.roundedMinutes(milliseconds: s.chartAverageMinutes * 60_000.0)
        if s.chartGranularity == .day {
            avgLegendLabel.stringValue = "Avg \(FormatSupport.formatDuration(minutes: avgRounded))"
        } else {
            avgLegendLabel.stringValue = "Avg \(FormatSupport.formatDuration(minutes: avgRounded)) / \(s.chartGranularity.noun)"
        }
        barChartView.update(
            series: s.chartBuckets,
            range: s.range,
            granularity: s.chartGranularity,
            selectedArtist: s.selectedArtist,
            dailyAverage: s.chartAverageMinutes,
            yAxisUpperBound: s.yAxisUpperBound
        )

        // Ranked Artists List — reuse row controls across renders.
        if s.selectedArtistIsUnknown {
            artistsSubtitleLabel.stringValue = "Filtered to unassigned time — click row again to clear"
        } else if s.selectedArtist != nil {
            if s.pinnedSelectedArtist {
                artistsSubtitleLabel.stringValue = "Top \(s.maxVisibleArtists) of \(s.totalRankedArtistCount) + selected — click again to clear"
            } else {
                artistsSubtitleLabel.stringValue = "Showing \(s.selectedArtist ?? "") — click again to clear"
            }
        } else if s.totalRankedArtistCount > s.maxVisibleArtists {
            artistsSubtitleLabel.stringValue = "Showing top \(s.maxVisibleArtists) of \(s.totalRankedArtistCount) ranked artists"
        } else if s.unassignedArtist != nil {
            artistsSubtitleLabel.stringValue = "Click an artist or the unassigned bucket to filter"
        } else {
            artistsSubtitleLabel.stringValue = "Click any artist to filter chart and stats"
        }
        showAllButton.isHidden = (s.selectedArtist == nil)

        let visibleArtists = s.visibleArtists
        while artistRowViews.count < visibleArtists.count {
            let row = ArtistRowControl()
            artistsListStack.addArrangedSubview(row)
            artistRowViews.append(row)
        }
        let maxArtistMs = max(s.maxArtistMilliseconds, 1)
        for (i, row) in artistRowViews.enumerated() {
            if i < visibleArtists.count {
                let artist = visibleArtists[i]
                row.isHidden = false
                row.configure(
                    artist: artist,
                    ratio: Double(artist.milliseconds) / Double(maxArtistMs),
                    isSelected: s.selectedArtistIndex == artist.index,
                    hasAnySelection: s.selectedArtistIndex != nil
                ) { [weak self] clickedIndex in
                    self?.toggleArtist(index: clickedIndex)
                }
            } else {
                row.isHidden = true
            }
        }

        // Unassigned artist bucket: distinct from ranked people, still filterable.
        if let unassigned = s.unassignedArtist {
            unassignedSection.isHidden = false
            let scale = Double(max(s.maxArtistMilliseconds, unassigned.milliseconds, 1))
            let isSelected = s.selectedArtistIndex == unassigned.index
            unassignedNoteLabel.stringValue = "\(FormatSupport.formatDuration(milliseconds: unassigned.milliseconds)) (\(FormatSupport.formatPercent(unassigned.share)) of window time) · \(UnassignedArtistStat.explanation)"
            unassignedRow.configure(
                stat: unassigned,
                ratio: Double(unassigned.milliseconds) / scale,
                isSelected: isSelected,
                hasAnySelection: s.selectedArtistIndex != nil
            ) { [weak self] clickedIndex in
                self?.toggleArtist(index: clickedIndex)
            }
        } else {
            unassignedSection.isHidden = true
        }

        // Genre Breakdown (Metal Donut + Synced Reused Legend Rows)
        if let selected = s.selectedArtist {
            if s.otherGenreMemberCount > 0 {
                genreSubtitleLabel.stringValue = "Filtered to \(selected) · Other groups \(s.otherGenreMemberCount)"
            } else {
                genreSubtitleLabel.stringValue = "Filtered to \(selected)"
            }
        } else if s.totalGenreCount > s.genreBreakdown.count {
            let namedCount = s.genreBreakdown.filter { !$0.isOther }.count
            genreSubtitleLabel.stringValue = "Showing \(namedCount) of \(s.totalGenreCount) genres · \(s.otherGenreMemberCount) in Other"
        } else {
            genreSubtitleLabel.stringValue = "Share of recorded time across genres"
        }
        donutChartView.update(genres: s.genreBreakdown, totalMilliseconds: s.totalMilliseconds)

        while genreRowViews.count < s.genreBreakdown.count {
            let row = GenreRowView()
            row.onHoverChanged = { [weak self] key in
                self?.donutChartView.setHoveredGenre(key, notify: false)
            }
            genreRowsStack.addArrangedSubview(row)
            genreRowViews.append(row)
        }
        let hoveredKey = donutChartView.hoveredGenreKey
        for (i, row) in genreRowViews.enumerated() {
            if i < s.genreBreakdown.count {
                let genre = s.genreBreakdown[i]
                row.isHidden = false
                row.configure(genre: genre)
                row.setHighlighted(hoveredKey != nil && row.genreKey == hoveredKey)
            } else {
                row.isHidden = true
            }
        }

        if let artist = s.selectedArtist, let primary = s.genreBreakdown.first, !primary.isOther {
            let subject = s.selectedArtistIsUnknown ? "Unassigned time" : artist
            genreNoteLabel.stringValue =
                "\(subject) accounts for \(FormatSupport.formatPercent(primary.shareOfWindowGenre)) of \(primary.name) recorded time (\(FormatSupport.formatMinutes(milliseconds: primary.milliseconds)) of \(FormatSupport.formatMinutes(milliseconds: primary.windowMilliseconds))) in this window."
            genreNoteBox.isHidden = false
        } else {
            genreNoteBox.isHidden = true
        }
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
