import AppKit

final class DashboardWindowController: NSWindowController, NSWindowDelegate {
    let store: DashboardStore
    let session: DashboardSessionCoordinator
    let settings: AppSettings
    private let launchedAfterImport: Bool
    /// Overrides system Reduce Motion for deterministic tests or previews.
    var reduceMotionOverride: Bool?
    private var hasPerformedImportExpandMorph = false
    private(set) var isImportMorphAnimating = false
    private static let importMorphAnimationKey = "motion.importMorph"
    var didBuildDashboard = false
    /// Navigation history state for period drills, date/rankings/section stacks.
    var navigationRouter = DashboardNavigationRouter()
    /// Overview's own range and artist filter survive switching into Explore
    /// sections and period contexts (Years). Only an explicit Reset / ⌘0 clears them.
    var periodNavigation: PeriodNavigationState {
        get { navigationRouter.periodNavigation }
        set { navigationRouter.periodNavigation = newValue }
    }
    let homeHeaderView = HomeHeaderView()
    let homeMetricsRow = HomeMetricsRow(frame: .zero)
    let homeChartsPair = HomeChartsPairView(frame: .zero)
    let homeRankings = HomeRankings(frame: .zero)
    let homePlaylistsView = HomePlaylistsView(frame: .zero)
    var homeLibraryInsights: LibraryInsights?
    var hasLoadedHomeLibrary = false
    let homeDatabaseCoordinator = HomeDatabaseCoordinator()
    private(set) lazy var breakdownSection = makeBreakdownSection()
    var breakdownSplitView: BreakdownSplitView?
    var homeSongsArchive: SongsArchive?
    var homeSongScopeIndex: [HomeSongScope: HomeSongScopeStats] = [:]
    var homeStatsArchive: StatisticsArchive?
    var calendarNeedsRefresh = false
    var homeOnlyViews: [NSView] = []
    weak var mainStackRef: NSStackView?
    var mainStackTopConstraint: NSLayoutConstraint?
    var mainStackBottomConstraint: NSLayoutConstraint?

    var unifiedTopBar: UnifiedTopBarView?

    let latestYear: ListeningPeriod?
    var homeYear: ListeningPeriod?
    var showingHomeYear = false

    // Physical scrollable Metal Calendar journal.
    let calendarJournalView = CalendarJournalView()

    // Genre section
    let genreSubtitleLabel = NSTextField(labelWithString: "")
    let genreRowsStack = NSStackView()
    let genreNoteBox = LayerSurfaceView()
    let genreNoteLabel = NSTextField(wrappingLabelWithString: "")
    var genreRowViews: [GenreRowView] = []

