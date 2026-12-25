import AppKit

/// Lean router/shell hosting the active Music Detail page view (`SongDetailPageView`
/// or `ArtistAlbumDetailPageView`). Only the active page is mounted inside the
/// scroll container, eliminating the hidden parallel view hierarchy and
/// proxy button wiring.
///
/// Navigation and origin restoration are owned by `MusicNavigationModel` and the
/// hosting controller through the callbacks below. Artwork is loaded through
/// `CoverLibrary`/`AlbumArtView` (local first, optional remote fallback); artwork
/// resolution never decides which entity is displayed.
final class MusicDetailView: NSView {
    let scrollView = NSScrollView()
    let document = FlippedView()
    let contentStack = NSStackView()

    let songPageView = SongDetailPageView()
    let entityPageView = ArtistAlbumDetailPageView()

    private(set) var isShowingSongPage = false
    private(set) var index: MusicDetailIndex?
    private(set) var currentRoute: MusicRoute?
    private(set) var currentPage: MusicDetailPage?
    private(set) var canGoBack = false
    private(set) var activeScope: MusicDetailScope = .allTime
    private(set) var originScope: MusicDetailScope = .allTime

    var canPop = false
    var isSidebarMode = false {
        didSet {
            guard oldValue != isSidebarMode else { return }
            applySidebarMode()
        }
    }

    var onBack: (() -> Void)? {
        didSet { wireCallbacks() }
    }
    var onClose: (() -> Void)? {
        didSet { wireCallbacks() }
    }
    var onNavigate: ((MusicRoute) -> Void)? {
        didSet { wireCallbacks() }
    }
    var onOpenSongs: ((MusicSongsAction) -> Void)? {
        didSet { wireCallbacks() }
    }
    var onExploreMore: (() -> Void)? {
        didSet { wireCallbacks() }
    }
    var onReturnToScope: (() -> Void)?

    var covers: CoverLibrary? {
        didSet {
            guard oldValue !== covers else { return }
            if let page = currentPage {
                display(page: page, route: currentRoute, canGoBack: canGoBack)
            }
        }
    }

    // Active-page convenience accessors — always point to real, visible controls.
    var activePageView: NSView { isShowingSongPage ? songPageView : entityPageView }
    var backButton: NSButton { isShowingSongPage ? songPageView.backButton : entityPageView.backButton }
    var navigationButtons: [MusicLinkButton] { isShowingSongPage ? songPageView.navigationButtons : entityPageView.navigationButtons }
    var candidateButtons: [MusicLinkButton] { isShowingSongPage ? [] : entityPageView.candidateButtons }
    var actionButtons: [MusicLinkButton] { isShowingSongPage ? songPageView.actionButtons : entityPageView.actionButtons }
    var displayedTitle: String { isShowingSongPage ? songPageView.displayedTitle : entityPageView.titleLabel.stringValue }

    let sourcePath: String?
    private var coverageText = ""
    private var coverageToolTip: String?

    private var contentTopConstraint: NSLayoutConstraint?
    private var contentBottomConstraint: NSLayoutConstraint?
    private var contentLeadingConstraint: NSLayoutConstraint?
    private var contentTrailingConstraint: NSLayoutConstraint?
    private var contentFillConstraint: NSLayoutConstraint?

    private var behaviorExternallyProvided = false
    private var behaviorWasSet = false
    private var behaviorFileStamp: MusicDetailFileStamp?
    private var behaviorLoadGeneration = 0
    private var behaviorArchive: SongBehaviorArchive?
    private var behaviorLoadState: SongBehaviorLoadResult = .missing
    private var behaviorLoadTask: Task<Void, Never>?

    init(covers: CoverLibrary? = nil, sourcePath: String? = nil) {
        self.covers = covers
        self.sourcePath = sourcePath
        super.init(frame: .zero)
        buildShell()
        wireCallbacks()
        setActivePage(isSong: false)
    }

    convenience init(sourcePath: String?) {
        self.init(covers: CoverLibrary(sourcePath: sourcePath), sourcePath: sourcePath)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        behaviorLoadTask?.cancel()
    }

