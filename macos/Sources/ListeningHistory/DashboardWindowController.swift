import AppKit
import QuartzCore

// MARK: - Direct window key equivalents

enum DashboardShortcutCommand: Equatable {
    case range(TimeRange)
    case reset
    case toggleSidebar
}

enum DashboardShortcuts {
    /// Pure resolver shared by the window's direct key-equivalent handler and tests.
    static func resolve(keyEquivalent: String, modifiers: NSEvent.ModifierFlags) -> DashboardShortcutCommand? {
        let relevant = modifiers.intersection([.command, .option, .control, .shift])
        if relevant == .command {
            switch keyEquivalent {
            case "1": return .range(.days7)
            case "2": return .range(.days30)
            case "3": return .range(.days90)
            case "4": return .range(.allTime)
            case "0": return .reset
            case "\\": return .toggleSidebar
            default: return nil
            }
        }
        if relevant == [.command, .control] && keyEquivalent.lowercased() == "s" {
            return .toggleSidebar
        }
        return nil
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
    weak var dashboardBarChartView: MetalBarChartView?
    weak var sidebarNavigation: HistoryNavigation?

    private enum ScrollRoute {
        case dashboard
        case chart
    }
    private var activeScrollRoute: ScrollRoute?

    // The dashboard has one vertical scrolling surface, except that horizontal
    // wheel/swipe gestures over the scrollable daily chart belong to the chart.
    // Latch the chosen target through the gesture and its momentum phase so a
    // swipe cannot bounce between the page and the chart.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel {
            switch scrollRoute(for: event) {
            case .chart:
                dashboardBarChartView?.scrollWheel(with: event)
                return
            case .dashboard:
                if let scroll = dashboardScrollView {
                    scroll.scrollWheel(with: event)
                    return
                }
            case nil:
                break
            }
        }
        super.sendEvent(event)
    }

    private func scrollRoute(for event: NSEvent) -> ScrollRoute? {
        guard let scroll = dashboardScrollView,
              !scroll.isHidden, scroll.alphaValue > 0.01,
              scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) else {
            activeScrollRoute = nil
            return nil
        }
        let phase = event.phase
        let momentum = event.momentumPhase
        let continuous = !phase.isEmpty || !momentum.isEmpty
        if !continuous || phase.contains(.began) || phase.contains(.mayBegin) {
            activeScrollRoute = nil
        }
        if activeScrollRoute == nil, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
            activeScrollRoute = chartHandlesScroll(event) ? .chart : .dashboard
        }
        let route = activeScrollRoute ?? .dashboard
        if momentum.contains(.ended) || momentum.contains(.cancelled) || phase.contains(.cancelled) {
            activeScrollRoute = nil
        }
        return route
    }

    private func chartHandlesScroll(_ event: NSEvent) -> Bool {
        guard let chart = dashboardBarChartView,
              !chart.isHiddenOrHasHiddenAncestor,
              chart.isScrollable else {
            return false
        }
        let local = chart.convert(event.locationInWindow, from: nil)
        guard chart.bounds.contains(local) else { return false }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        if abs(dx) > abs(dy), abs(dx) > 0 { return true }
        // Shift + wheel maps a vertical wheel to horizontal chart browsing.
        if event.modifierFlags.contains(.shift), abs(dy) > 0 { return true }
        return false
    }

    var onEscapePressed: (() -> Bool)?
    var onShortcut: ((DashboardShortcutCommand) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "f",
           let nav = sidebarNavigation,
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

final class DashboardWindowController: NSWindowController, NSWindowDelegate {
    let store: DashboardStore
    let sessionStore: SessionStateStore
    private let settings: AppSettings
    private var restoredSession: SessionState?
    private var didBuildDashboard = false
    private var isRestoringSession = false
    private var lastWindowFrameSave = Date.distantPast
    /// Overview's own range and artist filter survive switching into Explore
    /// sections (Insights, Replay, Statistics, Discovery) and period contexts
    /// (Years / Listening eras). Only an explicit Reset / ⌘0 clears them.
    private var overviewRange: TimeRange = .days30
    private var overviewCustomDays: Int?
    private var overviewArtistIndex: Int?
    let barChartView = MetalBarChartView()
    let donutChartView = MetalDonutChartView()

    // Compact top utility strip controls
    private let utilityBar = LayerSurfaceView()
    let spanLabel = NSTextField(labelWithString: "")
    let subtitleTail = NSTextField(labelWithString: "")
    private let filterChip = FilterChipButton()
    private let resetButton = AccentButton(title: "Reset")
    private let rangeControl = UtilityRangeControl(
        labels: ["7D", "30D", "90D", "All", "Custom"],
        accessibilityLabels: ["Last 7 days", "Last 30 days", "Last 90 days", "All time", "Custom range"],
        segmentWidths: [34, 34, 34, 34, 50],
        height: UtilityRangeControl.controlHeight
    )
    private let rangeControlGroup = LiquidGlassSurfaceView(configuration: .init(
        style: .regular,
        cornerRadius: 10,
        tintColor: Theme.controlGlassTint,
        interactive: true,
        fallbackMaterial: .headerView,
        fallbackColor: Theme.controlSurface,
        fallbackBorderColor: Theme.border,
        fallbackBorderWidth: 0.75,
        groupingSpacing: 8
    ))

    // Editorial hero & quiet inline supporting metrics
    let heroTotal = HeroTotalView()
    let metricArtists = QuietMetricView(title: "ARTISTS")
    let metricAverage = QuietMetricView(title: "DAILY AVG")
    let metricPeak = QuietMetricView(title: "PEAK DAY")
    private(set) var heroBandView: HeroBandView?

    // Chart header
    private let chartTitleLabel = NSTextField(labelWithString: "Daily listening")
    private let chartSubtitleLabel = NSTextField(labelWithString: "")
    private let periodBackButton = AccentButton(title: "← All years")
    private let avgLegendLabel = NSTextField(labelWithString: "Avg 0m")
    private let yearCalendarView = YearCalendarHeatmapView()
    private var drilledParentPeriod: ListeningPeriod?
    private var drilledFromOverview = false

    // Ranked artists section
    private let artistsSubtitleLabel = NSTextField(labelWithString: "Click to filter")
    private let showAllButton = AccentButton(title: "Show all")
    private let artistsListStack = NSStackView()
    private let unassignedSection = NSStackView()
    private let unassignedRow = UnassignedArtistRowControl()
    private let unassignedNoteLabel = NSTextField(wrappingLabelWithString: "")
    private var artistRowViews: [ArtistRowControl] = []

    // Genre section
    private let genreSubtitleLabel = NSTextField(labelWithString: "")
    private let genreRowsStack = NSStackView()
    private let genreNoteBox = LayerSurfaceView()
    private let genreNoteLabel = NSTextField(wrappingLabelWithString: "")
    private var genreRowViews: [GenreRowView] = []

    // Topography cards (topography.json beside dashboard.json)
    private let topographyView = ListeningTopographyView()
    private let weeklyRhythmView = WeeklyRhythmCardView()
    private let environmentView = ListeningEnvironmentCardView()
    private let topographySection = NSStackView()
    private var topographyLoadTask: Task<Void, Never>?

    // Menu hook to keep Reset menu item enabled state synced
    weak var resetMenuItem: NSMenuItem? {
        didSet { updateResetControlState() }
    }
    private var customRangePopover: NSPopover?
    private(set) var customRangeController: CustomRangePopoverController?

    /// Reset is available whenever the range, artist filter, period, or day
    /// selection differs from the default Overview state.
    var isResetAvailable: Bool {
        !store.isDefaultState || selectedDayISO != nil || barChartView.selectedIndex != nil
    }

    var isCustomRangeEditorPresented: Bool {
        customRangePopover?.isShown == true
    }

    // Native day drilldown
    let dayDetailView = DayDetailView()
    private(set) var selectedDayISO: String?
    private(set) var dayDetailArchive: DayDetailArchive?
    private(set) var isDayArchiveLoading = false

    // All-history music detail flow. One shared overlay host sits above every
    // section so artist, album and song pages keep the source view untouched.
    private(set) lazy var musicDetailCoordinator = MusicDetailCoordinator(
        store: store,
        makeOrigin: { [weak self] in self?.makeMusicOrigin() ?? MusicOriginState() },
        onOpenSongs: { [weak self] action in self?.openSongs(with: action) }
    )
    var musicNavigation: MusicNavigationModel { musicDetailCoordinator.navigation }
    var musicDetailView: MusicDetailView? { musicDetailCoordinator.detailView }
    private var pendingSongsAction: MusicSongsAction?

    // Background preloads so opening Statistics or clicking a day never blocks UI.
    private var dayArchiveLoadTask: Task<Void, Never>?
    private var dayDetailLoadGeneration = 0
    private var usesSynchronousDayArchive = false
    private var usesSynchronousStatisticsCapture = false
    private var statisticsPreloadTask: Task<Void, Never>?
    let sectionLoader = DashboardSectionLoader()
    enum DiscoveryLoadState: Equatable {
        case idle
        case loading
        case loaded
        case unavailable
    }

    private var sectionPreloadTask: Task<Void, Never>?
    private var sectionPreloadGeneration: UInt64 = 0
    private var discoveryLoadTask: Task<Void, Never>?
    private var discoveryLoadGeneration: UInt64 = 0
    private(set) var discoveryLoadState: DiscoveryLoadState = .idle
    var isDiscoveryLoading: Bool { discoveryLoadState == .loading }
    var isDiscoveryUnavailable: Bool { discoveryLoadState == .unavailable }
    private var artistsLoadTask: Task<Void, Never>?
    private var albumsLoadTask: Task<Void, Never>?
    private var artistsLoadGeneration = 0
    private var albumsLoadGeneration = 0
    private var unassignedBreakdownLoaded = false
    private var unassignedBreakdownSummary: String?
    private lazy var covers: CoverLibrary? = CoverLibrary(sourcePath: store.sourcePath)
    private var artworkCatalog: ArtworkCatalogIndex?
    private var artworkCatalogTask: Task<Void, Never>?

    private(set) var currentSection: HistorySection = .overview
    private(set) var erasView: ListeningErasView?
    private(set) var insightsView: InsightsView?
    private(set) var replayView: NSView?
    private(set) var activeReplayInitialPeriod: String?
    private(set) var statisticsView: StatisticsView?
    private(set) var songsView: SongsView?
    private(set) var discoveryView: DiscoveryView?
    private(set) var libraryView: LibraryInsightsView?
    private(set) var artistsView: ArtistsBrowseView?
    private(set) var albumsView: AlbumsBrowseView?

    private let detailContainer = LayerSurfaceView()
    private var erasHost: NSView?
    private var insightsHost: NSView?
    private var replayHost: NSView?
    private var statisticsHost: NSView?
    private var songsHost: NSView?
    private var discoveryHost: NSView?
    private var libraryHost: NSView?
    private var artistsHost: NSView?
    private var albumsHost: NSView?
    private var sectionHostConstraints: [ObjectIdentifier: [NSLayoutConstraint]] = [:]
    private var dashboardConstraints: [NSLayoutConstraint] = []
    private var pendingReplayPeriod: String?

    private(set) lazy var navigation = HistoryNavigation(store: store)
    private let scrollView = NSScrollView()
    private let scrollDocument = FlippedView()

    init(
        store: DashboardStore,
        sessionStore: SessionStateStore = .shared,
        settings: AppSettings = .shared
    ) {
        self.store = store
        self.sessionStore = sessionStore
        self.settings = settings
        let savedSession = sessionStore.load()
        self.restoredSession = savedSession

        let window = DashboardWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1140, height: 854),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Listening History"
        window.backgroundColor = Theme.canvas
        DarkAppearance.apply(to: window)
        window.isReleasedWhenClosed = false
        NativeChrome.configureWindow(window)
        let initialContentFrame = window.contentView?.frame
            ?? NSRect(origin: .zero, size: window.frame.size)
        let appearanceRoot = LayerSurfaceView(frame: initialContentFrame)
        appearanceRoot.autoresizingMask = [.width, .height]
        appearanceRoot.backgroundColorProvider = { Theme.canvas }
        window.contentView = appearanceRoot
        appearanceRoot.frame = initialContentFrame
        window.center()

        super.init(window: window)

        if let savedFrame = savedSession?.windowFrame {
            let clamped = SessionFrameClamp.resolve(
                saved: savedFrame,
                visibleFrames: NSScreen.screens.map(\.visibleFrame)
            )
            window.setFrame(clamped, display: false)
        }

        overviewRange = store.selectedRange
        overviewCustomDays = store.customDayCount
        overviewArtistIndex = store.selectedArtistIndex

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
            case .toggleSidebar:
                self.navigation.toggleSidebar()
                return true
            }
        }

        if let error = store.loadError {
            buildErrorUI(message: error)
        } else {
            buildDashboardUI()
            didBuildDashboard = true
            restoreSessionState()
            render(store.snapshot)
            startBackgroundPreloads()
            startArtworkCatalogLoad()
            startTopographyLoad()
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appSettingsDidChange(_:)),
            name: .appSettingsDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appWillTerminate(_:)),
            name: NSApplication.willTerminateNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidResignActive(_:)),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
        if didBuildDashboard {
            window.delegate = self
        }
        applyInitialDarkAppearance()
    }

    @objc private func appWillTerminate(_ notification: Notification) {
        saveSessionState()
    }

    @objc private func appDidResignActive(_ notification: Notification) {
        saveSessionState()
    }

    // MARK: - Session state persistence

    private func restoreSessionState() {
        guard let state = restoredSession else {
            if settings.startWithSidebarCollapsed {
                navigation.setSidebarCollapsed(true, animated: false)
            }
            return
        }
        isRestoringSession = true
        defer { isRestoringSession = false }

        if let range = state.resolvedRange {
            overviewRange = range
            overviewCustomDays = range == .custom ? state.overviewCustomDays : nil
            if state.overviewPeriod == nil {
                if range == .custom {
                    _ = store.setCustomRange(days: state.overviewCustomDays ?? 30)
                    overviewCustomDays = store.customDayCount
                } else {
                    _ = store.setRange(range)
                }
            }
        }
        if let section = state.resolvedSection, section != .overview {
            let available: Bool
            switch section {
            case .years:
                available = !ListeningPeriod.years(in: store).isEmpty
            case .eras:
                available = !ListeningPeriod.eras(in: store).isEmpty
            default:
                available = true
            }
            if available {
                navigation.select(section)
            }
        }
        if let savedPeriod = state.overviewPeriod, let period = resolvePeriod(savedPeriod) {
            let expectedSection: HistorySection = period.kind == .year ? .years : .eras
            if currentSection == expectedSection {
                store.selectPeriod(period)
            }
        }
        if let collapsed = state.sidebarCollapsed {
            navigation.setSidebarCollapsed(collapsed, animated: false)
        } else if settings.startWithSidebarCollapsed {
            navigation.setSidebarCollapsed(true, animated: false)
        }
    }

    private func resolvePeriod(_ saved: SessionState.Period) -> ListeningPeriod? {
        let periods: [ListeningPeriod]
        switch saved.kind {
        case "year":
            periods = ListeningPeriod.years(in: store)
        case "era":
            periods = ListeningPeriod.eras(in: store)
        default:
            return nil
        }
        return periods.first {
            let kind = $0.kind == .year ? "year" : "era"
            return kind == saved.kind
                && $0.days.lowerBound == saved.lowerDay
                && $0.days.upperBound == saved.upperDay
        }
    }

    /// Snapshots the current dashboard UI state. Returns nil before the
    /// dashboard UI exists (for example an error-only window).
    func currentSessionState() -> SessionState? {
        guard didBuildDashboard else { return nil }
        if currentSection == .overview, store.period == nil {
            overviewRange = store.selectedRange
            overviewCustomDays = store.selectedRange == .custom ? store.customDayCount : nil
        }
        let frame = window.map { SessionState.Frame(rect: $0.frame) }
        var period: SessionState.Period?
        if let active = store.period, currentSection == .years || currentSection == .eras || currentSection == .overview {
            let persistable = active.kind == .month ? drilledParentPeriod : active
            if let persistable {
                period = SessionState.Period(
                    kind: persistable.kind == .year ? "year" : "era",
                    lowerDay: persistable.days.lowerBound,
                    upperDay: persistable.days.upperBound
                )
            }
        }
        return SessionState(
            windowFrame: frame,
            section: currentSection.rawValue,
            sidebarCollapsed: navigation.isSidebarCollapsed,
            overviewRange: overviewRange.rawValue,
            overviewCustomDays: overviewRange == .custom ? overviewCustomDays : nil,
            overviewPeriod: period
        ).sanitized()
    }

    /// Writes the current UI state immediately. Called on termination,
    /// deactivation, section/range/sidebar changes, and window close.
    func saveSessionState() {
        // Headless previews also change section and frame, independently of sidebar callbacks.
        guard !isRestoringSession, !usesSynchronousStatisticsCapture else { return }
        guard let state = currentSessionState() else { return }
        sessionStore.save(state)
    }

    private func persistFrameIfThrottled() {
        let now = Date()
        guard now.timeIntervalSince(lastWindowFrameSave) >= 0.4 else { return }
        lastWindowFrameSave = now
        saveSessionState()
    }

    func windowDidMove(_ notification: Notification) {
        persistFrameIfThrottled()
    }

    func windowDidResize(_ notification: Notification) {
        persistFrameIfThrottled()
    }

    func windowWillClose(_ notification: Notification) {
        saveSessionState()
    }

    /// Applies the fixed dark layer colors once after the window hierarchy exists.
    private func applyInitialDarkAppearance() {
        guard let window else { return }
        window.backgroundColor = Theme.canvas
        if let content = window.contentView, content.layer != nil {
            content.setLayerBackground(Theme.canvas)
        }
        if detailContainer.layer != nil {
            detailContainer.setLayerBackground(Theme.canvas)
        }
        if utilityBar.layer != nil {
            utilityBar.setLayerBackground(Theme.canvas)
        }
        if genreNoteBox.layer != nil {
            genreNoteBox.setLayerBackground(Theme.surfaceSubtle.withAlphaComponent(0.75))
        }
        if replayHost?.layer != nil {
            replayHost?.setLayerBackground(InsightPalette.ink)
        }
        rangeControl.refreshAppearance()
        navigation.refreshAppearance()
        barChartView.refreshAppearance()
        donutChartView.refreshAppearance()
        dayDetailView.refreshAppearance()
        erasView?.refreshAppearance()
        insightsView?.refreshAppearance()
        statisticsView?.refreshAppearance()
        songsView?.refreshAppearance()
        discoveryView?.refreshAppearance()
        artistsView?.refreshAppearance()
        albumsView?.refreshAppearance()
        musicDetailCoordinator.refreshAppearance()
        topographyView.refreshAppearance()
        weeklyRhythmView.refreshAppearance()
        environmentView.refreshAppearance()
        yearCalendarView.refreshAppearance()
    }

    deinit {
        topographyLoadTask?.cancel()
        dayArchiveLoadTask?.cancel()
        sectionPreloadTask?.cancel()
        discoveryLoadTask?.cancel()
        statisticsPreloadTask?.cancel()
        artworkCatalogTask?.cancel()
        artistsLoadTask?.cancel()
        albumsLoadTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Actions

    @objc func rangeSegmentChanged(_ sender: NSSegmentedControl) {
        let index = sender.selectedSegment
        if index == TimeRange.allCases.count {
            presentCustomRangeEditor()
            return
        }
        guard index >= 0, index < TimeRange.allCases.count else {
            syncRangeControl(store.snapshot)
            return
        }
        setRange(TimeRange.allCases[index])
    }

    @objc func resetAction(_ sender: Any?) {
        resetView()
    }

    @objc func clearArtistAction(_ sender: Any?) {
        clearArtistFilter()
    }

    /// Clears any selected chart day / Day Detail drilldown. Called whenever
    /// the active time range changes so stale day selection never survives.
    @discardableResult
    private func clearDaySelectionForRangeChange() -> Bool {
        let hadDay = selectedDayISO != nil || barChartView.selectedIndex != nil
        guard hadDay else { return false }
        selectedDayISO = nil
        barChartView.setSelectedIndex(nil, notify: false)
        updateResetControlState()
        return true
    }

    /// Clears month / year drill state shared by explicit range changes and reset.
    /// Overview restoration context is intentionally left intact.
    @discardableResult
    private func clearDrilledNavigationState() -> Bool {
        let hadDrill = drilledParentPeriod != nil || drilledFromOverview
        drilledParentPeriod = nil
        drilledFromOverview = false
        return hadDrill
    }

    func setRange(_ range: TimeRange) {
        if range == .custom {
            setCustomRange(days: store.customDayCount ?? 30)
            return
        }
        if currentSection != .overview {
            navigation.select(.overview)
        }
        let hadDay = clearDaySelectionForRangeChange()
        let hadDrill = clearDrilledNavigationState()
        let changed = store.setRange(range)
        if changed || hadDay || hadDrill {
            captureOverviewContextIfNeeded()
            render(store.snapshot)
            saveSessionState()
        } else {
            captureOverviewContextIfNeeded()
        }
    }

    func setCustomRange(days: Int) {
        if currentSection != .overview {
            navigation.select(.overview)
        }
        let hadDay = clearDaySelectionForRangeChange()
        let hadDrill = clearDrilledNavigationState()
        let changed = store.setCustomRange(days: days)
        if changed || hadDay || hadDrill {
            captureOverviewContextIfNeeded()
            render(store.snapshot)
            saveSessionState()
        } else {
            captureOverviewContextIfNeeded()
            syncRangeControl(store.snapshot)
        }
    }

    func presentCustomRangeEditor() {
        dismissCustomRangeEditor(syncSelection: false)
        let maxDays = store.maxCustomRangeDays
        let initialDays: Int
        if store.selectedRange == .custom {
            initialDays = store.customDayCount ?? 30
        } else if store.selectedRange == .allTime {
            initialDays = maxDays
        } else {
            initialDays = store.selectedRange.dayCount
        }
        let editor = CustomRangePopoverController(maxDays: maxDays, initialDays: initialDays)
        editor.onApply = { [weak self] days in
            guard let self else { return }
            self.setCustomRange(days: days)
            self.dismissCustomRangeEditor(syncSelection: false)
        }
        editor.onCancel = { [weak self] in
            self?.dismissCustomRangeEditor(syncSelection: true)
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.appearance = DarkAppearance.aqua
        popover.contentViewController = editor
        popover.delegate = self
        customRangeController = editor
        customRangePopover = popover
        popover.show(relativeTo: rangeControl.bounds, of: rangeControl, preferredEdge: .maxY)
    }

    func dismissCustomRangeEditor(syncSelection: Bool) {
        let popover = customRangePopover
        customRangePopover = nil
        customRangeController = nil
        popover?.delegate = nil
        popover?.close()
        if syncSelection {
            syncRangeControl(store.snapshot)
        }
    }

    private func syncRangeControl(_ s: DashboardSnapshot) {
        if let idx = TimeRange.allCases.firstIndex(of: s.range) {
            rangeControl.selectedSegment = idx
            rangeControl.setDisplayLabel(nil, forSegment: TimeRange.allCases.count)
            rangeControl.setAccessibilityLabel("Custom range", forSegment: TimeRange.allCases.count)
        } else if s.range == .custom {
            let days = s.customDayCount ?? store.customDayCount ?? 30
            rangeControl.selectedSegment = TimeRange.allCases.count
            rangeControl.setDisplayLabel("\(days)D", forSegment: TimeRange.allCases.count)
            rangeControl.setAccessibilityLabel(
                "Custom range, \(days) day\(days == 1 ? "" : "s")",
                forSegment: TimeRange.allCases.count
            )
        }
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
        dismissCustomRangeEditor(syncSelection: false)
        let wasOverview = currentSection == .overview
        let hadDay = selectedDayISO != nil || barChartView.selectedIndex != nil
        selectedDayISO = nil
        let hadDrill = clearDrilledNavigationState()
        barChartView.setSelectedIndex(nil, notify: false)
        let storeChanged = store.reset()
        overviewRange = .days30
        overviewCustomDays = nil
        overviewArtistIndex = nil
        if !wasOverview {
            navigation.select(.overview)
        }
        if !storeChanged && !hadDay && !hadDrill && wasOverview {
            updateResetControlState()
            return
        }
        render(store.snapshot)
        saveSessionState()
    }

    // MARK: - Overview context preservation

    private func captureOverviewContextIfNeeded() {
        guard currentSection == .overview, store.period == nil else { return }
        overviewRange = store.selectedRange
        overviewCustomDays = store.selectedRange == .custom ? store.customDayCount : nil
        overviewArtistIndex = store.selectedArtistIndex
    }

    private func restoreOverviewContext() {
        if store.period != nil || store.selectedRange != overviewRange
            || (overviewRange == .custom && store.customDayCount != overviewCustomDays) {
            if overviewRange == .custom {
                _ = store.setCustomRange(days: overviewCustomDays ?? 30)
            } else {
                _ = store.setRange(overviewRange)
            }
        }
        if store.selectedArtistIndex != overviewArtistIndex {
            if let overviewArtistIndex {
                _ = store.toggleArtist(index: overviewArtistIndex)
            } else {
                _ = store.clearArtistFilter()
            }
        }
        overviewRange = store.selectedRange
        overviewCustomDays = store.selectedRange == .custom ? store.customDayCount : nil
        overviewArtistIndex = store.selectedArtistIndex
    }

    /// Selects a daily bar by ISO date (or clears selection when nil).
    /// Returns false when not on a daily chart or when the date is not in the active window.
    @discardableResult
    func selectDay(_ isoDay: String?) -> Bool {
        guard let isoDay else {
            guard selectedDayISO != nil else { return false }
            selectedDayISO = nil
            barChartView.setSelectedIndex(nil, notify: false)
            updateDayDetail(for: store.snapshot)
            updateYearCalendar(for: store.snapshot)
            updateResetControlState()
            return true
        }
        let s = store.snapshot
        guard s.chartGranularity == .day,
              let idx = s.chartBuckets.firstIndex(where: { $0.key == isoDay }) else {
            return false
        }
        selectedDayISO = isoDay
        barChartView.setSelectedIndex(idx, notify: false)
        updateDayDetail(for: s)
        updateYearCalendar(for: s)
        updateResetControlState()
        return true
    }

    @discardableResult
    func clearSelectedDay() -> Bool {
        selectDay(nil)
    }

    @discardableResult
    func stepSelectedDay(_ delta: Int) -> Bool {
        let s = store.snapshot
        guard s.chartGranularity == .day,
              let current = selectedDayISO,
              let idx = s.chartBuckets.firstIndex(where: { $0.key == current }) else {
            return false
        }
        let next = idx + delta
        guard s.chartBuckets.indices.contains(next) else { return false }
        return selectDay(s.chartBuckets[next].key)
    }

    private func drillIntoYear(_ year: Int) {
        guard let period = ListeningPeriod.year(year, in: store) else { return }
        if currentSection == .overview && store.period == nil {
            captureOverviewContextIfNeeded()
            drilledFromOverview = true
        }
        drilledParentPeriod = nil
        selectedDayISO = nil
        store.selectPeriod(period)
        render(store.snapshot)
        saveSessionState()
    }

    private func drillIntoMonth(year: Int, month: Int, selectDayISO: String? = nil) {
        guard let monthPeriod = ListeningPeriod.month(year: year, month: month, in: store) else { return }
        if let existing = store.period, existing.kind == .year {
            drilledParentPeriod = existing
        } else if drilledParentPeriod?.startYear != year {
            drilledParentPeriod = ListeningPeriod.year(year, in: store)
        }
        selectedDayISO = selectDayISO
        store.selectPeriod(monthPeriod)
        render(store.snapshot)
        if let selectDayISO {
            _ = selectDay(selectDayISO)
        }
        saveSessionState()
    }

    /// Clears a selected day first, then steps back from a drilled month or an
    /// Overview year. Escape, the period back button and the calendar all share
    /// this ordered back stack.
    @discardableResult
    private func stepBack() -> Bool {
        if clearSelectedDay() {
            return true
        }
        return stepBackFromDrilledPeriod()
    }

    @objc private func periodBackAction(_ sender: Any?) {
        _ = stepBack()
    }

    /// Returns true when an active drilled period was left.
    @discardableResult
    private func stepBackFromDrilledPeriod() -> Bool {
        if let parent = drilledParentPeriod {
            drilledParentPeriod = nil
            store.selectPeriod(parent)
            render(store.snapshot)
            saveSessionState()
            return true
        } else if drilledFromOverview {
            drilledFromOverview = false
            restoreOverviewContext()
            render(store.snapshot)
            saveSessionState()
            return true
        }
        return false
    }

    private func updateYearCalendar(for s: DashboardSnapshot) {
        guard currentSection == .years, let activePeriod = store.period else {
            yearCalendarView.isHidden = true
            return
        }
        let yearPeriod: ListeningPeriod?
        let activeMonth: Int?
        switch activePeriod.kind {
        case .year:
            yearPeriod = activePeriod
            activeMonth = nil
        case .month:
            yearPeriod = drilledParentPeriod ?? ListeningPeriod.year(activePeriod.startYear, in: store)
            activeMonth = activePeriod.startMonth
        case .era:
            yearPeriod = nil
            activeMonth = nil
        }
        guard let yearPeriod else {
            yearCalendarView.isHidden = true
            return
        }
        let year = yearPeriod.startYear
        let totals = store.dailyTotals(in: yearPeriod.days, artistIndex: store.selectedArtistIndex)
        yearCalendarView.isHidden = false
        yearCalendarView.configure(
            year: year,
            dailyTotals: totals,
            validRange: yearPeriod.days,
            selectedMonth: activeMonth,
            selectedDayISO: selectedDayISO,
            artistName: s.selectedArtist
        )
    }

    /// Injects a validated day archive synchronously (used by synthetic tests & verification).
    func setDayDetailArchiveForTesting(_ archive: DayDetailArchive?) {
        dayDetailLoadGeneration &+= 1
        dayArchiveLoadTask?.cancel()
        dayArchiveLoadTask = nil
        usesSynchronousDayArchive = true
        dayDetailArchive = archive
        isDayArchiveLoading = false
        updateDayDetail(for: store.snapshot)
    }

    /// Makes all section loaders synchronous so headless screenshot captures are deterministic.
    func prepareForScreenshotCapture() {
        sectionPreloadTask?.cancel()
        sectionPreloadTask = nil
        sectionPreloadGeneration &+= 1
        discoveryLoadTask?.cancel()
        discoveryLoadTask = nil
        discoveryLoadGeneration &+= 1
        sectionLoader.cancelDiscoveryLoad()
        discoveryLoadState = .idle
        statisticsPreloadTask?.cancel()
        statisticsPreloadTask = nil
        usesSynchronousDayArchive = true
        usesSynchronousStatisticsCapture = true
        sectionLoader.resetPreloadedStatisticsAndSongs()
        // Rebuild lazily loaded views so they pick up synchronous archives.
        if let stats = statisticsView {
            if let host = statisticsHost,
               let constraints = sectionHostConstraints.removeValue(forKey: ObjectIdentifier(host)) {
                NSLayoutConstraint.deactivate(constraints)
            }
            stats.removeFromSuperview()
            statisticsView = nil
        }
        if let songs = songsView {
            if let host = songsHost,
               let constraints = sectionHostConstraints.removeValue(forKey: ObjectIdentifier(host)) {
                NSLayoutConstraint.deactivate(constraints)
            }
            songs.removeFromSuperview()
            songsView = nil
        }
        if let discovery = discoveryView {
            if let host = discoveryHost,
               let constraints = sectionHostConstraints.removeValue(forKey: ObjectIdentifier(host)) {
                NSLayoutConstraint.deactivate(constraints)
            }
            discovery.removeFromSuperview()
            discoveryView = nil
        }
        for view in discoveryHost?.subviews ?? [] { view.removeFromSuperview() }
        dayDetailArchive = DayDetailArchive.load(beside: store.sourcePath)
        isDayArchiveLoading = false
    }

    /// Loads sibling `days.json` synchronously on demand (used by headless verification captures).
    func loadDayDetailArchiveSynchronouslyIfPresent() {
        dayDetailLoadGeneration &+= 1
        dayArchiveLoadTask?.cancel()
        dayArchiveLoadTask = nil
        usesSynchronousDayArchive = true
        dayDetailArchive = DayDetailArchive.load(beside: store.sourcePath)
        isDayArchiveLoading = false
        updateDayDetail(for: store.snapshot)
    }

    func toggleSidebar(animated: Bool = true) {
        navigation.toggleSidebar(animated: animated)
    }

    // MARK: - Settings integration

    @objc private func appSettingsDidChange(_ notification: Notification) {
        guard let changed = notification.object as? AppSettings, changed === AppSettings.shared else { return }
        if let replay = replayView as? ReplayView {
            replay.reduceMotionOverride = changed.replayReduceMotionOverride
        }
        let range = changed.defaultRange
        guard store.selectedRange != range || store.period != nil else { return }
        if currentSection == .overview || currentSection == .years {
            setRange(range)
        } else {
            store.setRange(range)
            saveSessionState()
        }
    }

    @discardableResult
    private func handleEscape() -> Bool {
        if musicDetailCoordinator.handleBack() {
            return true
        }
        if currentSection != .overview && currentSection != .years {
            navigation.select(.overview)
            return true
        }
        if stepBack() {
            return true
        }
        return clearArtistFilter()
    }

    // MARK: - All-history music detail

    private func makeMusicOrigin() -> MusicOriginState {
        MusicOriginState(
            section: currentSection,
            timeRange: store.selectedRange,
            customDayCount: store.customDayCount,
            artistFilter: store.snapshot.selectedArtist,
            selectedDayISO: selectedDayISO,
            scrollY: Double(scrollView.contentView.bounds.origin.y)
        )
    }

    /// Opens a detail route in the single overlay host above the current
    /// section. The source view's range, filter, day selection and scroll stay
    /// untouched; Back closes the overlay and returns to that same state.
    func openMusicDetail(_ route: MusicRoute, origin: MusicOriginState? = nil) {
        musicDetailCoordinator.open(route, origin: origin)
    }

    func openArtistDetail(_ name: String?) {
        musicDetailCoordinator.openArtist(name)
    }

    func openAlbumDetail(title: String?, artist: String?) {
        musicDetailCoordinator.openAlbum(title: title, artist: artist)
    }

    func openSongDetail(id: String?, title: String?, artist: String?) {
        musicDetailCoordinator.openSong(id: id, title: title, artist: artist)
    }

    /// Closes the detail overlay and returns to the untouched source view.
    func dismissMusicDetail(restoreFocus: Bool = true) {
        musicDetailCoordinator.dismiss(restoreFocus: restoreFocus)
    }

    /// Jumps from a detail page's explicit Songs action to the Songs section,
    /// preserving exact song identity or falling back to a search query once
    /// the explorer has finished loading its archive.
    func openSongs(with action: MusicSongsAction) {
        dismissMusicDetail(restoreFocus: false)
        pendingSongsAction = action
        navigation.select(.songs)
        applyPendingSongsActionIfReady()
    }

    private func applyPendingSongsActionIfReady() {
        guard let action = pendingSongsAction,
              let songs = songsView,
              songs.explorer.archive != nil else { return }
        pendingSongsAction = nil
        songs.select(songID: action.songID, query: action.query)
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

    // MARK: - Error UI

    private func buildErrorUI(message: String) {
        guard let content = window?.contentView else { return }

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

    // MARK: - Editorial Shell Construction

    private func buildDashboardUI() {
        guard let content = window?.contentView else { return }

        navigation.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(navigation)
        (window as? DashboardWindow)?.sidebarNavigation = navigation
        (window as? DashboardWindow)?.dashboardBarChartView = barChartView

        detailContainer.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.backgroundColorProvider = { Theme.canvas }
        detailContainer.clipsToBounds = true
        detailContainer.layer?.masksToBounds = true
        content.addSubview(detailContainer)

        NSLayoutConstraint.activate([
            navigation.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            navigation.topAnchor.constraint(equalTo: content.topAnchor),
            navigation.bottomAnchor.constraint(equalTo: content.bottomAnchor),

            detailContainer.leadingAnchor.constraint(equalTo: navigation.trailingAnchor),
            detailContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            detailContainer.topAnchor.constraint(equalTo: content.topAnchor),
            detailContainer.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        navigation.onPeriod = { [weak self] period in
            guard let self else { return }
            self.drilledParentPeriod = nil
            self.drilledFromOverview = false
            if let period {
                // Entering a period context from Overview (Years / Eras) keeps
                // Overview's own range + artist filter saved for when we return.
                self.captureOverviewContextIfNeeded()
                if self.navigation.currentSection == .eras,
                   let existing = self.erasView,
                   let selectedIndex = existing.selectedIndex,
                   existing.report.eras.indices.contains(selectedIndex),
                   let selectedPeriod = self.makeEraPeriod(for: existing.report.eras[selectedIndex]) {
                    // Revisiting the cached Eras view keeps its selected era.
                    self.store.selectPeriod(selectedPeriod)
                } else {
                    self.store.selectPeriod(period)
                }
            } else {
                self.restoreOverviewContext()
            }
            self.render(self.store.snapshot)
            self.saveSessionState()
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
        navigation.onSidebarCollapsedChanged = { [weak self] _ in
            self?.saveSessionState()
        }

        // Top utility bar for dashboard sections
        buildUtilityBar()
        utilityBar.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.addSubview(utilityBar)

        // Single Overview scroll surface
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .none
        (window as? DashboardWindow)?.dashboardScrollView = scrollView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.addSubview(scrollView)

        NotificationCenter.default.addObserver(
            self, selector: #selector(beginScrolling),
            name: NSScrollView.willStartLiveScrollNotification, object: scrollView
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(endScrolling),
            name: NSScrollView.didEndLiveScrollNotification, object: scrollView
        )

        // Secondary section hosts fill the full detail container (no dashboard utility bar).
        let erasHost = NSView()
        let insightsHost = NSView()
        let replayHost = LayerSurfaceView()
        replayHost.backgroundColorProvider = { InsightPalette.ink }
        let statisticsHost = NSView()
        let songsHost = NSView()
        let discoveryHost = NSView()
        let libraryHost = NSView()
        let artistsHost = NSView()
        let albumsHost = NSView()
        for host in [erasHost, insightsHost, replayHost, statisticsHost, songsHost, discoveryHost, libraryHost, artistsHost, albumsHost] {
            host.translatesAutoresizingMaskIntoConstraints = false
            host.wantsLayer = true
            host.clipsToBounds = true
            host.layer?.masksToBounds = true
            host.isHidden = true
            detailContainer.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
                host.topAnchor.constraint(equalTo: detailContainer.topAnchor),
                host.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor)
            ])
        }
        self.erasHost = erasHost
        self.insightsHost = insightsHost
        self.replayHost = replayHost
        self.statisticsHost = statisticsHost
        self.songsHost = songsHost
        self.discoveryHost = discoveryHost
        self.libraryHost = libraryHost
        self.artistsHost = artistsHost
        self.albumsHost = albumsHost

        let musicDetailHost = NSView()
        musicDetailHost.translatesAutoresizingMaskIntoConstraints = false
        musicDetailHost.wantsLayer = true
        musicDetailHost.isHidden = true
        detailContainer.addSubview(musicDetailHost)
        NSLayoutConstraint.activate([
            musicDetailHost.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            musicDetailHost.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
            musicDetailHost.topAnchor.constraint(equalTo: detailContainer.topAnchor),
            musicDetailHost.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor)
        ])
        musicDetailCoordinator.attach(hostView: musicDetailHost, covers: covers)

        // Overview vertical document flow (borderless, editorial rhythm)
        scrollDocument.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = scrollDocument

        let heroBand = makeHeroBand()
        let chartSection = makeChartSection()
        dayDetailView.isHidden = true
        dayDetailView.covers = covers
        dayDetailView.onClose = { [weak self] in
            self?.clearSelectedDay()
        }
        dayDetailView.onStepDay = { [weak self] delta in
            self?.stepSelectedDay(delta)
        }
        dayDetailView.onToggleArtist = { [weak self] artistIndex in
            self?.toggleArtist(index: artistIndex)
        }
        dayDetailView.onOpenDetail = { [weak self] route in
            self?.openMusicDetail(route)
        }
        let sectionDivider = HairlineView(axis: .horizontal, color: Theme.hairline)
        let breakdownSection = makeBreakdownSection()
        let topographySection = makeTopographySection()

        yearCalendarView.onSelectMonth = { [weak self] year, month in
            self?.drillIntoMonth(year: year, month: month)
        }
        yearCalendarView.onSelectDay = { [weak self] iso, year, month in
            guard let self else { return }
            self.drillIntoMonth(year: year, month: month, selectDayISO: iso)
        }
        yearCalendarView.onEscape = { [weak self] in
            guard let self else { return }
            _ = self.handleEscape()
        }

        let mainStack = NSStackView(views: [
            navigation.previews,
            navigation.insight,
            heroBand,
            chartSection,
            dayDetailView,
            yearCalendarView,
            sectionDivider,
            breakdownSection,
            topographySection
        ])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 20
        mainStack.setCustomSpacing(14, after: navigation.previews)
        mainStack.setCustomSpacing(12, after: navigation.insight)
        mainStack.setCustomSpacing(24, after: heroBand)
        mainStack.setCustomSpacing(14, after: chartSection)
        mainStack.setCustomSpacing(20, after: dayDetailView)
        mainStack.setCustomSpacing(20, after: sectionDivider)
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        scrollDocument.addSubview(mainStack)

        dashboardConstraints = [
            utilityBar.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            utilityBar.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
            utilityBar.topAnchor.constraint(equalTo: detailContainer.topAnchor),
            utilityBar.heightAnchor.constraint(equalToConstant: 48),

            scrollView.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: utilityBar.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor)
        ]
        NSLayoutConstraint.activate(dashboardConstraints)

        NSLayoutConstraint.activate([
            scrollDocument.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            scrollDocument.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            scrollDocument.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            scrollDocument.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            mainStack.topAnchor.constraint(equalTo: scrollDocument.topAnchor, constant: 18),
            mainStack.bottomAnchor.constraint(equalTo: scrollDocument.bottomAnchor, constant: -34),
            mainStack.centerXAnchor.constraint(equalTo: scrollDocument.centerXAnchor),
            mainStack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollDocument.leadingAnchor, constant: 28),
            mainStack.trailingAnchor.constraint(lessThanOrEqualTo: scrollDocument.trailingAnchor, constant: -28),
            mainStack.widthAnchor.constraint(lessThanOrEqualToConstant: 1120),

            navigation.previews.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            navigation.insight.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            heroBand.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            chartSection.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            dayDetailView.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            yearCalendarView.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            sectionDivider.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            breakdownSection.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            topographySection.widthAnchor.constraint(equalTo: mainStack.widthAnchor)
        ])

        barChartView.onSelectBucket = { [weak self] index in
            guard let self else { return }
            let s = self.store.snapshot
            guard let index, s.chartBuckets.indices.contains(index) else {
                self.selectedDayISO = nil
                self.updateDayDetail(for: s)
                self.updateResetControlState()
                return
            }
            let bucket = s.chartBuckets[index]
            switch s.chartGranularity {
            case .day:
                self.selectedDayISO = bucket.key
                self.updateDayDetail(for: s)
                self.updateYearCalendar(for: s)
                self.updateResetControlState()
            case .month:
                if let start = CivilDate.parseISO(bucket.isoStart) {
                    self.drillIntoMonth(year: start.year, month: start.month)
                }
            case .year:
                if let start = CivilDate.parseISO(bucket.isoStart) {
                    self.drillIntoYear(start.year)
                }
            }
        }

        let fillWidth = mainStack.widthAnchor.constraint(equalTo: scrollDocument.widthAnchor, constant: -56)
        fillWidth.priority = .defaultHigh
        fillWidth.isActive = true

        donutChartView.onHoverGenreChanged = { [weak self] key in
            guard let self else { return }
            for row in self.genreRowViews {
                row.setHighlighted(key != nil && row.genreKey == key)
            }
        }
    }

    private func buildUtilityBar() {
        utilityBar.backgroundColorProvider = { Theme.canvas }

        spanLabel.font = FontSupport.system(size: 12.5, weight: .medium)
        spanLabel.textColor = Theme.textSecondary
        spanLabel.lineBreakMode = .byTruncatingTail
        spanLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        subtitleTail.font = FontSupport.system(size: 12, weight: .regular)
        subtitleTail.textColor = Theme.textTertiary
        subtitleTail.lineBreakMode = .byTruncatingTail
        subtitleTail.setContentCompressionResistancePriority(.init(48), for: .horizontal)

        filterChip.target = self
        filterChip.action = #selector(clearArtistAction(_:))
        filterChip.isHidden = true
        filterChip.widthAnchor.constraint(lessThanOrEqualToConstant: 190).isActive = true
        filterChip.setContentCompressionResistancePriority(.init(49), for: .horizontal)
        filterChip.cell?.lineBreakMode = .byTruncatingTail

        let leftStack = NSStackView(views: [spanLabel, subtitleTail, filterChip])
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 8
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        rangeControl.target = self
        rangeControl.action = #selector(rangeSegmentChanged(_:))
        rangeControl.selectedSegment = 1
        rangeControl.setAccessibilityLabel("Time range")
        rangeControl.setAccessibilityHelp("Select a preset range with ⌘1–⌘4, or choose a custom number of days.")
        rangeControl.toolTip = "Time range (⌘1–⌘4) · Custom days"
        rangeControl.translatesAutoresizingMaskIntoConstraints = false
        rangeControl.heightAnchor.constraint(equalToConstant: UtilityRangeControl.controlHeight).isActive = true

        resetButton.target = self
        resetButton.action = #selector(resetAction(_:))
        resetButton.setAccessibilityLabel("Reset view")
        resetButton.toolTip = "Reset to 30 days and all artists (⌘0)"
        resetButton.translatesAutoresizingMaskIntoConstraints = false

        let rangeStack = NSStackView(views: [rangeControl, resetButton])
        rangeStack.orientation = .horizontal
        rangeStack.alignment = .centerY
        rangeStack.spacing = 4
        rangeStack.translatesAutoresizingMaskIntoConstraints = false

        rangeControlGroup.translatesAutoresizingMaskIntoConstraints = false
        rangeControlGroup.addSubview(rangeStack)
        NSLayoutConstraint.activate([
            rangeStack.leadingAnchor.constraint(equalTo: rangeControlGroup.leadingAnchor, constant: 4),
            rangeStack.trailingAnchor.constraint(equalTo: rangeControlGroup.trailingAnchor, constant: -4),
            rangeStack.centerYAnchor.constraint(equalTo: rangeControlGroup.centerYAnchor),
            rangeStack.topAnchor.constraint(greaterThanOrEqualTo: rangeControlGroup.topAnchor, constant: 2),
            rangeStack.bottomAnchor.constraint(lessThanOrEqualTo: rangeControlGroup.bottomAnchor, constant: -2),
            rangeControlGroup.heightAnchor.constraint(equalToConstant: 32)
        ])

        let artistField = navigation.artist
        artistField.controlSize = .small
        artistField.font = FontSupport.system(size: 11.5, weight: .regular)
        artistField.delegate = self
        artistField.translatesAutoresizingMaskIntoConstraints = false
        artistField.widthAnchor.constraint(equalToConstant: 170).isActive = true
        artistField.heightAnchor.constraint(equalToConstant: 30).isActive = true
        artistField.toolTip = "Find artist in this period (⌘F)"
        artistField.setAccessibilityHelp("Type to find an artist. Return selects a match, Escape clears the filter. (⌘F)")
        navigation.onClearArtist = { [weak self] in
            _ = self?.clearArtistFilter()
        }

        let rightStack = NSStackView(views: [artistField, rangeControlGroup])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 10
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        let bottomLine = HairlineView(axis: .horizontal, color: Theme.hairline)

        utilityBar.addSubview(leftStack)
        utilityBar.addSubview(rightStack)
        utilityBar.addSubview(bottomLine)

        NSLayoutConstraint.activate([
            leftStack.leadingAnchor.constraint(equalTo: utilityBar.leadingAnchor, constant: 28),
            leftStack.centerYAnchor.constraint(equalTo: utilityBar.centerYAnchor),
            leftStack.trailingAnchor.constraint(lessThanOrEqualTo: rightStack.leadingAnchor, constant: -12),

            rightStack.trailingAnchor.constraint(equalTo: utilityBar.trailingAnchor, constant: -28),
            rightStack.centerYAnchor.constraint(equalTo: utilityBar.centerYAnchor),

            bottomLine.leadingAnchor.constraint(equalTo: utilityBar.leadingAnchor),
            bottomLine.trailingAnchor.constraint(equalTo: utilityBar.trailingAnchor),
            bottomLine.bottomAnchor.constraint(equalTo: utilityBar.bottomAnchor)
        ])
    }

    private func makeHeroBand() -> NSView {
        let band = HeroBandView(
            heroTotal: heroTotal,
            metricArtists: metricArtists,
            metricAverage: metricAverage,
            metricPeak: metricPeak
        )
        heroBandView = band
        return band
    }

    private func makeChartSection() -> NSView {
        let section = NSView()

        chartTitleLabel.font = FontSupport.system(size: 14, weight: .semibold)
        chartTitleLabel.textColor = Theme.textPrimary
        chartTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        chartSubtitleLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        chartSubtitleLabel.textColor = Theme.textTertiary
        chartSubtitleLabel.lineBreakMode = .byTruncatingTail
        chartSubtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        periodBackButton.activeStyle = false
        periodBackButton.target = self
        periodBackButton.action = #selector(periodBackAction(_:))
        periodBackButton.setAccessibilityLabel("Back to all years")
        periodBackButton.isHidden = true

        let titleRow = NSStackView(views: [periodBackButton, chartTitleLabel, chartSubtitleLabel])
        titleRow.orientation = .horizontal
        titleRow.alignment = .firstBaseline
        titleRow.spacing = 10

        avgLegendLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .medium)
        avgLegendLabel.textColor = Theme.textTertiary
        avgLegendLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let avgLegend = NSStackView(views: [LegendSwatchView(style: .dashedLine), avgLegendLabel])
        avgLegend.orientation = .horizontal
        avgLegend.alignment = .centerY
        avgLegend.spacing = 6

        let headerRow = NSView()
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        avgLegend.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(titleRow)
        headerRow.addSubview(avgLegend)

        NSLayoutConstraint.activate([
            titleRow.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            titleRow.topAnchor.constraint(equalTo: headerRow.topAnchor),
            titleRow.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),

            avgLegend.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            avgLegend.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            avgLegend.leadingAnchor.constraint(greaterThanOrEqualTo: titleRow.trailingAnchor, constant: 12)
        ])

        barChartView.translatesAutoresizingMaskIntoConstraints = false
        barChartView.heightAnchor.constraint(equalToConstant: 214).isActive = true

        headerRow.translatesAutoresizingMaskIntoConstraints = false
        section.addSubview(headerRow)
        section.addSubview(barChartView)

        NSLayoutConstraint.activate([
            headerRow.leadingAnchor.constraint(equalTo: section.leadingAnchor),
            headerRow.trailingAnchor.constraint(equalTo: section.trailingAnchor),
            headerRow.topAnchor.constraint(equalTo: section.topAnchor),

            barChartView.leadingAnchor.constraint(equalTo: section.leadingAnchor, constant: -6),
            barChartView.trailingAnchor.constraint(equalTo: section.trailingAnchor, constant: 4),
            barChartView.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 10),
            barChartView.bottomAnchor.constraint(equalTo: section.bottomAnchor)
        ])

        return section
    }

    private func makeBreakdownSection() -> NSView {
        let artistsColumn = makeRankedArtistsColumn()
        let genreColumn = makeGenreColumn()
        let verticalRule = HairlineView(axis: .vertical, color: Theme.hairline)

        let split = NSView()
        artistsColumn.translatesAutoresizingMaskIntoConstraints = false
        genreColumn.translatesAutoresizingMaskIntoConstraints = false
        split.addSubview(artistsColumn)
        split.addSubview(verticalRule)
        split.addSubview(genreColumn)

        NSLayoutConstraint.activate([
            artistsColumn.leadingAnchor.constraint(equalTo: split.leadingAnchor),
            artistsColumn.topAnchor.constraint(equalTo: split.topAnchor),
            artistsColumn.bottomAnchor.constraint(lessThanOrEqualTo: split.bottomAnchor),

            verticalRule.leadingAnchor.constraint(equalTo: artistsColumn.trailingAnchor, constant: 24),
            verticalRule.topAnchor.constraint(equalTo: split.topAnchor, constant: 4),
            verticalRule.bottomAnchor.constraint(equalTo: split.bottomAnchor, constant: -4),

            genreColumn.leadingAnchor.constraint(equalTo: verticalRule.trailingAnchor, constant: 24),
            genreColumn.trailingAnchor.constraint(equalTo: split.trailingAnchor),
            genreColumn.topAnchor.constraint(equalTo: split.topAnchor),
            genreColumn.bottomAnchor.constraint(lessThanOrEqualTo: split.bottomAnchor),

            genreColumn.widthAnchor.constraint(greaterThanOrEqualToConstant: 248),
            genreColumn.widthAnchor.constraint(lessThanOrEqualToConstant: 330),
            genreColumn.widthAnchor.constraint(equalTo: artistsColumn.widthAnchor, multiplier: 0.56).withPriority(.defaultLow)
        ])

        return split
    }

    private func makeRankedArtistsColumn() -> NSView {
        let container = NSView()

        let title = NSTextField(labelWithString: "Top artists")
        title.font = FontSupport.system(size: 14, weight: .semibold)
        title.textColor = Theme.textPrimary
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.required, for: .horizontal)
        title.setContentHuggingPriority(.required, for: .horizontal)

        artistsSubtitleLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        artistsSubtitleLabel.textColor = Theme.textTertiary
        artistsSubtitleLabel.lineBreakMode = .byTruncatingTail
        artistsSubtitleLabel.maximumNumberOfLines = 1
        artistsSubtitleLabel.setContentCompressionResistancePriority(.init(100), for: .horizontal)
        artistsSubtitleLabel.setContentHuggingPriority(.init(100), for: .horizontal)

        let titleStack = NSStackView(views: [title, artistsSubtitleLabel])
        titleStack.orientation = .horizontal
        titleStack.alignment = .firstBaseline
        titleStack.spacing = 8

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
        artistsListStack.spacing = 0
        artistsListStack.translatesAutoresizingMaskIntoConstraints = false

        unassignedNoteLabel.font = FontSupport.system(size: 10.5, weight: .regular)
        unassignedNoteLabel.textColor = Theme.textTertiary
        unassignedNoteLabel.lineBreakMode = .byWordWrapping
        unassignedNoteLabel.maximumNumberOfLines = 0
        unassignedNoteLabel.setContentCompressionResistancePriority(.init(48), for: .horizontal)

        let unassignedDivider = HairlineView(axis: .horizontal, color: Theme.borderSubtle)
        unassignedSection.orientation = .vertical
        unassignedSection.alignment = .width
        unassignedSection.spacing = 4
        unassignedSection.translatesAutoresizingMaskIntoConstraints = false
        unassignedSection.addArrangedSubview(unassignedDivider)
        unassignedSection.addArrangedSubview(unassignedRow)
        unassignedSection.addArrangedSubview(unassignedNoteLabel)
        unassignedSection.isHidden = true

        let bodyStack = NSStackView(views: [artistsListStack, unassignedSection])
        bodyStack.orientation = .vertical
        bodyStack.alignment = .width
        bodyStack.spacing = 10
        bodyStack.translatesAutoresizingMaskIntoConstraints = false

        header.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(header)
        container.addSubview(bodyStack)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            header.topAnchor.constraint(equalTo: container.topAnchor),

            bodyStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: -6),
            bodyStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: 6),
            bodyStack.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
            bodyStack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor)
        ])

        return container
    }

    private func makeGenreColumn() -> NSView {
        let container = NSView()

        let title = NSTextField(labelWithString: "Genres")
        title.font = FontSupport.system(size: 14, weight: .semibold)
        title.textColor = Theme.textPrimary
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        genreSubtitleLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        genreSubtitleLabel.textColor = Theme.textTertiary
        genreSubtitleLabel.lineBreakMode = .byTruncatingTail
        genreSubtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleStack = NSStackView(views: [title, genreSubtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 2
        titleStack.translatesAutoresizingMaskIntoConstraints = false

        donutChartView.translatesAutoresizingMaskIntoConstraints = false
        donutChartView.heightAnchor.constraint(equalToConstant: 158).isActive = true

        genreRowsStack.orientation = .vertical
        genreRowsStack.alignment = .width
        genreRowsStack.spacing = 2
        genreRowsStack.translatesAutoresizingMaskIntoConstraints = false

        genreNoteBox.backgroundColorProvider = {
            Theme.surfaceSubtle.withAlphaComponent(0.75)
        }
        genreNoteBox.cornerRadius = 8
        genreNoteBox.isHidden = true
        genreNoteBox.translatesAutoresizingMaskIntoConstraints = false

        genreNoteLabel.font = FontSupport.system(size: 11, weight: .regular)
        genreNoteLabel.textColor = Theme.textSecondary
        genreNoteLabel.translatesAutoresizingMaskIntoConstraints = false
        genreNoteBox.addSubview(genreNoteLabel)

        container.addSubview(titleStack)
        container.addSubview(donutChartView)
        container.addSubview(genreRowsStack)
        container.addSubview(genreNoteBox)

        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            titleStack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            titleStack.topAnchor.constraint(equalTo: container.topAnchor),

            donutChartView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            donutChartView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            donutChartView.topAnchor.constraint(equalTo: titleStack.bottomAnchor, constant: 8),

            genreRowsStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: -6),
            genreRowsStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: 6),
            genreRowsStack.topAnchor.constraint(equalTo: donutChartView.bottomAnchor, constant: 10),

            genreNoteBox.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            genreNoteBox.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            genreNoteBox.topAnchor.constraint(equalTo: genreRowsStack.bottomAnchor, constant: 10),
            genreNoteBox.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor),

            genreNoteLabel.leadingAnchor.constraint(equalTo: genreNoteBox.leadingAnchor, constant: 10),
            genreNoteLabel.trailingAnchor.constraint(equalTo: genreNoteBox.trailingAnchor, constant: -10),
            genreNoteLabel.topAnchor.constraint(equalTo: genreNoteBox.topAnchor, constant: 8),
            genreNoteLabel.bottomAnchor.constraint(equalTo: genreNoteBox.bottomAnchor, constant: -8),

            genreRowsStack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor)
        ])

        return container
    }

    private func makeTopographySection() -> NSView {
        topographyView.translatesAutoresizingMaskIntoConstraints = false
        weeklyRhythmView.translatesAutoresizingMaskIntoConstraints = false
        environmentView.translatesAutoresizingMaskIntoConstraints = false

        let row = NSStackView(views: [weeklyRhythmView, environmentView])
        row.orientation = .horizontal
        row.alignment = .top
        row.distribution = .fillEqually
        row.spacing = 20
        row.translatesAutoresizingMaskIntoConstraints = false

        topographySection.orientation = .vertical
        topographySection.alignment = .leading
        topographySection.spacing = 20
        topographySection.addArrangedSubview(topographyView)
        topographySection.addArrangedSubview(row)
        topographySection.isHidden = true
        topographySection.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            topographyView.widthAnchor.constraint(equalTo: topographySection.widthAnchor),
            row.widthAnchor.constraint(equalTo: topographySection.widthAnchor)
        ])

        return topographySection
    }

    // MARK: - Sections

    private func startTopographyLoad() {
        topographyLoadTask?.cancel()
        let path = store.sourcePath
        topographyLoadTask = Task.detached(priority: .utility) { [weak self] in
            let archive = TopographyArchive.load(beside: path)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.applyTopography(archive)
            }
        }
    }

    private func applyTopography(_ archive: TopographyArchive?) {
        guard let archive, archive.totalMs > 0 else {
            topographySection.isHidden = true
            return
        }
        topographyView.configure(archive: archive)
        weeklyRhythmView.configure(archive: archive)
        environmentView.configure(archive: archive)
        topographySection.isHidden = false
    }

    private func startArtworkCatalogLoad() {
        artworkCatalogTask?.cancel()
        let path = store.sourcePath
        artworkCatalogTask = Task { [weak self] in
            let catalog = await ArtworkCatalogIndex.load(beside: path)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.artworkCatalog = catalog
                if catalog != nil {
                    self.render(self.store.snapshot)
                }
            }
        }
    }

    private func startBackgroundPreloads() {
        guard let sourcePath = store.sourcePath,
              URL(fileURLWithPath: sourcePath).lastPathComponent == "dashboard.json" else {
            return
        }
        // Idle-time preload of the remaining sibling handoffs once the first
        // frame has settled; cancelled automatically if the window goes away.
        sectionPreloadTask?.cancel()
        sectionPreloadGeneration &+= 1
        let preloadGeneration = sectionPreloadGeneration
        let loader = sectionLoader
        let expectedTotal = store.computeTotalMilliseconds(for: .allTime)
        sectionPreloadTask = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            let eras = ListeningErasReport.load(beside: sourcePath, expectedRecordedMilliseconds: expectedTotal)
            guard !Task.isCancelled else { return }
            let replay = ReplayArchive.load(beside: sourcePath)
            guard !Task.isCancelled else { return }
            let insights = replay?.insights(beside: sourcePath) ?? []
            guard !Task.isCancelled else { return }
            let shouldLoadDiscovery = await MainActor.run {
                guard let self, self.sectionPreloadGeneration == preloadGeneration,
                      !self.usesSynchronousStatisticsCapture else { return false }
                self.sectionLoader.recordPreloaded(eras: eras, replay: replay, insights: insights)
                return true
            }
            guard shouldLoadDiscovery, !Task.isCancelled else { return }
            _ = await loader.loadDiscoveryArchive(sourcePath: sourcePath)
        }

        // Preload Statistics and Song Explorer archives off main actor so opening
        // Statistics stays instant and never blocks UI clicks on JSON decode/sort.
        // Day detail stays lazy and loads through DayDetailView + DayDetailLoadCache
        // only when a bar is clicked; no eager days.json decode blocks startup.
        statisticsPreloadTask = Task { [weak self] in
            async let statsTask = StatisticsArchive.loadPrepared(beside: sourcePath)
            async let songsTask = SongsArchive.loadPrepared(beside: sourcePath)
            let stats = await statsTask
            let songsResult = await songsTask
            guard !Task.isCancelled else { return }
            let songsData: SongExplorerPreparedData?
            if case .loaded(let prepared) = songsResult {
                songsData = prepared
            } else {
                songsData = nil
            }
            await MainActor.run {
                guard let self else { return }
                self.sectionLoader.recordPreloadedStatistics(stats, songsData: songsData)
                if let existingSongs = self.songsView, let songsData, existingSongs.explorer.archive == nil {
                    existingSongs.explorer.applyPrepared(songsData)
                }
                self.prefetchTopArtwork(stats: stats, songsData: songsData)
            }
        }
    }

    private func prefetchTopArtwork(stats: StatisticsArchive?, songsData: SongExplorerPreparedData?) {
        guard let covers, covers.canFetchRemotely, let songs = songsData?.archive.songs, !songs.isEmpty else {
            return
        }
        var catalogIDs: [String] = []
        var seen = Set<String>()
        func addID(_ raw: String?) {
            guard let id = AppleArtworkFetcher.validatedCatalogID(raw), seen.insert(id).inserted else { return }
            catalogIDs.append(id)
        }

        // Top 10 songs by all-time plays
        for song in songs.sorted(by: { $0.totalPlays > $1.totalPlays }).prefix(10) {
            addID(song.id)
        }

        // Top 5 artists' top songs (from Statistics "all" period, falling back to Songs totals)
        if let allPeriod = stats?.periods.first(where: { $0.key == "all" }) ?? stats?.periods.first {
            for artist in allPeriod.artists.prefix(5) {
                let target = artist.name.lowercased()
                if let match = songs
                    .filter({ ($0.displayArtist ?? "").lowercased() == target })
                    .max(by: { $0.totalPlays < $1.totalPlays }) {
                    addID(match.id)
                }
            }
        }
        // Also warm top 5 songs by total listening time (covers albums heavily played)
        for song in songs.sorted(by: { $0.totalMilliseconds > $1.totalMilliseconds }).prefix(5) {
            addID(song.id)
        }

        guard !catalogIDs.isEmpty else { return }
        let idsToFetch = catalogIDs
        Task.detached(priority: .utility) { [weak covers] in
            guard let covers else { return }
            for id in idsToFetch {
                guard !Task.isCancelled else { return }
                _ = await covers.fetchRemoteImage(catalogID: id)
            }
        }
    }

    private func show(section: HistorySection) {
        let previousSection = currentSection
        let sectionChanged = previousSection != section
        if section != .songs { pendingSongsAction = nil }
        if musicDetailCoordinator.isVisible {
            musicDetailCoordinator.dismiss(restoreFocus: false)
        }
        captureOverviewContextIfNeeded()
        currentSection = section
        if previousSection == .statistics && section != .statistics {
            statisticsView?.cancelPendingLoads()
        }
        if previousSection == .songs && section != .songs {
            songsView?.cancelPendingLoads()
        }
        if (section != .overview && section != .years), let window {
            window.makeFirstResponder(nil)
        }
        let showDashboard = (section == .overview || section == .years)
        // Settle every host before changing visibility so old animations never
        // keep running against hidden views or leave alpha below 1.
        for host in [scrollView, erasHost, insightsHost, replayHost, statisticsHost, songsHost, discoveryHost, libraryHost, artistsHost, albumsHost] {
            Motion.settle(host)
        }
        setDashboardVisible(showDashboard)
        setHost(erasHost, visible: section == .eras)
        setHost(insightsHost, visible: section == .insights)
        setHost(replayHost, visible: section == .replay)
        setHost(statisticsHost, visible: section == .statistics)
        setHost(songsHost, visible: section == .songs)
        setHost(discoveryHost, visible: section == .discovery)
        setHost(libraryHost, visible: section == .library)
        setHost(artistsHost, visible: section == .artists)
        setHost(albumsHost, visible: section == .albums)

        switch section {
        case .overview, .years:
            if sectionChanged { reveal(scrollView) } else { Motion.settle(scrollView) }
        case .eras:
            loadErasView()
            if sectionChanged { reveal(erasHost) } else { Motion.settle(erasHost) }
            if let timeline = erasView?.timeline {
                window?.makeFirstResponder(timeline)
            }
        case .insights:
            loadInsightsView()
            if sectionChanged { reveal(insightsHost) } else { Motion.settle(insightsHost) }
        case .replay:
            loadReplayView()
            if sectionChanged { reveal(replayHost) } else { Motion.settle(replayHost) }
            if let replay = replayView as? ReplayView {
                window?.makeFirstResponder(replay)
            }
        case .statistics:
            loadStatisticsView()
            if sectionChanged { reveal(statisticsHost) } else { Motion.settle(statisticsHost) }
        case .songs:
            loadSongsView()
            if sectionChanged { reveal(songsHost) } else { Motion.settle(songsHost) }
        case .discovery:
            loadDiscoveryView()
            if sectionChanged { reveal(discoveryHost) } else { Motion.settle(discoveryHost) }
        case .library:
            loadLibraryView()
            if sectionChanged { reveal(libraryHost) } else { Motion.settle(libraryHost) }
        case .artists:
            loadArtistsView()
            if sectionChanged { reveal(artistsHost) } else { Motion.settle(artistsHost) }
        case .albums:
            loadAlbumsView()
            if sectionChanged { reveal(albumsHost) } else { Motion.settle(albumsHost) }
        }
        if sectionChanged {
            saveSessionState()
        }
    }

    private func reveal(_ view: NSView?) {
        guard let view else { return }
        Motion.settle(view)
        Motion.pulse(
            view,
            from: Motion.softFadeFrom,
            duration: Motion.quick,
            curve: .enter,
            reduceMotion: AppSettings.shared.shouldReduceMotion()
        )
    }

    private func pin(_ child: NSView, to host: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(child)
        let constraints = [
            child.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            child.topAnchor.constraint(equalTo: host.topAnchor),
            child.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ]
        sectionHostConstraints[ObjectIdentifier(host)] = constraints
        if !host.isHidden {
            NSLayoutConstraint.activate(constraints)
        }
    }

    private func setDashboardVisible(_ visible: Bool) {
        utilityBar.isHidden = !visible
        scrollView.isHidden = !visible
        guard !dashboardConstraints.isEmpty else { return }
        let active = dashboardConstraints.contains { $0.isActive }
        if visible && !active {
            NSLayoutConstraint.activate(dashboardConstraints)
        } else if !visible && active {
            NSLayoutConstraint.deactivate(dashboardConstraints)
        }
    }

    /// Hidden section hosts must not contribute their child view's minimum
    /// width to the window. Only the active section's pin constraints stay
    /// active; cached hidden views keep their state without participating in
    /// layout until revisited.
    private func setHost(_ host: NSView?, visible: Bool) {
        guard let host else { return }
        host.isHidden = !visible
        let constraints = sectionHostConstraints[ObjectIdentifier(host)] ?? []
        guard !constraints.isEmpty else { return }
        let active = constraints.contains { $0.isActive }
        if visible && !active {
            NSLayoutConstraint.activate(constraints)
        } else if !visible && active {
            NSLayoutConstraint.deactivate(constraints)
        }
    }

    private func makeEraPeriod(for era: ListeningErasReport.Era) -> ListeningPeriod? {
        let lo = max(store.allTimeStartDayNumber, era.start.dayNumber)
        let hi = min(store.endDayNumber, era.end.dayNumber)
        guard lo <= hi else { return nil }
        return ListeningPeriod(
            kind: .era,
            title: era.title,
            days: lo...hi,
            note: era.confidenceTitle
        )
    }

    private func loadErasView() {
        guard let host = erasHost else { return }
        if let existing = erasView, existing.superview === host { return }
        for view in host.subviews { view.removeFromSuperview() }
        let expected = store.computeTotalMilliseconds(for: .allTime)
        let cachedErasReport = sectionLoader.erasReport(
            sourcePath: store.sourcePath,
            expectedRecordedMilliseconds: expected
        )
        let report = cachedErasReport ?? ListeningErasReport(
            eras: [], gaps: [], suppressedBlocks: [],
            observedWeeks: nil, supportedWeeks: nil, unsupportedWeeks: nil
        )
        let view = ListeningErasView(
            report: report,
            siblingUnreadable: cachedErasReport == nil && HandoffContract.siblingExists("eras.json", beside: store.sourcePath)
        )
        view.onSelectEra = { [weak self] era in
            guard let self, let period = self.makeEraPeriod(for: era) else { return }
            self.store.selectPeriod(period)
            self.render(self.store.snapshot)
        }
        pin(view, to: host)
        erasView = view
    }

    private func replaySources() -> (ReplayArchive?, [ListeningInsight]) {
        sectionLoader.replaySources(sourcePath: store.sourcePath)
    }

    private func loadInsightsView() {
        guard let host = insightsHost else { return }
        // Reuse the cached InsightsView so its selected period survives section switches.
        if let existing = insightsView, existing.superview === host { return }
        for view in host.subviews { view.removeFromSuperview() }
        let (archive, insights) = replaySources()
        let view = InsightsView(archive: archive, insights: insights, sourcePath: store.sourcePath)
        view.onOpenReplay = { [weak self] key in
            self?.openReplay(period: key)
        }
        pin(view, to: host)
        insightsView = view
    }

    private func loadReplayView() {
        guard let host = replayHost else { return }
        let requested = pendingReplayPeriod
        pendingReplayPeriod = nil

        // Reuse the cached Replay deck so its period/chapter state survives section
        // switches. An explicit period request (from an insight card) still jumps
        // to that period on the cached instance.
        if let existing = replayView as? ReplayView, existing.superview === host {
            let initial = requested.flatMap { key in
                existing.archive.periods.contains(where: { $0.key == key }) ? key : nil
            }
            if let initial {
                existing.selectPeriod(initial, animated: false)
            }
            activeReplayInitialPeriod = initial
            existing.needsLayout = true
            existing.layoutSubtreeIfNeeded()
            return
        }

        for view in host.subviews { view.removeFromSuperview() }
        replayView = nil
        activeReplayInitialPeriod = nil
        let (archive, insights) = replaySources()
        guard let archive else {
            let unreadable = HandoffContract.siblingExists("replay.json", beside: store.sourcePath)
            let missing = InsightMissingStateView(
                title: unreadable ? "Replay archive could not be read" : "Replay archive not found",
                message: unreadable
                    ? "replay.json beside dashboard.json could not be read as schema version 1. Rebuild the archive from the repository root:"
                    : "Build the historical Replay archive beside dashboard.json. Run this from the repository root:",
                symbolName: "play.circle",
                style: .ink
            )
            pin(missing, to: host)
            return
        }
        let initial = requested.flatMap { key in
            archive.periods.contains(where: { $0.key == key }) ? key : nil
        }
        let view = ReplayView(archive: archive, insights: insights, initialPeriod: initial, sourcePath: store.sourcePath)
        view.reduceMotionOverride = AppSettings.shared.replayReduceMotionOverride
        pin(view, to: host)
        replayView = view
        activeReplayInitialPeriod = initial
    }

    private func loadStatisticsView() {
        guard let host = statisticsHost else { return }
        // Reuse cached StatisticsView to eliminate repeat JSON decoding, sorting,
        // and view recreation when switching back to Statistics.
        if let existing = statisticsView, existing.superview === host { return }
        for view in host.subviews { view.removeFromSuperview() }
        let archive = sectionLoader.statisticsArchive(sourcePath: store.sourcePath)
        let view = StatisticsView(archive: archive, sourcePath: store.sourcePath)
        view.onOpenDetail = { [weak self] route in
            self?.openMusicDetail(route)
        }
        pin(view, to: host)
        statisticsView = view
    }

    private func loadSongsView() {
        guard let host = songsHost else { return }
        // Reuse the cached Songs destination so search, sort, and selected song
        // survive section switches without rebuilding.
        if let existing = songsView, existing.superview === host {
            existing.explorer.onArchiveUpdated = { [weak self] archive in
                guard archive != nil else { return }
                self?.applyPendingSongsActionIfReady()
            }
            if existing.explorer.archive == nil {
                if let songsData = sectionLoader.preloadedSongsData {
                    existing.explorer.applyPrepared(songsData)
                } else if !usesSynchronousStatisticsCapture {
                    existing.explorer.startAsyncLoad()
                }
            }
            applyPendingSongsActionIfReady()
            return
        }
        for view in host.subviews { view.removeFromSuperview() }
        let view: SongsView
        if usesSynchronousStatisticsCapture {
            view = SongsView(archive: SongsArchive.load(beside: store.sourcePath), sourcePath: store.sourcePath)
        } else {
            view = SongsView(
                prepared: sectionLoader.preloadedSongsData,
                sourcePath: store.sourcePath,
                loadAsync: sectionLoader.preloadedSongsData == nil
            )
        }
        view.explorer.onArchiveUpdated = { [weak self] archive in
            guard archive != nil else { return }
            self?.applyPendingSongsActionIfReady()
        }
        view.onOpenSongDetail = { [weak self] route, origin in
            self?.openMusicDetail(route, origin: origin)
        }
        pin(view, to: host)
        songsView = view
        applyPendingSongsActionIfReady()
    }

    private func loadDiscoveryView() {
        guard let host = discoveryHost else { return }
        // Reuse the cached DiscoveryView so search query, grouping expansion and
        // selected seed survive section switches without rebuilding.
        if let existing = discoveryView, existing.superview === host { return }
        let sourcePath = store.sourcePath
        if !usesSynchronousStatisticsCapture, sourcePath != nil,
           !sectionLoader.hasLoadedDiscovery(sourcePath: sourcePath) {
            guard discoveryLoadTask == nil else { return }
            discoveryLoadState = .loading
            showDiscoveryLoadingState(in: host)
            discoveryLoadGeneration &+= 1
            let generation = discoveryLoadGeneration
            discoveryLoadTask = Task { [weak self, loader = sectionLoader] in
                let archive = await loader.loadDiscoveryArchive(sourcePath: sourcePath)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.discoveryLoadGeneration == generation else { return }
                    self.discoveryLoadTask = nil
                    guard !self.usesSynchronousStatisticsCapture,
                          self.store.sourcePath == sourcePath else { return }
                    self.discoveryLoadState = archive == nil ? .unavailable : .loaded
                    guard self.currentSection == .discovery else { return }
                    self.loadDiscoveryView()
                }
            }
            return
        }
        discoveryLoadTask?.cancel()
        discoveryLoadTask = nil
        discoveryLoadGeneration &+= 1
        for view in host.subviews { view.removeFromSuperview() }
        let cachedDiscoveryArchive: DiscoveryArchive?
        if sourcePath == nil {
            cachedDiscoveryArchive = nil
        } else if usesSynchronousStatisticsCapture {
            cachedDiscoveryArchive = sectionLoader.synchronousDiscoveryArchive(sourcePath: sourcePath)
        } else {
            cachedDiscoveryArchive = sectionLoader.cachedDiscoveryArchive(sourcePath: sourcePath)
        }
        discoveryLoadState = cachedDiscoveryArchive == nil ? .unavailable : .loaded
        let view: DiscoveryView
        if usesSynchronousStatisticsCapture {
            view = DiscoveryView(
                snapshotPath: sourcePath,
                preloadedArchive: cachedDiscoveryArchive,
                hasPreloadedArchive: true,
                preloadedSongs: SongsArchive.load(beside: sourcePath),
                hasPreloadedSongs: true
            )
        } else {
            view = DiscoveryView(
                snapshotPath: sourcePath,
                preloadedArchive: cachedDiscoveryArchive,
                hasPreloadedArchive: true,
                preloadedSongs: sectionLoader.preloadedSongsData?.archive,
                hasPreloadedSongs: sectionLoader.preloadedSongsData != nil
            )
        }
        view.onOpenDetail = { [weak self] route in
            self?.openMusicDetail(route)
        }
        pin(view, to: host)
        discoveryView = view
    }

    private func showDiscoveryLoadingState(in host: NSView) {
        for view in host.subviews { view.removeFromSuperview() }
        let label = NSTextField(labelWithString: "Loading Discovery…")
        label.font = FontSupport.system(size: 13, weight: .medium)
        label.textColor = Theme.textSecondary
        label.setAccessibilityLabel("Loading Discovery")
        label.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: host.centerYAnchor)
        ])
    }

    private func loadLibraryView() {
        guard let host = libraryHost else { return }
        // Reuse the cached Library view (including an honest missing state) on re-entry.
        if let existing = libraryView, existing.superview === host {
            return
        }
        for view in host.subviews { view.removeFromSuperview() }
        let view = LibraryInsightsView(snapshotPath: store.sourcePath)
        view.onOpenArtistDetail = { [weak self] name in
            self?.openArtistDetail(name)
        }
        pin(view, to: host)
        libraryView = view
    }

    private func loadArtistsView() {
        guard let host = artistsHost else { return }
        if let existing = artistsView, existing.superview === host { return }
        artistsLoadTask?.cancel()
        artistsLoadGeneration &+= 1
        let generation = artistsLoadGeneration
        for view in host.subviews { view.removeFromSuperview() }
        let view = ArtistsBrowseView()
        view.covers = covers
        view.onOpenArtist = { [weak self] route in
            self?.musicDetailCoordinator.open(route)
        }
        pin(view, to: host)
        artistsView = view
        let store = self.store
        let path = store.sourcePath
        artistsLoadTask = Task { [weak self, weak view] in
            let result = await MusicDetailIndexCache.shared.load(store: store, beside: path)
            guard !Task.isCancelled else { return }
            guard case .loaded(let index) = result else { return }
            await MainActor.run {
                guard let self, self.artistsLoadGeneration == generation else { return }
                self.artistsLoadTask = nil
                view?.configure(index: index)
            }
        }
    }

    private func loadAlbumsView() {
        guard let host = albumsHost else { return }
        if let existing = albumsView, existing.superview === host { return }
        albumsLoadTask?.cancel()
        albumsLoadGeneration &+= 1
        let generation = albumsLoadGeneration
        for view in host.subviews { view.removeFromSuperview() }
        let view = AlbumsBrowseView()
        view.covers = covers
        view.onOpenAlbum = { [weak self] route in
            self?.musicDetailCoordinator.open(route)
        }
        pin(view, to: host)
        albumsView = view
        let store = self.store
        let path = store.sourcePath
        albumsLoadTask = Task { [weak self, weak view] in
            let result = await MusicDetailIndexCache.shared.load(store: store, beside: path)
            guard !Task.isCancelled else { return }
            guard case .loaded(let index) = result else { return }
            await MainActor.run {
                guard let self, self.albumsLoadGeneration == generation else { return }
                self.albumsLoadTask = nil
                view?.configure(index: index)
            }
        }
    }

    // MARK: - State Rendering

    private func updateResetControlState() {
        let available = isResetAvailable
        if resetButton.isEnabled != available { resetButton.isEnabled = available }
        if resetButton.activeStyle != available { resetButton.activeStyle = available }
        resetButton.toolTip = available
            ? "Reset to 30 days and all artists (⌘0)"
            : "Already at default 30 days and all artists"
        resetButton.setAccessibilityHelp(available
            ? "Reset the time range, artist filter, and selected day to defaults."
            : "Nothing to reset. Already showing 30 days, all artists, with no day selected.")
        resetButton.setAccessibilityValue(available ? "Available" : "Unavailable")
        resetMenuItem?.isEnabled = available
    }

    private func render(_ s: DashboardSnapshot) {
        navigation.update(s)
        rangeControl.isHidden = store.period != nil

        // Utility strip context
        let spanText: String
        let subtitleText: String
        if let period = store.period {
            switch period.kind {
            case .year:
                spanText = "Your \(period.title) · \(period.span)"
            case .month:
                spanText = "\(period.title) · \(period.span)"
            case .era:
                spanText = "\(period.title) · \(period.span)"
            }
            subtitleText = period.note
        } else {
            spanText = s.dateSpanLabel
            subtitleText = s.selectedArtist == nil ? "Play Activity" : ""
        }
        if spanLabel.stringValue != spanText {
            spanLabel.stringValue = spanText
            spanLabel.toolTip = spanText
        }
        if subtitleTail.stringValue != subtitleText {
            subtitleTail.stringValue = subtitleText
            subtitleTail.toolTip = subtitleText
        }

        if let artist = s.selectedArtist {
            subtitleTail.isHidden = true
            filterChip.setArtist(artist)
            filterChip.isHidden = false
        } else {
            subtitleTail.isHidden = subtitleTail.stringValue.isEmpty
            filterChip.isHidden = true
        }

        syncRangeControl(s)
        rangeControlGroup.isHidden = false
        updateResetControlState()

        // Editorial Hero Total
        let heroEyebrow: String?
        if let artist = s.selectedArtist {
            heroEyebrow = s.selectedArtistIsUnknown ? "UNASSIGNED TIME" : artist.uppercased()
        } else if let period = store.period {
            switch period.kind {
            case .year:
                heroEyebrow = "YEAR \(period.title)"
            case .month:
                heroEyebrow = period.title.uppercased()
            case .era:
                heroEyebrow = "\(period.title.uppercased()) · EXPLORATORY"
            }
        } else {
            heroEyebrow = nil
        }
        let totalFootnote: String = s.selectedArtist != nil
            ? "\(FormatSupport.formatMinutes(milliseconds: s.totalMilliseconds)) · \(FormatSupport.formatPercent(s.selectedArtistShareOfWindow)) of window"
            : (s.range.isAllTime
                ? "\(FormatSupport.formatMinutes(milliseconds: s.totalMilliseconds)) across \(s.dayCount) days · \(s.activeDaysCount) active"
                : "\(FormatSupport.formatMinutes(milliseconds: s.totalMilliseconds)) across \(s.dayCount) days")
        heroTotal.update(
            eyebrow: heroEyebrow,
            value: FormatSupport.formatDuration(milliseconds: s.totalMilliseconds),
            footnote: totalFootnote
        )
        let coverage = "Play Activity through \(store.endDate.isoString). This provisional total adds recorded playback durations. Replay uses Daily Tracks, which can cover different dates and excludes Apple radio stations."
        heroTotal.valueLabel.toolTip = "\(heroTotal.valueLabel.stringValue)\n\(coverage)"
        heroTotal.valueLabel.setAccessibilityHelp(coverage)

        // Quiet inline supporting metrics
        let artistsFootnote: String = {
            if s.selectedArtistIsUnknown {
                return "Unassigned bucket"
            }
            if let genre = s.selectedArtistGenre, let rank = s.selectedArtistRank {
                return "\(genre) · #\(rank) of \(s.totalRankedArtistCount)"
            }
            return "Across \(s.windowGenreCount) genres"
        }()
        metricArtists.update(
            value: "\(s.uniqueArtistsCount)",
            suffix: s.selectedArtist != nil ? "of \(s.windowUniqueArtistsCount)" : nil,
            footnote: artistsFootnote
        )

        let activePct = s.dayCount > 0 ? Double(s.activeDaysCount) / Double(s.dayCount) : 0
        metricAverage.update(
            value: FormatSupport.formatDuration(milliseconds: Int64(s.dailyAverageMilliseconds.rounded())),
            suffix: "/ day",
            footnote: "\(FormatSupport.groupedInteger(s.activeDaysCount))/\(FormatSupport.groupedInteger(s.dayCount)) active · \(FormatSupport.formatWholePercent(activePct))"
        )

        if let peak = s.peakDay, peak.milliseconds > 0 {
            let peakLabel = s.range.isAllTime
                ? "\(peak.shortLabel), \(String(peak.isoDay.prefix(4)))"
                : peak.shortLabel
            metricPeak.update(value: peakLabel, footnote: FormatSupport.formatMinutes(milliseconds: peak.milliseconds))
        } else {
            metricPeak.update(value: "—", footnote: "No time in range")
        }

        // Expressive Metal Bar Chart
        let chartBaseTitle = "\(s.chartGranularity.titleAdjective) listening"
        let chartTitle = s.selectedArtist.map { "\(chartBaseTitle) · \($0)" } ?? chartBaseTitle
        if chartTitleLabel.stringValue != chartTitle { chartTitleLabel.stringValue = chartTitle }
        let chartSubtitle: String
        switch s.chartGranularity {
        case .day:
            chartSubtitle = "Hover for preview · Click any day for details"
        case .month:
            chartSubtitle = "Hover for preview · Click any month to explore"
        case .year:
            chartSubtitle = "Hover for preview · Click any year to explore"
        }
        if chartSubtitleLabel.stringValue != chartSubtitle { chartSubtitleLabel.stringValue = chartSubtitle }
        if let parent = drilledParentPeriod {
            periodBackButton.title = "← \(parent.title)"
            periodBackButton.setAccessibilityLabel("Back to \(parent.title)")
            periodBackButton.isHidden = false
        } else if drilledFromOverview {
            periodBackButton.title = "← All time"
            periodBackButton.setAccessibilityLabel("Back to all time")
            periodBackButton.isHidden = false
        } else {
            periodBackButton.isHidden = true
        }
        updateYearCalendar(for: s)
        let avgRounded = FormatSupport.roundedMinutes(milliseconds: s.chartAverageMinutes * 60_000.0)
        let avgText = s.chartGranularity == .day
            ? "Avg \(FormatSupport.formatDuration(minutes: avgRounded))"
            : "Avg \(FormatSupport.formatDuration(minutes: avgRounded)) / \(s.chartGranularity.noun)"
        if avgLegendLabel.stringValue != avgText { avgLegendLabel.stringValue = avgText }
        barChartView.update(
            series: s.chartBuckets,
            range: s.range,
            granularity: s.chartGranularity,
            selectedArtist: s.selectedArtist,
            dailyAverage: s.chartAverageMinutes,
            yAxisUpperBound: s.yAxisUpperBound
        )
        // Preserve open day drilldown only when still on a daily chart containing that date.
        if s.chartGranularity == .day,
           let selected = selectedDayISO,
           s.chartBuckets.contains(where: { $0.key == selected }) {
            barChartView.setSelectedKey(selected, notify: false)
        } else if selectedDayISO != nil {
            selectedDayISO = nil
            barChartView.setSelectedIndex(nil, notify: false)
        }
        updateDayDetail(for: s)
        updateResetControlState()

        // Ranked Artists
        let artistsSubtitle: String
        if s.selectedArtistIsUnknown {
            artistsSubtitle = "Filtered to unassigned time"
        } else if s.selectedArtist != nil {
            artistsSubtitle = s.pinnedSelectedArtist
                ? "Top \(s.maxVisibleArtists) of \(s.totalRankedArtistCount) + selected"
                : "Filtered"
        } else if s.totalRankedArtistCount > s.maxVisibleArtists {
            artistsSubtitle = "Top \(s.maxVisibleArtists) of \(s.totalRankedArtistCount)"
        } else {
            artistsSubtitle = "Click to filter"
        }
        if artistsSubtitleLabel.stringValue != artistsSubtitle {
            artistsSubtitleLabel.stringValue = artistsSubtitle
            artistsSubtitleLabel.toolTip = artistsSubtitle
        }
        showAllButton.isHidden = (s.selectedArtist == nil)

        let visibleArtists = s.visibleArtists
        while artistRowViews.count < visibleArtists.count {
            let row = ArtistRowControl()
            artistsListStack.addArrangedSubview(row)
            artistRowViews.append(row)
        }
        let maxArtistMs = max(s.maxArtistMilliseconds, 1)
        let catalog = artworkCatalog
        let covers = self.covers
        for (i, row) in artistRowViews.enumerated() {
            if i < visibleArtists.count {
                let artist = visibleArtists[i]
                row.isHidden = false
                row.configure(
                    artist: artist,
                    ratio: Double(artist.milliseconds) / Double(maxArtistMs),
                    isSelected: s.selectedArtistIndex == artist.index,
                    hasAnySelection: s.selectedArtistIndex != nil,
                    covers: covers,
                    representativeSong: catalog?.resolve(title: nil, artist: artist.name),
                    showsMonogramAvatar: true
                ) { [weak self] clickedIndex in
                    self?.toggleArtist(index: clickedIndex)
                }
            } else {
                row.isHidden = true
            }
        }

        if let unassigned = s.unassignedArtist {
            unassignedSection.isHidden = false
            let scale = Double(max(s.maxArtistMilliseconds, unassigned.milliseconds, 1))
            let isSelected = s.selectedArtistIndex == unassigned.index
            let detail: String
            if s.range == .allTime, let breakdown = sectionLoader.unassignedBreakdownSummary(sourcePath: store.sourcePath) {
                detail = breakdown
            } else {
                detail = UnassignedArtistStat.explanation
            }
            let unassignedNote = "\(FormatSupport.formatDuration(milliseconds: unassigned.milliseconds)) (\(FormatSupport.formatPercent(unassigned.share))) · \(detail)"
            if unassignedNoteLabel.stringValue != unassignedNote { unassignedNoteLabel.stringValue = unassignedNote }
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

        // Genre Breakdown
        let genreSubtitle: String
        if let selected = s.selectedArtist {
            genreSubtitle = s.otherGenreMemberCount > 0
                ? "Filtered to \(selected) · \(s.otherGenreMemberCount) in Other"
                : "Filtered to \(selected)"
        } else if s.totalGenreCount > s.genreBreakdown.count {
            let namedCount = s.genreBreakdown.filter { !$0.isOther }.count
            genreSubtitle = "Top \(namedCount) of \(s.totalGenreCount) · \(s.otherGenreMemberCount) in Other"
        } else {
            genreSubtitle = "Share of recorded time"
        }
        if genreSubtitleLabel.stringValue != genreSubtitle { genreSubtitleLabel.stringValue = genreSubtitle }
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
            let genreNote = "\(subject) accounts for \(FormatSupport.formatPercent(primary.shareOfWindowGenre)) of \(primary.name) time (\(FormatSupport.formatMinutes(milliseconds: primary.milliseconds)) of \(FormatSupport.formatMinutes(milliseconds: primary.windowMilliseconds))) in this window."
            if genreNoteLabel.stringValue != genreNote { genreNoteLabel.stringValue = genreNote }
            if genreNoteBox.isHidden { genreNoteBox.isHidden = false }
        } else if !genreNoteBox.isHidden {
            genreNoteBox.isHidden = true
        }

        captureOverviewContextIfNeeded()
    }

    private func updateDayDetail(for s: DashboardSnapshot) {
        guard s.chartGranularity == .day,
              let isoDay = selectedDayISO,
              let bucketIdx = s.chartBuckets.firstIndex(where: { $0.key == isoDay }) else {
            dayDetailLoadGeneration &+= 1
            dayArchiveLoadTask?.cancel()
            dayArchiveLoadTask = nil
            isDayArchiveLoading = false
            dayDetailView.isHidden = true
            return
        }
        let wasHidden = dayDetailView.isHidden

        // Explicit synchronous seam for headless captures and legacy tests.
        if usesSynchronousDayArchive {
            dayDetailLoadGeneration &+= 1
            dayArchiveLoadTask?.cancel()
            dayArchiveLoadTask = nil
            isDayArchiveLoading = false
            guard let summary = DayDetailBuilder.build(
                isoDay: isoDay,
                store: store,
                archive: dayDetailArchive,
                isArchiveLoading: false,
                selectedArtistIndex: s.selectedArtistIndex
            ) else {
                dayDetailView.isHidden = true
                return
            }
            dayDetailView.configure(
                summary: summary,
                canStepPrevious: bucketIdx > 0,
                canStepNext: bucketIdx < s.chartBuckets.count - 1
            )
            presentDayDetail(wasHidden: wasHidden)
            return
        }

        // Legacy fallback must remain immediate when sibling days.json is absent:
        // no loading flash, just dashboard aggregates with the honest note.
        let hasDaysFile: Bool = {
            guard let url = DayDetailArchive.siblingURL(beside: store.sourcePath) else { return false }
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
                && !isDirectory.boolValue
        }()
        if !hasDaysFile {
            dayDetailLoadGeneration &+= 1
            dayArchiveLoadTask?.cancel()
            dayArchiveLoadTask = nil
            isDayArchiveLoading = false
            guard let summary = DayDetailBuilder.build(
                isoDay: isoDay,
                store: store,
                archive: nil,
                isArchiveLoading: false,
                selectedArtistIndex: s.selectedArtistIndex
            ) else {
                dayDetailView.isHidden = true
                return
            }
            dayDetailView.configure(
                summary: summary,
                canStepPrevious: bucketIdx > 0,
                canStepNext: bucketIdx < s.chartBuckets.count - 1
            )
            presentDayDetail(wasHidden: wasHidden)
            return
        }

        // Production path: lazy off-main load through DayDetailView + DayDetailLoadCache.
        // Loading state renders immediately; stale completions are rejected by the
        // view's generation counter and duplicate concurrent reads coalesce in cache.
        dayDetailLoadGeneration &+= 1
        let generation = dayDetailLoadGeneration
        dayArchiveLoadTask?.cancel()
        dayArchiveLoadTask = nil
        let task = dayDetailView.load(
            isoDay: isoDay,
            store: store,
            dashboardPath: store.sourcePath,
            selectedArtistIndex: s.selectedArtistIndex,
            canStepPrevious: bucketIdx > 0,
            canStepNext: bucketIdx < s.chartBuckets.count - 1
        )
        if let task {
            isDayArchiveLoading = true
            dayArchiveLoadTask = Task { [weak self] in
                await withTaskCancellationHandler {
                    await task.value
                } onCancel: {
                    task.cancel()
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.dayDetailLoadGeneration == generation else { return }
                    self.isDayArchiveLoading = false
                }
            }
        } else {
            isDayArchiveLoading = false
        }
        guard dayDetailView.summary != nil else {
            dayDetailView.isHidden = true
            return
        }
        presentDayDetail(wasHidden: wasHidden)
    }

    private func presentDayDetail(wasHidden: Bool) {
        dayDetailView.isHidden = false
        if wasHidden && window?.isVisible == true && !AppSettings.shared.shouldReduceMotion() {
            Motion.pulse(
                dayDetailView,
                from: 0.72,
                duration: Motion.standard,
                curve: .emphasis,
                reduceMotion: AppSettings.shared.shouldReduceMotion()
            )
        } else {
            Motion.settle(dayDetailView)
        }
    }
}

// MARK: - Custom range popover dismissal

extension DashboardWindowController: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover,
              popover === customRangePopover else { return }
        customRangePopover = nil
        customRangeController = nil
        syncRangeControl(store.snapshot)
    }
}

// MARK: - Combo box field editor Escape handling

extension DashboardWindowController: NSComboBoxDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === navigation.artist,
              commandSelector == #selector(NSResponder.cancelOperation(_:)) else {
            return false
        }
        let hadFilter = store.selectedArtistIndex != nil
        let cleared = clearArtistFilter()
        let window = control.window ?? self.window
        window?.makeFirstResponder(nil)
        if !cleared && !hadFilter {
            // Preserve window-level Escape behaviour (day detail / section exit)
            // when the combo editor is focused but no artist filter is active.
            _ = handleEscape()
        }
        return true
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
