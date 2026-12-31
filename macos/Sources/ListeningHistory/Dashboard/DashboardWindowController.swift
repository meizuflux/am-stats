import AppKit

@MainActor
private final class ImportAnimationCompletionGate {
    private var continuation: CheckedContinuation<Bool, Never>?
    private var fallbackTimer: Timer?
    private var finished = false

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func scheduleFallback(after delay: TimeInterval) {
        fallbackTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finish(timedOut: true)
            }
        }
    }

    func finish(timedOut: Bool) {
        guard !finished else { return }
        finished = true
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(returning: timedOut)
    }
}

final class DashboardWindowController: NSWindowController, NSWindowDelegate {
    let store: DashboardStore
    let session: DashboardSessionCoordinator
    let settings: AppSettings
    private let launchedAfterImport: Bool
    /// Overrides system Reduce Motion for deterministic tests or previews.
    var reduceMotionOverride: Bool?
    /// Test seam for shortening the import reveal animation; nil keeps production timings.
    var importMorphDuration: TimeInterval?
    /// Test seam fired after the import reveal completes and retires the Ready window.
    var onImportMorphFinished: (() -> Void)?
    private(set) var isImportMorphAnimating = false
    var didBuildDashboard = false
    var navigationRouter = DashboardNavigationRouter()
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
    var musicDetailPreloadGate: Task<Void, Never>?
    var musicDetailSettingsObserver: NSObjectProtocol?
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
    let playlistDetailPanel = PlaylistDetailPanel()
    let inspectorLayout = MusicInspectorLayoutState()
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
            contentRect: NSRect(origin: .zero, size: SessionFrameClamp.defaultSize),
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

        if afterImport, let screen = NSScreen.main ?? window.screen {
            // Start a fresh import on the active screen, independent of the last session.
            let frame = SessionFrameClamp.resolve(saved: nil, visibleFrames: [screen.visibleFrame])
            window.setFrame(frame, display: false)
        } else if let savedFrame = session.savedFrame {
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


    private func runImportAnimationGroup(
        duration: TimeInterval,
        animations: @escaping (NSAnimationContext) -> Void
    ) async -> Bool {
        let timeout = max(0, duration) + 0.25
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let gate = ImportAnimationCompletionGate(continuation)
            gate.scheduleFallback(after: timeout)
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = duration
                animations(context)
            }, completionHandler: {
                Task { @MainActor in gate.finish(timedOut: false) }
            })
        }
    }

    func showDashboard(replacing previous: NSWindow?) {
        guard launchedAfterImport, let window, let previous, previous.isVisible,
              !Motion.reducedMotion(reduceMotionOverride) else {
            showWindow(nil)
            previous?.close()
            return
        }

        // Grow the live Ready window. Keep Overview at its final size so
        // its charts never cross the breakpoint for stacked layouts.
        window.contentView?.layoutSubtreeIfNeeded()
        isImportMorphAnimating = true
        previous.ignoresMouseEvents = true
        previous.animationBehavior = .none
        let behavior = window.animationBehavior
        window.animationBehavior = .none
        window.alphaValue = 0
        showWindow(nil)
        window.animationBehavior = behavior

        Task { @MainActor in
            defer { previous.close() }
            guard isImportMorphAnimating else { return }

            if previous.frame != window.frame, previous.screen == window.screen,
               !previous.styleMask.contains(.fullScreen) {
                let timedOut = await runImportAnimationGroup(duration: importMorphDuration ?? 0.38) { context in
                    context.timingFunction = Motion.timingFunction(.standard)
                    previous.animator().setFrame(window.frame, display: true)
                    // Recede into the opaque canvas as the edges expand.
                    context.timingFunction = Motion.timingFunction(.exit)
                    previous.contentView?.animator().alphaValue = 0.35
                }
                guard isImportMorphAnimating else { return }
                if timedOut {
                    previous.setFrame(window.frame, display: true)
                    previous.contentView?.alphaValue = 0.35
                }
            }

            revealOverview()
            let timedOut = await runImportAnimationGroup(duration: importMorphDuration ?? Motion.emphasis) { context in
                context.timingFunction = Motion.timingFunction(.enter)
                window.animator().alphaValue = 1
                // Keep matching frames opaque underneath to avoid a desktop flash.
                if previous.frame != window.frame {
                    previous.animator().alphaValue = 0
                }
            }
            guard isImportMorphAnimating else { return }
            if timedOut {
                window.alphaValue = 1
                if previous.frame != window.frame {
                    previous.alphaValue = 0
                }
            }
            isImportMorphAnimating = false
            saveSessionState()
            onImportMorphFinished?()
        }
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
        homeChartsPair.finishOpening()
        isImportMorphAnimating = false
        unregisterMusicDetailSettingsObserver()
        saveSessionState()
    }

    private func unregisterMusicDetailSettingsObserver() {
        if let musicDetailSettingsObserver {
            NotificationCenter.default.removeObserver(musicDetailSettingsObserver)
            self.musicDetailSettingsObserver = nil
        }
        musicDetailPreloadGate?.cancel()
        musicDetailPreloadGate = nil
    }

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
        // Window controllers are released on the main thread; assumeIsolated
        // lets deinit unregister the block-based settings observer, which
        // removeObserver(self) alone does not remove.
        MainActor.assumeIsolated {
            unregisterMusicDetailSettingsObserver()
        }
        NotificationCenter.default.removeObserver(self)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func revealOverview() {
        guard currentSection == .overview, !Motion.reducedMotion(reduceMotionOverride) else { return }
        // Move only the presentation layers. Scrolling and layout stay at rest.
        let sections: [NSView] = [homeMetricsRow, homeChartsPair, homeRankings, breakdownSection]
        let start = CACurrentMediaTime()
        for (index, section) in sections.enumerated() where !section.isHidden {
            section.wantsLayer = true
            guard let layer = section.layer else { continue }
            let lift = CABasicAnimation(keyPath: "position.y")
            lift.isAdditive = true
            lift.fromValue = layer.superlayer?.isGeometryFlipped == true ? 14 : -14
            lift.toValue = 0
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            let entrance = CAAnimationGroup()
            entrance.animations = [lift, fade]
            entrance.duration = 0.46
            lift.duration = entrance.duration
            fade.duration = entrance.duration
            entrance.beginTime = layer.convertTime(start, from: nil) + Double(index) * 0.08
            entrance.fillMode = .backwards
            entrance.timingFunction = Motion.timingFunction(.enter)
            layer.add(entrance, forKey: "home.entrance")
        }
        homeChartsPair.revealOnOpen()
    }

    func dashboardDidOpen() {
        if !isImportMorphAnimating { revealOverview() }
        if launchedAfterImport { saveSessionState() }
        scheduleTier1ArtworkPrefetch()
        scheduleTier2ArtworkPrefetch()
    }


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