    // MARK: Shell setup

    private func buildShell() {
        wantsLayer = true
        setLayerBackground(Theme.canvas)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Music detail")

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

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 0
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(contentStack)

        let topInset = contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 20)
        let bottomInset = contentStack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -28)
        let leadingInset = contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28)
        let trailingInset = contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28)
        contentTopConstraint = topInset
        contentBottomConstraint = bottomInset
        contentLeadingConstraint = leadingInset
        contentTrailingConstraint = trailingInset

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

            topInset,
            bottomInset,
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            leadingInset,
            trailingInset,
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 1120)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = .defaultHigh
        fill.isActive = true
        contentFillConstraint = fill
        let docFill = document.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor)
        docFill.priority = .init(200)
        docFill.isActive = true
        applySidebarMode()
    }

    private func wireCallbacks() {
        let backHandler: () -> Void = { [weak self] in _ = self?.performBack() }
        let closeHandler: () -> Void = { [weak self] in self?.closePressed() }
        let navHandler: (MusicRoute) -> Void = { [weak self] route in self?.onNavigate?(route) }
        let songsHandler: (MusicSongsAction) -> Void = { [weak self] action in self?.onOpenSongs?(action) }
        let exploreHandler: () -> Void = { [weak self] in self?.onExploreMore?() }

        songPageView.onBack = backHandler
        songPageView.onClose = closeHandler
        songPageView.onNavigate = navHandler
        songPageView.onOpenSongs = songsHandler
        songPageView.onExploreMore = exploreHandler

        entityPageView.onBack = backHandler
        entityPageView.onClose = closeHandler
        entityPageView.onNavigate = navHandler
        entityPageView.onOpenSongs = songsHandler
        entityPageView.onExploreMore = exploreHandler
    }

    private func setActivePage(isSong: Bool) {
        isShowingSongPage = isSong
        let target: NSView = isSong ? songPageView : entityPageView
        let other: NSView = isSong ? entityPageView : songPageView
        if other.superview === contentStack {
            contentStack.removeArrangedSubview(other)
            other.removeFromSuperview()
        }
        if target.superview !== contentStack {
            MusicDetailUI.appendFullWidth(target, to: contentStack)
        }
    }

    private func applySidebarMode() {
        let hInset: CGFloat = isSidebarMode ? 18 : 28
        contentTopConstraint?.constant = isSidebarMode ? 14 : 20
        contentBottomConstraint?.constant = isSidebarMode ? -20 : -28
        contentLeadingConstraint?.constant = hInset
        contentTrailingConstraint?.constant = -hInset
        contentFillConstraint?.constant = -(hInset * 2)
        songPageView.isSidebarMode = isSidebarMode
        entityPageView.isSidebarMode = isSidebarMode
    }

    // MARK: Public display API

    func show(
        index: MusicDetailIndex,
        route: MusicRoute,
        scope: MusicDetailScope = .allTime,
        originScope: MusicDetailScope = .allTime,
        store: DashboardStore? = nil,
        canGoBack: Bool
    ) {
        self.index = index
        self.activeScope = scope
        self.originScope = originScope
        let dates = [index.dashboardEndDateISO, index.songsThroughISO, index.daysThroughISO].compactMap { $0 }
        if scope.isAllTime {
            var text = "All Time"
            if let last = dates.max() {
                text += " · Through " + MusicDetailUI.dateText(last)
                if let songDate = index.songsThroughISO, songDate < last {
                    text += " · Song plays through " + MusicDetailUI.dateText(songDate)
                }
            }
            coverageText = text
        } else {
            var text = scope.label
            if !scope.supportsMonthlySongCounts {
                text += " · Observed day detail"
            }
            coverageText = text
        }
        coverageToolTip = [scope.label, index.scopeLabel, MusicDetailIndex.scopeNote].joined(separator: " · ")
        entityPageView.updateCoverage(text: coverageText, toolTip: coverageToolTip)
        updateScopeBar(activeScope: scope, originScope: originScope)
        display(page: index.page(for: route, scope: scope, store: store), route: route, canGoBack: canGoBack)
    }

    func updateScopeBar(activeScope: MusicDetailScope, originScope: MusicDetailScope) {
        self.activeScope = activeScope
        self.originScope = originScope
        songPageView.updateScopeBar(activeScope: activeScope)
        entityPageView.updateScopeBar(activeScope: activeScope)
    }

    func showOptimisticPreview(route: MusicRoute, scope: MusicDetailScope, covers: CoverLibrary?) {
        self.covers = covers
        self.activeScope = scope
        self.originScope = scope
        switch route {
        case .song(let id, let title, let artist):
            setActivePage(isSong: true)
            songPageView.canPop = canPop
            songPageView.renderOptimisticPreview(
                id: id,
                title: title,
                artist: artist,
                scope: scope,
                canGoBack: canGoBack,
                covers: covers
            )
            setAccessibilityLabel(songPageView.accessibilityLabel() ?? "Song detail")
        case .artist(let name):
            setActivePage(isSong: false)
            entityPageView.renderArtistPreview(name: name, scope: scope, covers: covers)
            setAccessibilityLabel("Artist detail for \(name)")
        case .album(let title, let artist, _):
            setActivePage(isSong: false)
            entityPageView.renderAlbumPreview(title: title, artist: artist, scope: scope, covers: covers)
            setAccessibilityLabel("Album detail for \(title)")
        }
        needsLayout = true
    }

    func show(page: MusicDetailPage, route: MusicRoute? = nil, canGoBack: Bool) {
        display(page: page, route: route, canGoBack: canGoBack)
    }

    func display(page: MusicDetailPage, route: MusicRoute?, canGoBack: Bool) {
        self.currentPage = page
        self.currentRoute = route
        self.canGoBack = canGoBack

        switch page {
        case .song(let songPage):
            setActivePage(isSong: true)
            entityPageView.reset()
            songPageView.canPop = canPop
            if songPage.record != nil && activeScope.isAllTime {
                ensureBehaviorLoaded()
            }
            songPageView.render(
                page: songPage,
                activeScope: activeScope,
                canGoBack: canGoBack,
                covers: covers,
                coverageText: coverageText,
                coverageHelp: coverageToolTip,
                behaviorArchive: behaviorArchive,
                behaviorLoadState: behaviorLoadState,
                isBehaviorLoading: behaviorLoadTask != nil
            )
            setAccessibilityLabel(songPageView.accessibilityLabel() ?? "Song detail")

        case .artist(let artistPage):
            setActivePage(isSong: false)
            songPageView.reset()
            entityPageView.renderArtist(artistPage, covers: covers, canGoBack: canGoBack)
            setAccessibilityLabel(entityPageView.accessibilityLabel() ?? "Artist detail")

        case .album(let albumPage):
            setActivePage(isSong: false)
            songPageView.reset()
            entityPageView.renderAlbum(albumPage, covers: covers, canGoBack: canGoBack)
            setAccessibilityLabel(entityPageView.accessibilityLabel() ?? "Album detail")

        case .songChoices(let title, let artist, let candidates):
            setActivePage(isSong: false)
            songPageView.reset()
            entityPageView.renderSongChoices(title: title, artist: artist, candidates: candidates, canGoBack: canGoBack)
            setAccessibilityLabel(entityPageView.accessibilityLabel() ?? "Song matches")

        case .albumChoices(let title, let candidates):
            setActivePage(isSong: false)
            songPageView.reset()
            entityPageView.renderAlbumChoices(title: title, candidates: candidates, canGoBack: canGoBack)
            setAccessibilityLabel(entityPageView.accessibilityLabel() ?? "Album matches")

        case .unavailable(let unavailable):
            setActivePage(isSong: false)
            songPageView.reset()
            entityPageView.renderUnavailable(unavailable, canGoBack: canGoBack)
            setAccessibilityLabel(entityPageView.accessibilityLabel() ?? "Unavailable")
        }
        needsLayout = true
    }

    // MARK: Async song behavior loading

    /// Cancels an in-flight `song_behavior.json` load. If the load had not yet
    /// completed, resets the stamp latch so reopening the song page retries.
    func cancelPendingBehaviorLoad() {
        let hadInFlight = behaviorLoadTask != nil
        behaviorLoadGeneration &+= 1
        behaviorLoadTask?.cancel()
        behaviorLoadTask = nil
        if hadInFlight {
            behaviorWasSet = false
            behaviorFileStamp = nil
        }
    }

    /// Optional behavior payload supplied by the host after loading
    /// `song_behavior.json` off-main. When omitted and `sourcePath` is set, the
    /// view loads it lazily for the song page.
    func setBehavior(archive: SongBehaviorArchive?, loadState: SongBehaviorLoadResult) {
        cancelPendingBehaviorLoad()
        behaviorExternallyProvided = true
        behaviorWasSet = true
        behaviorFileStamp = nil
        behaviorArchive = archive
        behaviorLoadState = loadState
        if let page = currentPage {
            display(page: page, route: currentRoute, canGoBack: canGoBack)
        }
    }

    private func ensureBehaviorLoaded() {
        guard !behaviorExternallyProvided else { return }
        guard let sourcePath, URL(fileURLWithPath: sourcePath).lastPathComponent == "dashboard.json" else {
            behaviorWasSet = true
            behaviorFileStamp = nil
            behaviorArchive = nil
            behaviorLoadState = .missing
            return
        }
        let currentStamp = SongBehaviorArchive.siblingURL(beside: sourcePath)
            .flatMap { MusicDetailFileStamp(path: $0.path) }
        if behaviorWasSet, currentStamp == behaviorFileStamp {
            return
        }
        cancelPendingBehaviorLoad()
        behaviorWasSet = true
        behaviorFileStamp = currentStamp
        behaviorArchive = nil
        behaviorLoadState = .missing
        guard currentStamp != nil else { return }
        let generation = behaviorLoadGeneration
        let path = sourcePath
        behaviorLoadTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                SongBehaviorArchive.load(beside: path)
            }.value
            guard !Task.isCancelled, let self, self.behaviorLoadGeneration == generation else { return }
            let latestStamp = SongBehaviorArchive.siblingURL(beside: path)
                .flatMap { MusicDetailFileStamp(path: $0.path) }
            guard latestStamp == currentStamp else {
                self.behaviorLoadTask = nil
                self.behaviorWasSet = false
                self.behaviorFileStamp = nil
                self.applyBehaviorLoadResult(.missing)
                return
            }
            self.behaviorLoadTask = nil
            self.applyBehaviorLoadResult(result)
        }
    }

    private func applyBehaviorLoadResult(_ result: SongBehaviorLoadResult) {
        behaviorLoadState = result
        if case .loaded(let archive) = result {
            behaviorArchive = archive
        } else {
            behaviorArchive = nil
        }
        if activeScope.isAllTime,
           let page = currentPage,
           case .song(let songPage) = page,
           songPage.record != nil {
            songPageView.updateBehavior(archive: behaviorArchive, loadState: behaviorLoadState)
            needsLayout = true
        }
    }

    // MARK: Appearance & keyboard

    func refreshAppearance() {
        setLayerBackground(Theme.canvas)
        songPageView.refreshAppearance()
        entityPageView.refreshAppearance()
        needsDisplay = true
    }

    override var acceptsFirstResponder: Bool { true }

    @objc func closePressed() {
        if let onClose {
            onClose()
        } else {
            _ = performBack()
        }
    }

    @objc func backPressed() {
        _ = performBack()
    }

    @discardableResult
    func performBack() -> Bool {
        guard canGoBack else { return false }
        onBack?()
        return true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, performBack() { return }
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.keyCode == 123, performBack() { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown,
           event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers == "[",
           performBack() {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if !performBack() {
            super.cancelOperation(sender)
        }
    }
}
