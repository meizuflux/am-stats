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

    var onNavigateForward: (() -> Bool)?
    var onNavigateBack: (() -> Bool)?
    var onEscapePressed: (() -> Bool)?
    var onShortcut: ((DashboardShortcutCommand) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "f",
           let nav = sidebarNavigation,
           nav.currentSection.isDashboard, !nav.artist.isHiddenOrHasHiddenAncestor {
            nav.artist.selectText(nil)
            return true
        }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "f",
           let topBar = (delegate as? DashboardWindowController)?.unifiedTopBar {
            topBar.focusSearch()
            return true
        }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "[", onNavigateBack?() == true {
            return true
        }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "]", onNavigateForward?() == true {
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
    let settings: AppSettings
    var restoredSession: SessionState?
    var didBuildDashboard = false
    var isRestoringSession = false
    var lastWindowFrameSave = Date.distantPast
    /// Overview's own range and artist filter survive switching into Explore
    /// sections (Insights, Replay, Statistics, Discovery) and period contexts
    /// (Years / Listening eras). Only an explicit Reset / ⌘0 clears them.
    var periodNavigation = PeriodNavigationState()
    let homeHeaderView = HomeHeaderView()
    let homeMetricsRow = HomeMetricsRow(frame: .zero)
    let homeChartsPair = HomeChartsPairView(frame: .zero)
    let homeRhythm = HomeRhythmView(frame: .zero)
    let homeRankings = HomeRankings(frame: .zero)
    let homeDatabaseCoordinator = HomeDatabaseCoordinator()
    private(set) lazy var breakdownSection = makeBreakdownSection()
    var breakdownSplitView: BreakdownSplitView?
    var genreContentView: GenreBreakdownContentView?
    let barChartView = MetalBarChartView()
    let donutChartView = MetalDonutChartView()
    var homeSongsArchive: SongsArchive?
    var homeSongScopeIndex: [HomeSongScope: HomeSongScopeStats] = [:]
    var homeStatsArchive: StatisticsArchive?
    var hasTopographyData = false
    var calendarNeedsRefresh = false
    var utilityBarHeightConstraint: NSLayoutConstraint?
    var homeOnlyViews: [NSView] = []
    var calendarOnlyViews: [NSView] = []
    weak var mainStackRef: NSStackView?
    var mainStackTopConstraint: NSLayoutConstraint?
    var mainStackBottomConstraint: NSLayoutConstraint?

    var unifiedTopBar: UnifiedTopBarView?

    // Compact top utility strip controls
    let utilityBar = LayerSurfaceView()
    let spanLabel = NSTextField(labelWithString: "")
    let subtitleTail = NSTextField(labelWithString: "")
    let filterChip = FilterChipButton()
    let resetButton = AccentButton(title: "Reset")
    private let latestYear: ListeningPeriod?
    var homeYear: ListeningPeriod?
    private var showingHomeYear = false
    let dateMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    let rangeControl = UtilityRangeControl(
        labels: ["7D", "30D", "90D", "All", "Custom"],
        accessibilityLabels: ["Last 7 days", "Last 30 days", "Last 90 days", "All time", "Custom range"],
        segmentWidths: [34, 34, 34, 34, 50],
        height: UtilityRangeControl.controlHeight
    )
    let rangeControlGroup = LiquidGlassSurfaceView(configuration: .init(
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
    var heroBandView: HeroBandView?

    // Chart header
    let chartTitleLabel = NSTextField(labelWithString: "Daily listening")
    let chartSubtitleLabel = NSTextField(labelWithString: "")
    let periodBackButton = AccentButton(title: "← All years")
    let avgLegendLabel = NSTextField(labelWithString: "Avg 0m")
    let yearCalendarView = YearCalendarHeatmapView()

    // Ranked artists section
    let artistsSubtitleLabel = NSTextField(labelWithString: "Click to filter")
    let showAllButton = AccentButton(title: "Show all")
    let artistsListStack = NSStackView()
    let unassignedSection = NSStackView()
    let unassignedRow = UnassignedArtistRowControl()
    let unassignedNoteLabel = NSTextField(wrappingLabelWithString: "")
    var artistRowViews: [ArtistRowControl] = []

    // Genre section
    let genreSubtitleLabel = NSTextField(labelWithString: "")
    let genreRowsStack = NSStackView()
    let genreNoteBox = LayerSurfaceView()
    let genreNoteLabel = NSTextField(wrappingLabelWithString: "")
    var genreRowViews: [GenreRowView] = []

    // Topography cards (topography.json beside dashboard.json)
    let topographyView = ListeningTopographyView()
    let weeklyRhythmView = WeeklyRhythmCardView()
    let environmentView = ListeningEnvironmentCardView()
    let topographySection = NSStackView()
    var topographyLoadTask: Task<Void, Never>?

    // Menu hook to keep Reset menu item enabled state synced
    weak var resetMenuItem: NSMenuItem? {
        didSet { updateResetControlState() }
    }
    var onShowSettings: (() -> Void)?
    var customRangePopover: NSPopover?
    private(set) var customRangeController: CustomRangePopoverController?

    /// Reset is available whenever the range, artist filter, period, or day
    /// selection differs from the active section's default state.
    var isResetAvailable: Bool {
        if currentSection == .overview {
            let atDefaultPeriod: Bool
            if let homeYear {
                atDefaultPeriod = store.period == homeYear
            } else {
                atDefaultPeriod = store.period == nil && store.selectedRange == .allTime
            }
            return !atDefaultPeriod
                || store.selectedArtistIndex != nil
                || store.snapshot.selectedArtistIsUnknown
                || selectedDayISO != nil
                || barChartView.selectedIndex != nil
        }
        return !store.isDefaultState || selectedDayISO != nil || barChartView.selectedIndex != nil
    }

    var isCustomRangeEditorPresented: Bool {
        customRangePopover?.isShown == true
    }

    // Native day drilldown
    let dayDetailView = DayDetailView()
    var selectedDayISO: String?
    private(set) var dayDetailArchive: DayDetailArchive?
    var isDayArchiveLoading = false

    // All-history music detail flow. One shared overlay host sits above every
    // section so artist, album and song pages keep the source view untouched.
    private(set) lazy var musicDetailCoordinator = MusicDetailCoordinator(
        store: store,
        makeOrigin: { [weak self] in self?.makeMusicOrigin() ?? MusicOriginState() },
        onOpenSongs: { [weak self] action in self?.openSongs(with: action) }
    )
    var musicNavigation: MusicNavigationModel { musicDetailCoordinator.navigation }
    var musicDetailView: MusicDetailView? { musicDetailCoordinator.detailView }
    struct SongsVisitRestore {
        let query: String?
        let sort: SongSort?
        let selectionID: String?
        let scrollY: CGFloat?
    }
    var pendingSongsAction: MusicSongsAction?
    var pendingSongsVisitRestore: SongsVisitRestore?

    // Background preloads so opening Statistics or clicking a day never blocks UI.
    var dayArchiveLoadTask: Task<Void, Never>?
    var dayDetailLoadGeneration = 0
    var usesSynchronousDayArchive = false
    var usesSynchronousStatisticsCapture = false
    var statisticsPreloadTask: Task<Void, Never>?
    let sectionLoader = DashboardSectionLoader()
    enum DiscoveryLoadState: Equatable {
        case idle
        case loading
        case loaded
        case unavailable
    }

    var sectionPreloadTask: Task<Void, Never>?
    var sectionPreloadGeneration: UInt64 = 0
    var loadingSections: Set<HistorySection> = []
    var sectionLoadTasks: [HistorySection: Task<Void, Never>] = [:]
    var sectionLoadGenerations: [HistorySection: UInt64] = [:]
    var pendingFocusSection: HistorySection?
    weak var pendingFocusBaseline: NSResponder?
    var pendingFocusGeneration: UInt64 = 0
    var pendingFocusSourcePath: String?
    var insightsNeedsRetry = false
    var discoveryLoadTask: Task<Void, Never>?
    var discoveryLoadGeneration: UInt64 = 0
    var discoveryLoadState: DiscoveryLoadState = .idle
    var isDiscoveryLoading: Bool { discoveryLoadState == .loading }
    var isDiscoveryUnavailable: Bool { discoveryLoadState == .unavailable }
    var artistsLoadTask: Task<Void, Never>?
    var albumsLoadTask: Task<Void, Never>?
    var artistsLoadGeneration = 0
    var albumsLoadGeneration = 0
    lazy var covers: CoverLibrary? = CoverLibrary(sourcePath: store.sourcePath)
    var artworkCatalog: ArtworkCatalogIndex?
    var artworkCatalogTask: Task<Void, Never>?

    var currentSection: HistorySection = .overview
    var erasView: ListeningErasView?
    var insightsView: InsightsView?
    var replayView: NSView?
    var activeReplayInitialPeriod: String?
    var statisticsView: StatisticsView?
    var songsView: SongsView?
    var discoveryView: DiscoveryView?
    var libraryView: LibraryInsightsView?
    var artistsView: ArtistsBrowseView?
    var albumsView: AlbumsBrowseView?

    let detailContainer = LayerSurfaceView()
    let mainAreaContainer = NSView()
    let musicDetailHost = LayerSurfaceView()
    let musicDetailDivider = HairlineView(axis: .vertical, color: Theme.hairline)
    var mainAreaTrailingToDetail: NSLayoutConstraint?
    var mainAreaTrailingToInspector: NSLayoutConstraint?
    static let musicInspectorWidth: CGFloat = 360
    static let musicInspectorDockMinWidth: CGFloat = 760
    var erasHost: NSView?
    var insightsHost: NSView?
    var replayHost: NSView?
    var statisticsHost: NSView?
    var songsHost: NSView?
    var discoveryHost: NSView?
    var libraryHost: NSView?
    var artistsHost: NSView?
    var albumsHost: NSView?
    var sectionHostConstraints: [ObjectIdentifier: [NSLayoutConstraint]] = [:]
    var dashboardConstraints: [NSLayoutConstraint] = []
    var pendingReplayPeriod: String?

    private(set) lazy var navigation = HistoryNavigation(store: store)
    let scrollView = NSScrollView()
    let scrollDocument = FlippedView()

    init(
        store: DashboardStore,
        sessionStore: SessionStateStore = .shared,
        settings: AppSettings = .shared,
        afterImport: Bool = false
    ) {
        self.store = store
        self.sessionStore = sessionStore
        self.settings = settings
        let savedSession = sessionStore.load()
        self.restoredSession = afterImport ? nil : savedSession
        latestYear = ListeningPeriod.latestListeningYear(in: store)
        homeYear = latestYear
        if afterImport {
            if let homeYear { showingHomeYear = true; store.selectPeriod(homeYear) }
        }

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

        periodNavigation.captureOverview(range: store.selectedRange, customDays: store.customDayCount, artistIndex: store.selectedArtistIndex)

        navigation.backButton.target = self
        navigation.backButton.action = #selector(navigateBack)
        navigation.forwardButton.target = self
        navigation.forwardButton.action = #selector(navigateForward)
        musicDetailCoordinator.isSidebarMode = true
        musicDetailCoordinator.makeScope = { [weak self] in self?.currentMusicDetailScope() ?? .allTime }
        musicDetailCoordinator.onHistoryChange = { [weak self] in self?.updateHistoryButtons() }
        musicDetailCoordinator.onVisibilityChange = { [weak self] _ in self?.updateMusicInspectorLayout() }
        homeRankings.onExpansionChange = { [weak self] in self?.updateHistoryButtons() }
        musicDetailCoordinator.onCommitRoute = { [weak self] in
            self?.forwardDates.removeAll()
            self?.nextSections.removeAll()
            self?.forwardOrder.removeAll()
            self?.forwardRankings = nil
        }
        window.onNavigateForward = { [weak self] in
            guard let self else { return false }
            while let kind = self.forwardOrder.popLast() {
                switch kind {
                case .rankings:
                    if let saved = self.forwardRankings {
                        self.forwardRankings = nil
                        self.homeRankings.expand(saved.kind, query: saved.query)
                        self.updateHistoryButtons()
                        return true
                    }
                case .music:
                    if self.musicDetailCoordinator.handleForward() { return true }
                case .date:
                    if self.stepForward() { return true }
                case .section:
                    if self.traverseSections(forward: true) { return true }
                }
            }
            return self.musicDetailCoordinator.handleForward()
                || self.stepForward()
                || self.traverseSections(forward: true)
        }
        window.onNavigateBack = { [weak self] in
            guard let self else { return false }
            if self.musicDetailCoordinator.handleBack() {
                self.forwardOrder.append(.music)
                self.updateHistoryButtons()
                return true
            }
            if (self.currentSection == .overview || self.currentSection == .years), self.stepBack() {
                return true
            }
            return self.traverseSections(forward: false)
        }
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

    @objc func appWillTerminate(_ notification: Notification) {
        saveSessionState()
    }

    @objc func appDidResignActive(_ notification: Notification) {
        saveSessionState()
    }

    // MARK: - Session state persistence

    func restoreSessionState() {
        guard let state = restoredSession else {
            if settings.startWithSidebarCollapsed {
                navigation.setSidebarCollapsed(true, animated: false)
            }
            return
        }
        isRestoringSession = true
        defer { isRestoringSession = false }

        if let year = state.homeCalendarYear,
           let saved = ListeningPeriod.years(in: store).first(where: { $0.startYear == year }) {
            homeYear = saved
            showingHomeYear = true
        } else {
            showingHomeYear = state.homeUsesLatestYear == true && homeYear != nil
        }
        if let range = state.resolvedRange {
            periodNavigation.refreshOverviewRange(range, customDays: state.overviewCustomDays)
            if state.overviewPeriod == nil {
                if range == .custom {
                    _ = store.setCustomRange(days: state.overviewCustomDays ?? 30)
                    periodNavigation.refreshOverviewRange(range, customDays: store.customDayCount)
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
            if currentSection == .overview, period == homeYear, state.homeUsesLatestYear != false {
                showingHomeYear = true
                store.selectPeriod(period)
            } else if currentSection == expectedSection {
                store.selectPeriod(period)
            }
        }
        if currentSection == .overview { restoreOverviewContext() }
        if let collapsed = state.sidebarCollapsed {
            navigation.setSidebarCollapsed(collapsed, animated: false)
        } else if settings.startWithSidebarCollapsed {
            navigation.setSidebarCollapsed(true, animated: false)
        }
    }

    func resolvePeriod(_ saved: SessionState.Period) -> ListeningPeriod? {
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
            periodNavigation.refreshOverviewRange(store.selectedRange, customDays: store.customDayCount)
        }
        let frame = window.map { SessionState.Frame(rect: $0.frame) }
        var period: SessionState.Period?
        if let active = store.period, currentSection == .years || currentSection == .eras || currentSection == .overview {
            let persistable = active.kind == .month ? periodNavigation.drilledParentPeriod : active
            if let persistable {
                period = SessionState.Period(
                    kind: persistable.kind == .year ? "year" : "era",
                    lowerDay: persistable.days.lowerBound,
                    upperDay: persistable.days.upperBound
                )
            }
        }
        var state = SessionState(
            windowFrame: frame,
            section: currentSection.rawValue,
            sidebarCollapsed: navigation.isSidebarCollapsed,
            overviewRange: periodNavigation.overviewContext.range.rawValue,
            overviewCustomDays: periodNavigation.overviewContext.range == .custom
                ? periodNavigation.overviewContext.customDays : nil,
            overviewPeriod: period
        ).sanitized()
        state.homeCalendarYear = showingHomeYear ? homeYear?.startYear : nil
        state.homeUsesLatestYear = showingHomeYear && homeYear == latestYear
        return state
    }

    /// Writes the current UI state immediately. Called on termination,
    /// deactivation, section/range/sidebar changes, and window close.
    func saveSessionState() {
        // Headless previews also change section and frame, independently of sidebar callbacks.
        guard !isRestoringSession, !usesSynchronousStatisticsCapture else { return }
        guard let state = currentSessionState() else { return }
        sessionStore.save(state)
    }

    func persistFrameIfThrottled() {
        let now = Date()
        guard now.timeIntervalSince(lastWindowFrameSave) >= 0.4 else { return }
        lastWindowFrameSave = now
        saveSessionState()
    }

    func windowDidMove(_ notification: Notification) {
        persistFrameIfThrottled()
    }

    func windowDidResize(_ notification: Notification) {
        if store.snapshot.selectedArtist != nil {
            let compactBar = utilityBar.bounds.width > 0 && utilityBar.bounds.width < 660
            filterChip.isHidden = compactBar && !navigation.artist.isHidden
        }
        updateHomeResponsiveSpacing()
        updateMusicInspectorLayout()
        persistFrameIfThrottled()
    }

    func windowWillClose(_ notification: Notification) {
        saveSessionState()
    }

    /// Applies the fixed dark layer colors once after the window hierarchy exists.
    func applyInitialDarkAppearance() {
        guard let window else { return }
        window.backgroundColor = Theme.canvas
        if let content = window.contentView, content.layer != nil {
            content.setLayerBackground(Theme.canvas)
        }
        if detailContainer.layer != nil {
            detailContainer.setLayerBackground(Theme.canvas)
        }
        if musicDetailHost.layer != nil {
            musicDetailHost.setLayerBackground(Theme.canvas)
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
        unifiedTopBar?.refreshAppearance()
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
        homeChartsPair.refreshAppearance()
    }

    deinit {
        topographyLoadTask?.cancel()
        dayArchiveLoadTask?.cancel()
        sectionPreloadTask?.cancel()
        sectionLoadTasks.values.forEach { $0.cancel() }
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
    func clearDaySelectionForRangeChange() -> Bool {
        let hadDay = selectedDayISO != nil || barChartView.selectedIndex != nil
        guard hadDay else { return false }
        selectedDayISO = nil
        barChartView.setSelectedIndex(nil, notify: false)
        updateResetControlState()
        return true
    }

    @objc func browseCalendar() {
        navigation.select(.years, preferredYear: store.period?.startYear)
    }

    @objc func chooseHomeYear(_ item: NSMenuItem) {
        guard let year = item.representedObject as? ListeningPeriod else { return }
        discardForwardDates()
        selectedDayISO = nil
        periodNavigation.clearDrill()
        homeYear = year
        showingHomeYear = true
        if !currentSection.isDashboard {
            navigation.select(.overview)
        }
        store.selectPeriod(year)
        render(store.snapshot)
        saveSessionState()
    }

    func setRange(_ range: TimeRange) {
        discardForwardDates()
        if range == .custom {
            setCustomRange(days: store.customDayCount ?? 30)
            return
        }
        if currentSection != .overview {
            navigation.select(.overview)
        }
        let hadDay = clearDaySelectionForRangeChange()
        let hadDrill = periodNavigation.clearDrill()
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
        discardForwardDates()
        if currentSection != .overview {
            navigation.select(.overview)
        }
        let hadDay = clearDaySelectionForRangeChange()
        let hadDrill = periodNavigation.clearDrill()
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

    @objc func chooseDateRange(_ sender: NSMenuItem) {
        guard let range = TimeRange(rawValue: sender.tag) else { return }
        if range == .custom { presentCustomRangeEditor() }
        else { setRange(range) }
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
        let anchor: NSView = unifiedTopBar?.dateButton ?? (dateMenu.isHidden ? rangeControl : dateMenu)
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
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

    func syncRangeControl(_ s: DashboardSnapshot) {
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
        discardForwardDates()
        render(store.snapshot)
    }

    func toggleArtist(_ name: String) {
        guard store.toggleArtist(named: name) else { return }
        discardForwardDates()
        render(store.snapshot)
    }

    @discardableResult
    func clearArtistFilter() -> Bool {
        guard store.clearArtistFilter() else { return false }
        discardForwardDates()
        render(store.snapshot)
        return true
    }

    func resetView() {
        discardForwardDates()
        dismissCustomRangeEditor(syncSelection: false)
        let wasOverview = currentSection == .overview
        let hadDay = selectedDayISO != nil || barChartView.selectedIndex != nil
        selectedDayISO = nil
        let hadDrill = periodNavigation.reset()
        barChartView.setSelectedIndex(nil, notify: false)
        let storeChanged: Bool
        if let homeYear {
            let hadFilter = store.clearArtistFilter()
            let hadPeriod = store.period != homeYear
            showingHomeYear = true
            store.selectPeriod(homeYear)
            storeChanged = hadFilter || hadPeriod
        } else {
            let hadFilter = store.clearArtistFilter()
            let hadRange = store.period != nil || store.selectedRange != .allTime
            showingHomeYear = false
            store.setRange(.allTime)
            storeChanged = hadFilter || hadRange
        }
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

    func captureOverviewContextIfNeeded() {
        guard !isRestoringSession, currentSection == .overview else { return }
        if store.period != nil {
            if showingHomeYear, store.period == homeYear {
                periodNavigation.captureOverview(range: .allTime, customDays: nil, artistIndex: store.selectedArtistIndex)
            }
            return
        }
        showingHomeYear = false
        periodNavigation.captureOverview(range: store.selectedRange, customDays: store.customDayCount, artistIndex: store.selectedArtistIndex)
    }

    func restoreOverviewContext() {
        let overview = periodNavigation.overviewContext
        if showingHomeYear, let homeYear {
            store.selectPeriod(homeYear)
        } else if store.period != nil || store.selectedRange != overview.range
            || (overview.range == .custom && store.customDayCount != overview.customDays) {
            if overview.range == .custom {
                _ = store.setCustomRange(days: overview.customDays ?? 30)
            } else {
                _ = store.setRange(overview.range)
            }
        }
        if store.selectedArtistIndex != overview.artistIndex {
            if let artistIndex = overview.artistIndex {
                _ = store.toggleArtist(index: artistIndex)
            } else {
                _ = store.clearArtistFilter()
            }
        }
        periodNavigation.captureOverview(range: store.selectedRange, customDays: store.customDayCount, artistIndex: store.selectedArtistIndex)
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
        discardForwardDates()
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

    @objc private func navigateBack() { _ = (window as? DashboardWindow)?.onNavigateBack?() }
    @objc private func navigateForward() { _ = (window as? DashboardWindow)?.onNavigateForward?() }

    func updateHistoryButtons() {
        let calendar = currentSection == .overview || currentSection == .years
        let canReturn = calendar && (selectedDayISO != nil || periodNavigation.drilledFromOverview
            || periodNavigation.drilledParentPeriod != nil || homeRankings.expanded != nil)
        navigation.backButton.isEnabled = musicDetailCoordinator.isVisible || canReturn || !priorSections.isEmpty
        navigation.forwardButton.isEnabled = musicDetailCoordinator.canGoForward || !nextSections.isEmpty
            || (calendar && (forwardRankings != nil || !forwardDates.isEmpty))
        navigation.backButton.contentTintColor = navigation.backButton.isEnabled
            ? Theme.textPrimary : Theme.textTertiary.withAlphaComponent(0.45)
        navigation.forwardButton.contentTintColor = navigation.forwardButton.isEnabled
            ? Theme.textPrimary : Theme.textTertiary.withAlphaComponent(0.45)
    }

    private enum ForwardStep { case date, music, rankings, section }
    private var forwardOrder: [ForwardStep] = []
    private var forwardRankings: (kind: HomeRankings.ListKind, query: String)?

    private struct DateDestination {
        let navigation: PeriodNavigationState
        let period: ListeningPeriod?
        let day: String?
        let origin: NSPoint
    }

    private var forwardDates: [DateDestination] = []

    // Save values and route identities only. Section views remain owned by their
    // normal caches, so history never retains another window or detail index.
    private struct SectionVisit {
        let section: HistorySection
        let date: DateDestination
        let ahead: [DateDestination]
        let overviewScroll: NSPoint
        let yearScroll: NSPoint
        let range: TimeRange
        let days: Int?
        let artist: Int?
        let homeYear: ListeningPeriod?
        let showingYear: Bool
        let songsQuery: String?
        let songsSort: SongSort?
        let songsSelectionID: String?
        let songsScrollY: CGFloat?
        let artistsQuery: String?
        let artistsSort: Int?
        let albumsQuery: String?
        let albumsSort: Int?
        let erasSelectedIndex: Int?
        let erasScrollY: CGFloat?
        let insightsPeriodKey: String?
        let insightsFilter: String?
        let insightsScrollY: CGFloat?
        let statisticsPeriodKey: String?
        let statisticsScrollY: CGFloat?
        let replayPeriodKey: String?
        let discoveryQuery: String?
        let discoverySeedID: String?
        let discoveryScrollY: CGFloat?
        let libraryScrollY: CGFloat?
        let music: MusicDetailCoordinator.Location
    }

    private var priorSections: [SectionVisit] = []
    private var nextSections: [SectionVisit] = []
    private var restoringVisit = false

    private var visit: SectionVisit {
        SectionVisit(section: currentSection, date: currentDateDestination, ahead: forwardDates,
                     overviewScroll: overviewScrollOrigin, yearScroll: yearScrollOrigin,
                     range: store.selectedRange, days: store.customDayCount, artist: store.selectedArtistIndex,
                     homeYear: homeYear, showingYear: showingHomeYear,
                     songsQuery: songsView?.explorer.query,
                     songsSort: songsView?.explorer.sort,
                     songsSelectionID: songsView?.explorer.selectedSongID,
                     songsScrollY: songsView?.scrollView.contentView.bounds.origin.y,
                     artistsQuery: artistsView?.store.query,
                     artistsSort: artistsView?.store.sortIndex,
                     albumsQuery: albumsView?.store.query,
                     albumsSort: albumsView?.store.sortIndex,
                     erasSelectedIndex: erasView?.selectedIndex,
                     erasScrollY: erasView?.scrollView.contentView.bounds.origin.y,
                     insightsPeriodKey: insightsView?.selectedPeriodKey,
                     insightsFilter: insightsView?.selectedKindFilter,
                     insightsScrollY: insightsView?.scrollView.contentView.bounds.origin.y,
                     statisticsPeriodKey: statisticsView?.selectedPeriodKey,
                     statisticsScrollY: statisticsView?.scrollView.contentView.bounds.origin.y,
                     replayPeriodKey: (replayView as? ReplayView)?.selectedPeriodKey,
                     discoveryQuery: discoveryView?.searchField.stringValue,
                     discoverySeedID: discoveryView?.selectedSeedID,
                     discoveryScrollY: discoveryView?.scrollView.contentView.bounds.origin.y,
                     libraryScrollY: libraryView?.scrollView.contentView.bounds.origin.y,
                     music: musicDetailCoordinator.location)
    }

    private func restoreVerticalScroll(_ scrollView: NSScrollView, y: CGFloat?) {
        guard let y else { return }
        scrollView.layoutSubtreeIfNeeded()
        let clip = scrollView.contentView
        let maxY = max(0, (scrollView.documentView?.bounds.height ?? 0) - clip.bounds.height)
        let clamped = min(max(0, y), maxY)
        clip.setBoundsOrigin(NSPoint(x: 0, y: clamped))
        scrollView.reflectScrolledClipView(clip)
    }

    func recordSectionDeparture() {
        guard !restoringVisit, !isRestoringSession else { return }
        discardForwardDates()
        priorSections.append(visit)
        if priorSections.count > 64 { priorSections.removeFirst() }
    }

    @discardableResult
    func traverseSections(forward: Bool) -> Bool {
        guard let target = forward ? nextSections.popLast() : priorSections.popLast() else { return false }
        if forward {
            priorSections.append(visit)
        } else {
            nextSections.append(visit)
            forwardOrder.append(.section)
        }
        restoringVisit = true
        defer { restoringVisit = false; updateHistoryButtons() }
        homeYear = target.homeYear
        showingHomeYear = target.showingYear
        overviewScrollOrigin = target.overviewScroll
        yearScrollOrigin = target.yearScroll
        navigation.select(target.section, preferredYear: target.date.period?.startYear)
        periodNavigation = target.date.navigation
        forwardDates = target.ahead
        if target.section == .overview || target.section == .years {
            if let period = target.date.period { store.selectPeriod(period) }
            else if let days = target.days, target.range == .custom { _ = store.setCustomRange(days: days) }
            else { _ = store.setRange(target.range) }
            if store.selectedArtistIndex != target.artist {
                if let artist = target.artist { _ = store.toggleArtist(index: artist) }
                else { _ = store.clearArtistFilter() }
            }
            selectedDayISO = target.date.day
            render(store.snapshot)
            restoreScroll(target.date.origin)
        } else if target.section == .songs {
            let restore = SongsVisitRestore(
                query: target.songsQuery,
                sort: target.songsSort,
                selectionID: target.songsSelectionID,
                scrollY: target.songsScrollY
            )
            if let songs = songsView, songs.explorer.archive != nil {
                pendingSongsVisitRestore = nil
                applySongsVisitRestore(restore, to: songs)
            } else {
                pendingSongsVisitRestore = restore
                if let songs = songsView {
                    if let sort = restore.sort { songs.explorer.setSort(sort) }
                    if let query = restore.query { songs.explorer.setSearchQuery(query) }
                }
            }
        } else if target.section == .artists, let artists = artistsView {
            if let sort = target.artistsSort { artists.store.setSort(sort) }
            if let query = target.artistsQuery { artists.store.setQuery(query) }
        } else if target.section == .albums, let albums = albumsView {
            if let sort = target.albumsSort { albums.store.setSort(sort) }
            if let query = target.albumsQuery { albums.store.setQuery(query) }
        } else if target.section == .eras, let eras = erasView {
            if let index = target.erasSelectedIndex {
                eras.selectEra(at: index, animated: false, notify: false)
            }
            restoreVerticalScroll(eras.scrollView, y: target.erasScrollY)
        } else if target.section == .insights, let insights = insightsView {
            if let periodKey = target.insightsPeriodKey {
                insights.selectPeriod(key: periodKey)
            }
            if insights.selectedKindFilter != target.insightsFilter {
                insights.setKindFilter(target.insightsFilter)
            }
            restoreVerticalScroll(insights.scrollView, y: target.insightsScrollY)
        } else if target.section == .statistics, let stats = statisticsView {
            if let periodKey = target.statisticsPeriodKey {
                stats.selectPeriod(key: periodKey)
            }
            restoreVerticalScroll(stats.scrollView, y: target.statisticsScrollY)
        } else if target.section == .replay, let replay = replayView as? ReplayView {
            if let periodKey = target.replayPeriodKey, !periodKey.isEmpty {
                replay.selectPeriod(periodKey, animated: false)
            }
        } else if target.section == .discovery, let discovery = discoveryView {
            if let query = target.discoveryQuery {
                discovery.setSearchQuery(query)
            }
            if let seedID = target.discoverySeedID, discovery.selectedSeedID != seedID {
                discovery.selectSeed(id: seedID)
            }
            restoreVerticalScroll(discovery.scrollView, y: target.discoveryScrollY)
        } else if target.section == .library, let library = libraryView {
            restoreVerticalScroll(library.scrollView, y: target.libraryScrollY)
        }
        musicDetailCoordinator.restore(target.music)
        saveSessionState()
        return true
    }

    func discardForwardDates() {
        if !restoringVisit {
            nextSections.removeAll()
            forwardOrder.removeAll()
            forwardRankings = nil
        }
        forwardDates.removeAll()
        musicDetailCoordinator.discardForwardRoutes()
    }

    private var currentDateDestination: DateDestination {
        DateDestination(navigation: periodNavigation, period: store.period,
                        day: selectedDayISO, origin: scrollView.contentView.bounds.origin)
    }

    @discardableResult
    func stepForward() -> Bool {
        guard !musicDetailCoordinator.isVisible, currentSection == .overview || currentSection == .years,
              let next = forwardDates.popLast() else { return false }
        periodNavigation = next.navigation
        if let period = next.period { store.selectPeriod(period) }
        selectedDayISO = next.day
        render(store.snapshot)
        restoreScroll(next.origin)
        saveSessionState()
        return true
    }

    private var overviewScrollOrigin = NSPoint.zero
    private var yearScrollOrigin = NSPoint.zero

    private func restoreScroll(_ origin: NSPoint) {
        scrollView.layoutSubtreeIfNeeded()
        scrollDocument.scroll(origin)
    }

    func drillIntoYear(_ year: Int) {
        discardForwardDates()
        guard let period = ListeningPeriod.year(year, in: store) else { return }
        let fromOverview = currentSection == .overview && store.period == nil
        if fromOverview {
            captureOverviewContextIfNeeded()
            overviewScrollOrigin = scrollView.contentView.bounds.origin
        }
        periodNavigation.beginYearDrill(fromOverview: fromOverview)
        selectedDayISO = nil
        store.selectPeriod(period)
        render(store.snapshot)
        restoreScroll(.zero)
        saveSessionState()
    }

    func drillIntoMonth(year: Int, month: Int, selectDayISO: String? = nil) {
        discardForwardDates()
        guard let monthPeriod = ListeningPeriod.month(year: year, month: month, in: store) else { return }
        let existingYear = store.period?.kind == .year ? store.period : nil
        if existingYear != nil {
            yearScrollOrigin = scrollView.contentView.bounds.origin
        } else if store.period == nil && currentSection == .overview {
            captureOverviewContextIfNeeded()
            overviewScrollOrigin = scrollView.contentView.bounds.origin
            periodNavigation.beginYearDrill(fromOverview: true)
        }
        if store.period != nil || currentSection != .overview {
            periodNavigation.recordMonthDrill(existingYearPeriod: existingYear, targetYear: year) {
                ListeningPeriod.year(year, in: store)
            }
        }
        selectedDayISO = selectDayISO
        store.selectPeriod(monthPeriod)
        render(store.snapshot)
        restoreScroll(.zero)
        if let selectDayISO, selectDay(selectDayISO) {
            scrollView.layoutSubtreeIfNeeded()
            dayDetailView.scrollToVisible(NSRect(x: 0, y: 0, width: 1, height: min(260, dayDetailView.bounds.height)))
        }
        saveSessionState()
    }

    /// Clears a selected day first, then steps back from a drilled month or an
    /// Overview year. Escape, the period back button and the calendar all share
    /// this ordered back stack.
    @discardableResult
    func stepBack() -> Bool {
        if let expandedKind = homeRankings.expanded {
            let query = homeRankings.expandedQuery
            if homeRankings.collapseIfNeeded() {
                forwardRankings = (expandedKind, query)
                forwardOrder.append(.rankings)
                updateHistoryButtons()
                return true
            }
        }
        if selectedDayISO != nil {
            forwardDates.append(currentDateDestination)
            forwardOrder.append(.date)
            return clearSelectedDay()
        }
        return stepBackFromDrilledPeriod()
    }

    @objc func periodBackAction(_ sender: Any?) {
        _ = stepBack()
    }

    /// Returns true when an active drilled period was left.
    @discardableResult
    func stepBackFromDrilledPeriod() -> Bool {
        let previous = currentDateDestination
        guard let destination = periodNavigation.stepBack() else { return false }
        forwardDates.append(previous)
        forwardOrder.append(.date)
        switch destination {
        case .parent(let parent):
            store.selectPeriod(parent)
        case .overview:
            restoreOverviewContext()
        }
        render(store.snapshot)
        restoreScroll(destination == .overview ? overviewScrollOrigin : yearScrollOrigin)
        saveSessionState()
        return true
    }

    func updateYearCalendar(for s: DashboardSnapshot) {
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
            yearPeriod = periodNavigation.drilledParentPeriod
                ?? ListeningPeriod.year(activePeriod.startYear, in: store)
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
        cancelSectionLoads()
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
        sectionLoader.invalidateErasAndReplay()
        // Drop cached Eras/Insights/Replay state and detach their views so
        // invalidated in-flight loads cannot remount stale content.
        erasView = nil
        insightsView = nil
        insightsNeedsRetry = false
        replayView = nil
        activeReplayInitialPeriod = nil
        pendingReplayPeriod = nil
        for host in [erasHost, insightsHost, replayHost] {
            if let host, let constraints = sectionHostConstraints.removeValue(forKey: ObjectIdentifier(host)) {
                NSLayoutConstraint.deactivate(constraints)
            }
            for view in host?.subviews ?? [] { view.removeFromSuperview() }
        }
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

    // MARK: - Footer actions (never alter navigation history)

    // MARK: - Unified top bar helpers

    func populateTopBarDateMenu(_ button: NSPopUpButton) {
        let menu = button.menu ?? NSMenu()
        while menu.numberOfItems > 1 {
            menu.removeItem(at: 1)
        }
        let all = NSMenuItem(title: "All Time", action: #selector(chooseDateRange(_:)), keyEquivalent: "")
        all.target = self
        all.tag = TimeRange.allTime.rawValue
        menu.addItem(all)
        for period in ListeningPeriod.years(in: store).reversed() {
            let item = NSMenuItem(title: period.title, action: #selector(chooseHomeYear(_:)), keyEquivalent: "")
            item.representedObject = period
            item.target = self
            item.tag = period.startYear
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for range in [TimeRange.days7, .days30, .days90, .custom] {
            let title = range == .custom ? "Custom Days…" : "Last " + range.label
            let item = NSMenuItem(title: title, action: #selector(chooseDateRange(_:)), keyEquivalent: "")
            item.tag = range.rawValue
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let calendar = NSMenuItem(title: "Browse Calendar…", action: #selector(browseCalendar), keyEquivalent: "")
        calendar.target = self
        calendar.tag = -1
        menu.addItem(calendar)
    }

    func presentTopBarFilterMenu(from anchor: NSButton) {
        let menu = NSMenu(title: "View & Filters")

        // Filter by Artist submenu (top 20 artists in current snapshot + active selection)
        let artistSubmenu = NSMenu(title: "Filter by Artist")
        let allArtists = NSMenuItem(title: "All Artists", action: #selector(clearArtistAction(_:)), keyEquivalent: "")
        allArtists.target = self
        allArtists.state = (store.selectedArtistIndex == nil && !store.snapshot.selectedArtistIsUnknown) ? .on : .off
        artistSubmenu.addItem(allArtists)
        let snapshotArtists = store.snapshot.rankedArtists.filter { !$0.isUnknown }
        var shownIndices = Set<Int>()
        if !snapshotArtists.isEmpty {
            artistSubmenu.addItem(.separator())
            for artist in snapshotArtists.prefix(20) {
                let item = NSMenuItem(title: artist.name, action: #selector(chooseTopBarArtist(_:)), keyEquivalent: "")
                item.target = self
                item.tag = artist.index
                item.state = store.selectedArtistIndex == artist.index ? .on : .off
                artistSubmenu.addItem(item)
                shownIndices.insert(artist.index)
            }
        }
        if let selected = store.selectedArtistIndex, !shownIndices.contains(selected),
           store.artistNames.indices.contains(selected) {
            artistSubmenu.addItem(.separator())
            let item = NSMenuItem(title: store.artistNames[selected], action: #selector(chooseTopBarArtist(_:)), keyEquivalent: "")
            item.target = self
            item.tag = selected
            item.state = .on
            artistSubmenu.addItem(item)
        }
        let artistMenuItem = NSMenuItem(title: "Filter by Artist", action: nil, keyEquivalent: "")
        artistMenuItem.submenu = artistSubmenu
        menu.addItem(artistMenuItem)

        if store.selectedArtistIndex != nil || store.snapshot.selectedArtistIsUnknown {
            let clear = NSMenuItem(title: "Clear Artist Filter", action: #selector(clearArtistAction(_:)), keyEquivalent: "")
            clear.target = self
            menu.addItem(clear)
        }

        menu.addItem(.separator())
        let trimItem = NSMenuItem(title: "Trim Empty Leading Years", action: #selector(toggleTrimLeadingYearsAction), keyEquivalent: "")
        trimItem.target = self
        trimItem.state = homeChartsPair.trimLeadingSparse ? .on : .off
        menu.addItem(trimItem)

        let reset = NSMenuItem(title: "Reset View", action: #selector(resetAction(_:)), keyEquivalent: "")
        reset.target = self
        reset.isEnabled = isResetAvailable
        menu.addItem(reset)

        menu.addItem(.separator())
        let sidebarTitle = navigation.isSidebarCollapsed ? "Show Sidebar" : "Hide Sidebar"
        let toggle = NSMenuItem(title: sidebarTitle, action: #selector(toggleSidebarMenuAction), keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }

    @objc private func chooseTopBarArtist(_ item: NSMenuItem) {
        let index = item.tag
        if currentSection != .overview && currentSection != .years {
            navigation.select(.overview)
        }
        toggleArtist(index: index)
    }

    @objc private func toggleTrimLeadingYearsAction() {
        homeChartsPair.toggleTrimLeadingSparse()
    }

    @objc private func toggleSidebarMenuAction() {
        toggleSidebar()
    }

    @objc func openSettingsFromSidebar() {
        if let onShowSettings {
            onShowSettings()
            return
        }
        NSApp.sendAction(#selector(AppDelegate.showSettings(_:)), to: NSApp.delegate, from: navigation.settingsButton)
    }

    // MARK: - Settings integration

    @objc func appSettingsDidChange(_ notification: Notification) {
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
    func handleEscape() -> Bool {
        if musicDetailCoordinator.handleBack() {
            return true
        }
        if currentSection != .overview && currentSection != .years {
            if !traverseSections(forward: false) {
                navigation.select(.overview)
            }
            return true
        }
        if stepBack() {
            return true
        }
        return clearArtistFilter()
    }

    // MARK: - All-history music detail

    func makeMusicOrigin() -> MusicOriginState {
        MusicOriginState(
            section: currentSection,
            timeRange: store.selectedRange,
            customDayCount: store.customDayCount,
            artistFilter: store.snapshot.selectedArtist,
            selectedDayISO: selectedDayISO,
            scrollY: Double(scrollView.contentView.bounds.origin.y)
        )
    }

    func currentMusicDetailScope() -> MusicDetailScope {
        guard currentSection == .overview || currentSection == .years else {
            return .allTime
        }
        let s = store.snapshot
        if let iso = selectedDayISO, let civil = CivilDate.parseISO(iso) {
            return MusicDetailScope(
                kind: .dayRange(startISO: iso, endISO: iso),
                label: civil.monthDayYear
            )
        }
        if let period = effectiveHomePeriod(for: s) {
            switch period.kind {
            case .year:
                return MusicDetailScope(kind: .year(period.startYear), label: period.title)
            case .month:
                return MusicDetailScope(kind: .month(period.startYear, period.startMonth), label: period.title)
            case .era:
                let start = CivilDate.fromDayNumber(period.days.lowerBound).isoString
                let end = CivilDate.fromDayNumber(period.days.upperBound).isoString
                return MusicDetailScope(kind: .dayRange(startISO: start, endISO: end), label: period.title)
            }
        }
        if s.range == .allTime {
            return .allTime
        }
        let start = CivilDate.fromDayNumber(s.windowStartDayNumber).isoString
        let end = CivilDate.fromDayNumber(s.endDayNumber).isoString
        let label: String
        switch s.range {
        case .days7: label = "Last 7 days"
        case .days30: label = "Last 30 days"
        case .days90: label = "Last 90 days"
        case .custom:
            let days = max(1, s.endDayNumber - s.windowStartDayNumber + 1)
            label = "Last \(days) days"
        case .allTime: label = "All Time"
        }
        return MusicDetailScope(kind: .dayRange(startISO: start, endISO: end), label: label)
    }

    /// Opens a detail route in the inspector sidebar scoped to the active period.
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

    func applyPendingSongsActionIfReady() {
        guard let songs = songsView, songs.explorer.archive != nil else { return }
        if let action = pendingSongsAction {
            pendingSongsAction = nil
            pendingSongsVisitRestore = nil
            songs.select(songID: action.songID, query: action.query)
        } else if let restore = pendingSongsVisitRestore {
            pendingSongsVisitRestore = nil
            applySongsVisitRestore(restore, to: songs)
        }
    }

    private func applySongsVisitRestore(_ restore: SongsVisitRestore, to songs: SongsView) {
        if let sort = restore.sort { songs.explorer.setSort(sort) }
        if let query = restore.query { songs.explorer.setSearchQuery(query) }
        if let id = restore.selectionID { songs.explorer.selectSong(id: id) }
        if let scrollY = restore.scrollY {
            songs.layoutSubtreeIfNeeded()
            let clip = songs.scrollView.contentView
            clip.setBoundsOrigin(NSPoint(x: 0, y: scrollY))
            songs.scrollView.reflectScrolledClipView(clip)
        }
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