    // Menu hook to keep Reset menu item enabled state synced
    weak var resetMenuItem: NSMenuItem? {
        didSet { updateResetControlState() }
    }
    var onShowSettings: (() -> Void)?
    var customRangePopover: NSPopover?
    var customRangeController: CustomRangePopoverController?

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
        }
        return !store.isDefaultState || selectedDayISO != nil
    }

    // Selected day ISO (inspected inside CalendarJournalView's docked Day Inspector drawer)
    var selectedDayISO: String?
    var dayDetailArchive: DayDetailArchive?
    var usesSynchronousDayArchive = false
    var usesSynchronousHomeDatabase = false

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

    // Background preloads so opening Songs never blocks UI.
    var usesSynchronousStatisticsCapture = false
    let preloads = DashboardPreloadCoordinator()
    let sectionLoader = DashboardSectionLoader()
    lazy var covers: CoverLibrary? = CoverLibrary(sourcePath: store.sourcePath)
    var artworkCatalog: ArtworkCatalogIndex?

    var currentSection: HistorySection = .overview
    var songsView: SongsView?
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
    var calendarHost: NSView?
    var songsHost: NSView?
    var libraryHost: NSView?
    var artistsHost: NSView?
    var albumsHost: NSView?
    var sectionHostConstraints: [ObjectIdentifier: [NSLayoutConstraint]] = [:]
    var dashboardConstraints: [NSLayoutConstraint] = []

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
        session = DashboardSessionCoordinator(store: sessionStore)
        self.settings = settings
        self.launchedAfterImport = afterImport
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
        window.backgroundColor = .clear
        window.isOpaque = false
        DarkAppearance.apply(to: window)
        window.isReleasedWhenClosed = false
        NativeChrome.configureWindow(window)
        let initialContentFrame = window.contentView?.frame
            ?? NSRect(origin: .zero, size: window.frame.size)
        let appearanceRoot = LayerSurfaceView()
        appearanceRoot.backgroundColorProvider = { Theme.canvas }
        appearanceRoot.autoresizingMask = [.width, .height]
        window.contentView = appearanceRoot
        appearanceRoot.frame = initialContentFrame
        window.center()

        super.init(window: window)

        if let savedFrame = session.savedFrame {
            let clamped = SessionFrameClamp.resolve(
                saved: savedFrame,
                visibleFrames: NSScreen.screens.map(\.visibleFrame)
            )
            window.setFrame(clamped, display: false)
        }

        periodNavigation.captureOverview(range: store.selectedRange, customDays: store.customDayCount, artistIndex: store.selectedArtistIndex)

        configureMusicDetail()
        configureNavigation(in: window)

        if let error = store.loadError {
            buildErrorUI(message: error)
        } else {
            buildDashboardUI()
            didBuildDashboard = true
            restoreSessionState(afterImport: afterImport)
            render(store.snapshot)
            startBackgroundPreloads()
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

    // MARK: - Import → Home expand-morph

    override func showWindow(_ sender: Any?) {
        guard launchedAfterImport, !hasPerformedImportExpandMorph, let window else {
            super.showWindow(sender)
            return
        }
        hasPerformedImportExpandMorph = true
        guard !Motion.reducedMotion(reduceMotionOverride) else {
            window.alphaValue = 1
            window.contentView?.layer?.removeAnimation(forKey: Self.importMorphAnimationKey)
            super.showWindow(sender)
            return
        }
        let finalFrame = window.frame
        let startFrame = Self.importMorphStartFrame(from: finalFrame)
        isImportMorphAnimating = true
        window.alphaValue = 0
        window.setFrame(startFrame, display: false)
        super.showWindow(sender)
        if let contentView = window.contentView {
            if contentView.layer == nil { contentView.wantsLayer = true }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = Motion.softFadeFrom
            fade.toValue = 1
            fade.duration = Motion.emphasis
            fade.timingFunction = Motion.timingFunction(.enter)
            contentView.layer?.add(fade, forKey: Self.importMorphAnimationKey)
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Motion.emphasis
            context.timingFunction = Motion.timingFunction(.enter)
            window.animator().setFrame(finalFrame, display: true)
            window.animator().alphaValue = 1
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isImportMorphAnimating = false
                self.revealOpeningCharts()
                if let window = self.window {
                    window.setFrame(finalFrame, display: true)
                    window.alphaValue = 1
                    window.contentView?.layer?.removeAnimation(forKey: Self.importMorphAnimationKey)
                }
                self.saveSessionState()
            }
        })
    }

    /// Inset start frame for the window's expand-morph reveal, centered on its final frame.
    static func importMorphStartFrame(from finalFrame: NSRect, scale: CGFloat = 0.86) -> NSRect {
        let width = finalFrame.width * scale
        let height = finalFrame.height * scale
        return NSRect(
            x: finalFrame.midX - width * 0.5,
            y: finalFrame.midY - height * 0.5,
            width: width,
            height: height
        )
    }

    var importMorphAnimationForTesting: CAAnimation? {
        window?.contentView?.layer?.animation(forKey: Self.importMorphAnimationKey)
    }

    @objc func appDidResignActive(_ notification: Notification) {
        saveSessionState()
    }

    func windowDidMove(_ notification: Notification) {
        saveSessionState(frameOnly: true)
    }

    func windowDidResize(_ notification: Notification) {
        updateHomeResponsiveSpacing()
        updateMusicInspectorLayout()
        saveSessionState(frameOnly: true)
    }

    func windowWillClose(_ notification: Notification) {
        isImportMorphAnimating = false
        saveSessionState()
    }

    /// Applies the fixed dark layer colors once after the window hierarchy exists.
    func applyInitialDarkAppearance() {
        guard let window else { return }
        window.backgroundColor = .clear
        (window.contentView as? LayerSurfaceView)?.applyAppearance()
        if detailContainer.layer != nil {
            detailContainer.setLayerBackground(Theme.canvas)
        }
        if musicDetailHost.layer != nil {
            musicDetailHost.setLayerBackground(Theme.canvas)
        }
        if genreNoteBox.layer != nil {
            genreNoteBox.setLayerBackground(Theme.surfaceSubtle.withAlphaComponent(0.75))
        }
        navigation.refreshAppearance()
        unifiedTopBar?.refreshAppearance()
        homeHeaderView.refreshAppearance()
        calendarJournalView.refreshAppearance()
        songsView?.refreshAppearance()
        artistsView?.refreshAppearance()
        albumsView?.refreshAppearance()
        musicDetailCoordinator.refreshAppearance()
        homeChartsPair.refreshAppearance()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func revealOpeningCharts() {
        guard currentSection == .overview, !Motion.reducedMotion(reduceMotionOverride) else { return }
        homeChartsPair.revealOnOpen()
    }

    func dashboardDidOpen() {
        if !isImportMorphAnimating { revealOpeningCharts() }
        if launchedAfterImport {
            Motion.pulse(detailContainer, duration: Motion.emphasis)
            saveSessionState()
        }
        scheduleTier1ArtworkPrefetch()
        scheduleTier2ArtworkPrefetch()
    }

    // MARK: - Settings integration

    @objc func appSettingsDidChange(_ notification: Notification) {
        guard let changed = notification.object as? AppSettings, changed === AppSettings.shared else { return }
        let range = changed.defaultRange
        guard store.selectedRange != range || store.period != nil else { return }
        if currentSection == .overview || currentSection == .years {
            setRange(range)
        } else {
            store.setRange(range)
            saveSessionState()
        }
    }
}
