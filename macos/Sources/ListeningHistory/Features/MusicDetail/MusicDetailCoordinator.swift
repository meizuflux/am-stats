import AppKit

/// Owns the all-history artist, album and song detail overlay flow: route
/// navigation stack, lazy overlay view lifecycle, coalesced off-main index
/// loading with generation cancellation, Back/in-flow navigation, and source
/// responder restoration.
///
/// The hosting controller retains app-specific responsibilities (origin state
/// capture, overlay host placement, and section/Songs transitions) through
/// small explicit callbacks.
@MainActor
final class MusicDetailCoordinator {
    typealias IndexLoader = @Sendable (DashboardStore, String?) async -> MusicDetailLoadResult

    let navigation = MusicNavigationModel()
    private(set) var detailView: MusicDetailView?
    private(set) var currentIndex: MusicDetailIndex? {
        didSet { if currentIndex == nil { currentIndexKey = nil } }
    }
    /// Snapshot key `currentIndex` was built for. The synchronous fast path in
    /// `open` only trusts the index while this still matches the live key, so a
    /// re-import or a changed data scope never serves a stale index.
    private var currentIndexKey: AnyHashable?
    /// Identifies the data an index would be built from (nil when unknown).
    var snapshotKey: () -> AnyHashable? = { nil }
    private var preloadTask: Task<Void, Never>?
    private var preloadGeneration = 0

    private weak var hostView: NSView?
    private let store: DashboardStore
    private var covers: CoverLibrary?
    private let indexLoader: IndexLoader
    private let makeOrigin: () -> MusicOriginState
    private let onOpenSongs: (MusicSongsAction) -> Void
    var makeScope: () -> MusicDetailScope = { .allTime }
    private(set) var originScope: MusicDetailScope = .allTime
    private(set) var activeScope: MusicDetailScope = .allTime

    private var loadTask: Task<Void, Never>?
    private var loadGeneration = 0
    private var forwardRoutes: [(route: MusicRoute, origin: MusicOriginState?)] = []
    var onHistoryChange: (() -> Void)?
    /// Called right before a song/artist/album page takes over the host, so a
    /// sibling panel (e.g. playlist detail) can step aside.
    var onPresent: (() -> Void)?
    var onVisibilityChange: ((Bool) -> Void)?
    var isSidebarMode = false {
        didSet {
            detailView?.isSidebarMode = isSidebarMode
        }
    }
    var canGoForward: Bool { !forwardRoutes.isEmpty }
    var onCommitRoute: (() -> Void)?

    func discardForwardRoutes() {
        forwardRoutes.removeAll()
        onHistoryChange?()
    }

    var location: MusicDetailLocation {
        MusicDetailLocation(stack: navigation.stack, origin: navigation.origin, forward: forwardRoutes)
    }

    func restore(_ location: MusicDetailLocation) {
        guard let first = location.stack.first else {
            forwardRoutes = location.forward
            return
        }
        guard let index = currentIndex else {
            // Reload the detail index asynchronously when restoring after cache reset.
            guard hostView != nil else { return }
            cancelPendingLoad()
            let generation = loadGeneration
            _ = ensureDetailView()
            let store = store
            let path = store.sourcePath
            let loader = indexLoader
            let keyBefore = snapshotKey()
            loadTask = Task { [weak self] in
                let result = await loader(store, path)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.loadGeneration == generation else { return }
                    self.loadTask = nil
                    switch result {
                    case .loaded(let loadedIndex):
                        self.adopt(loadedIndex, key: self.snapshotKey() == keyBefore ? keyBefore : nil)
                        self.forwardRoutes = location.forward
                        self.capturePreviousResponder()
                        self.navigation.open(first, from: location.origin)
                        for route in location.stack.dropFirst() { self.navigation.push(route) }
                        if let route = self.navigation.current {
                            self.render(loadedIndex, route: route, canGoBack: true)
                        }
                    case .stale, .cancelled, .failed:
                        // Restoration only replays a previously committed stack;
                        // a load that did not produce an index leaves it unopened.
                        return
                    }
                }
            }
            return
        }
        forwardRoutes = location.forward
        capturePreviousResponder()
        navigation.open(first, from: location.origin)
        for route in location.stack.dropFirst() { navigation.push(route) }
        if let route = navigation.current { render(index, route: route, canGoBack: true) }
    }

    @discardableResult
    func handleForward() -> Bool {
        guard let index = currentIndex, hostView != nil,
              let next = forwardRoutes.popLast() else { return false }
        cancelPendingLoad()
        if isVisible {
            navigation.push(next.route)
        } else {
            capturePreviousResponder()
            navigation.open(next.route, from: next.origin)
        }
        render(index, route: next.route, canGoBack: true)
        return true
    }
    private weak var previousResponder: NSResponder?

    var hasCurrentIndex: Bool {
        guard currentIndex != nil else { return false }
        return currentIndexKey == snapshotKey()
    }

    private func adopt(_ index: MusicDetailIndex, key: AnyHashable?) {
        currentIndex = index
        currentIndexKey = key
    }

    /// Builds the detail index in the background at utility priority through
    /// the shared cache, so the first panel open is synchronous. A click while
    /// this runs joins the same in-flight build (the cache coalesces by key and
    /// the waiter's higher priority escalates the build) instead of starting a
    /// second one. Safe to call repeatedly; no-ops when the index is current.
    func preloadIndex() {
        guard !hasCurrentIndex else { return }
        preloadTask?.cancel()
        preloadGeneration &+= 1
        let generation = preloadGeneration
        let store = store
        let path = store.sourcePath
        let loader = indexLoader
        let keyBefore = snapshotKey()
        preloadTask = Task(priority: .utility) { [weak self] in
            let result = await loader(store, path)
            await MainActor.run {
                guard let self, self.preloadGeneration == generation else { return }
                self.preloadTask = nil
                guard case .loaded(let index) = result else { return }
                guard self.snapshotKey() == keyBefore else { return }
                self.adopt(index, key: keyBefore)
            }
        }
    }

    /// Test seam: awaits the preload started by `preloadIndex()`.
    func waitForPreloadForTesting() async {
        await preloadTask?.value
    }

    /// Logically visible: the host is shown and not in the middle of a close animation.
    var isVisible: Bool {
        guard let hostView else { return false }
        return !hostView.isHidden && !isHiding
    }

    /// Lets the hosting controller animate the host out. It must call `finish`
    /// exactly when the animation is done (immediately if it does not animate).
    /// `isVisible` is already false while the animation runs, and reopening
    /// cancels the pending hide.
    var animateHide: ((_ finish: @escaping () -> Void) -> Void)?
    private var isHiding = false
    private var hideToken = 0

    private func cancelPendingHide() {
        guard isHiding else { return }
        isHiding = false
        hideToken &+= 1
    }

    /// Stops an in-flight close animation before a sibling panel (playlist detail)
    /// takes over the host, so its pending finish cannot hide the new panel.
    func cancelHideForSiblingPanel() {
        cancelPendingHide()
    }

    init(
        store: DashboardStore,
        covers: CoverLibrary? = nil,
        hostView: NSView? = nil,
        indexLoader: @escaping IndexLoader = { store, path in
            await MusicDetailIndexCache.shared.load(store: store, beside: path)
        },
        makeOrigin: @escaping () -> MusicOriginState = { MusicOriginState() },
        onOpenSongs: @escaping (MusicSongsAction) -> Void = { _ in }
    ) {
        self.store = store
        self.covers = covers
        self.hostView = hostView
        self.indexLoader = indexLoader
        self.makeOrigin = makeOrigin
        self.onOpenSongs = onOpenSongs
    }

    deinit {
        loadTask?.cancel()
        preloadTask?.cancel()
    }

    func attach(hostView: NSView, covers: CoverLibrary? = nil) {
        self.hostView = hostView
        if let covers {
            self.covers = covers
            detailView?.covers = covers
        }
    }

    func refreshAppearance() {
        detailView?.refreshAppearance()
    }

    /// Opens a detail route in the overlay host. Requires `hostView` to be
    /// attached (via `init` or `attach(hostView:covers:)`); when unattached,
    /// this is a safe no-op that does not mutate navigation or launch a load.
    /// The navigation stack is only mutated once the index load finishes with
    /// `.loaded` (or `.failed`, which presents the existing unavailable page),
    /// keeping the stack aligned with the visible overlay if a load is
    /// cancelled or stale.
    func open(_ route: MusicRoute, origin: MusicOriginState? = nil, scope: MusicDetailScope? = nil) {
        guard let host = hostView else { return }
        let state = origin ?? makeOrigin()
        let targetScope = scope ?? makeScope()
        if !isVisible {
            capturePreviousResponder()
        }
        cancelPendingLoad()
        onPresent?()
        guard let view = ensureDetailView() else { return }

        // Fast path in sidebar mode: index is already cached in memory — open synchronously in frame 0.
        if isSidebarMode, let cachedIndex = currentIndex, hasCurrentIndex {
            discardForwardRoutes()
            onCommitRoute?()
            originScope = targetScope
            activeScope = targetScope
            navigation.open(route, from: state)
            if let current = navigation.current {
                render(cachedIndex, route: current, canGoBack: navigation.canGoBack)
            }
            return
        }

        if isSidebarMode {
            let wasHidden = host.isHidden || isHiding
            cancelPendingHide()
            host.isHidden = false
            view.isHidden = false
            view.canPop = false
            view.showOptimisticPreview(route: route, scope: targetScope, covers: covers)
            if wasHidden {
                onVisibilityChange?(true)
            }
        }

        let generation = loadGeneration
        let store = store
        let path = store.sourcePath
        let loader = indexLoader
        let keyBefore = snapshotKey()
        loadTask = Task { [weak self] in
            let result = await loader(store, path)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.loadGeneration == generation else { return }
                self.loadTask = nil
                switch result {
                case .loaded(let index):
                    self.discardForwardRoutes()
                    self.onCommitRoute?()
                    self.originScope = targetScope
                    self.activeScope = targetScope
                    self.navigation.open(route, from: state)
                    self.adopt(index, key: self.snapshotKey() == keyBefore ? keyBefore : nil)
                    if let current = self.navigation.current {
                        self.render(index, route: current, canGoBack: self.navigation.canGoBack)
                    }
                case .failed:
                    // A user-initiated open whose index build failed must not be
                    // a dead click: present the existing unavailable page for
                    // the requested route in the overlay instead of returning
                    // silently. Focus follows the normal render path.
                    self.renderUnavailable(for: route, origin: state, scope: targetScope)
                case .stale, .cancelled:
                    // Superseded loads are not errors; keep the previous
                    // silent handling exactly (sidebar preview closes, a
                    // never-shown overlay leaves no captured responder).
                    if self.isSidebarMode {
                        self.hideOverlay(restoreFocus: true)
                    } else if !self.isVisible {
                        self.previousResponder = nil
                    }
                }
            }
        }
    }

    func exploreMore() {
        guard isVisible, let index = currentIndex, let route = navigation.current else { return }
        activeScope = .allTime
        render(index, route: route, canGoBack: navigation.canGoBack)
    }

    func returnToOriginScope() {
        guard isVisible, let index = currentIndex, let route = navigation.current else { return }
        activeScope = originScope
        render(index, route: route, canGoBack: navigation.canGoBack)
    }

    func syncOriginScope(_ newScope: MusicDetailScope) {
        guard isVisible, newScope != originScope else { return }
        let wasFollowingOrigin = activeScope == originScope
        originScope = newScope
        if wasFollowingOrigin {
            activeScope = newScope
            if let index = currentIndex, let route = navigation.current {
                render(index, route: route, canGoBack: navigation.canGoBack)
            }
        } else if let view = detailView {
            view.updateScopeBar(activeScope: activeScope, originScope: originScope)
        }
    }

    func openArtist(_ name: String?) {
        guard let route = MusicRoute.artistLink(name) else { return }
        open(route)
    }

    func openSong(id: String?, title: String?, artist: String?) {
        guard let route = MusicRoute.songLink(id: id, title: title, artist: artist) else { return }
        open(route)
    }

    func dismiss(restoreFocus: Bool = true) {
        discardForwardRoutes()
        _ = navigation.close()
        cancelPendingLoad()
        hideOverlay(restoreFocus: restoreFocus)
    }

    /// Rewinds one page in the detail stack or closes the overlay and restores
    /// focus to the source responder, invalidating any pending replacement load.
    /// Returns `true` when handled.
    @discardableResult
    func handleBack() -> Bool {
        guard isVisible else { return false }
        guard let current = navigation.current else {
            cancelPendingLoad()
            hideOverlay(restoreFocus: true)
            return true
        }
        forwardRoutes.append((current, navigation.origin))
        cancelPendingLoad()
        switch navigation.back() {
        case .route(let route):
            guard let index = currentIndex else { return false }
            render(index, route: route, canGoBack: navigation.canGoBack)
            return true
        case .origin:
            hideOverlay(restoreFocus: true)
            return true
        case .none:
            return false
        }
    }

    private func cancelPendingLoad() {
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
    }

    private func ensureDetailView() -> MusicDetailView? {
        guard let host = hostView else { return nil }
        if let existing = detailView { return existing }
        let view = MusicDetailView(covers: covers, sourcePath: store.sourcePath)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isSidebarMode = isSidebarMode
        view.onBack = { [weak self] in
            self?.handleBack()
        }
        view.onClose = { [weak self] in
            self?.dismiss(restoreFocus: true)
        }
        view.onNavigate = { [weak self] route in
            self?.handleNavigate(route)
        }
        view.onOpenSongs = { [weak self] action in
            self?.onOpenSongs(action)
        }
        view.onExploreMore = { [weak self] in
            self?.exploreMore()
        }
        view.onReturnToScope = { [weak self] in
            self?.returnToOriginScope()
        }
        host.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            view.topAnchor.constraint(equalTo: host.topAnchor),
            view.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
        detailView = view
        return view
    }

    /// Presents the existing unavailable page (`ArtistAlbumDetailPageView`
    /// via `MusicDetailView.display`) for a user-initiated open whose index
    /// load failed, committing navigation exactly as the loaded path does so
    /// Back returns to the captured origin. No index data is invented.
    private func renderUnavailable(for route: MusicRoute, origin: MusicOriginState?, scope targetScope: MusicDetailScope) {
        guard let view = detailView, let host = hostView else { return }
        // Mirror `render`'s presentation exactly (onPresent sibling-panel
        // step-aside, pending-hide cancellation) so Back/focus behavior for
        // the failure page matches the loaded path.
        onPresent?()
        discardForwardRoutes()
        onCommitRoute?()
        originScope = targetScope
        activeScope = targetScope
        navigation.open(route, from: origin)
        let wasHidden = host.isHidden || isHiding
        cancelPendingHide()
        host.isHidden = false
        view.isHidden = false
        view.canPop = navigation.stack.count > 1
        view.show(
            page: .unavailable(Self.unavailablePage(for: route)),
            route: route,
            canGoBack: navigation.canGoBack
        )
        if wasHidden {
            onVisibilityChange?(true)
        }
        view.layoutSubtreeIfNeeded()
        host.window?.makeFirstResponder(view)
        onHistoryChange?()
    }

    private static func unavailablePage(for route: MusicRoute) -> MusicUnavailablePage {
        let title: String
        let query: String?
        let message: String
        switch route {
        case .artist(_, let name):
            title = "Artist unavailable"
            query = name
            message = "Artist details are unavailable because listening.duckdb could not be read."
        case .album(_, let albumTitle, _, _):
            title = "Album unavailable"
            query = albumTitle
            message = "Album details are unavailable because listening.duckdb could not be read."
        case .song(_, _, let id, let songTitle, _):
            title = "Song unavailable"
            query = songTitle ?? id
            message = "Song details are unavailable because listening.duckdb could not be read."
        }
        return MusicUnavailablePage(
            kind: route.kind,
            query: query,
            reason: .sourcesUnavailable,
            title: title,
            message: message,
            notes: []
        )
    }

    private func render(_ index: MusicDetailIndex, route: MusicRoute, canGoBack: Bool) {
        guard let view = detailView, let host = hostView else { return }
        onPresent?()
        let wasHidden = host.isHidden || isHiding
        cancelPendingHide()
        host.isHidden = false
        view.isHidden = false
        view.canPop = navigation.stack.count > 1
        view.show(
            index: index,
            route: route,
            scope: activeScope,
            originScope: originScope,
            store: store,
            canGoBack: canGoBack
        )
        if wasHidden {
            onVisibilityChange?(true)
        }
        view.layoutSubtreeIfNeeded()
        host.window?.makeFirstResponder(view)
        onHistoryChange?()
    }

    private func handleNavigate(_ route: MusicRoute) {
        guard let view = detailView, let index = currentIndex else { return }
        discardForwardRoutes()
        onCommitRoute?()
        switch view.currentPage {
        case .songChoices, .albumChoices:
            navigation.replaceTop(with: route)
        default:
            navigation.push(route)
        }
        guard let current = navigation.current else { return }
        render(index, route: current, canGoBack: navigation.canGoBack)
    }

    private func capturePreviousResponder() {
        guard let responder = hostView?.window?.firstResponder else {
            previousResponder = nil
            return
        }
        let target: NSResponder
        if let textView = responder as? NSTextView,
           let delegate = textView.delegate as? NSResponder {
            target = delegate
        } else {
            target = responder
        }
        if let detail = detailView, isResponder(target, inside: detail) {
            return
        }
        previousResponder = target
    }

    private func isResponder(_ responder: NSResponder, inside container: NSView) -> Bool {
        if responder === container { return true }
        if let view = responder as? NSView {
            if view.isDescendant(of: container) { return true }
            if let textView = view as? NSTextView,
               let delegateView = textView.delegate as? NSView,
               delegateView.isDescendant(of: container) {
                return true
            }
        }
        return false
    }

    private func hideOverlay(restoreFocus: Bool) {
        defer { onHistoryChange?() }
        let wasVisible = isVisible
        if wasVisible, let host = hostView, let animateHide {
            isHiding = true
            hideToken &+= 1
            let token = hideToken
            animateHide { [weak self, weak host] in
                guard let self, self.hideToken == token else { return }
                self.isHiding = false
                host?.isHidden = true
            }
            onVisibilityChange?(false)
        } else {
            cancelPendingHide()
            hostView?.isHidden = true
            if wasVisible {
                onVisibilityChange?(false)
            }
        }
        let saved = previousResponder
        previousResponder = nil
        guard let window = hostView?.window else { return }
        let currentWasInsideDetail = detailView.map { detail in
            window.firstResponder.map { isResponder($0, inside: detail) } ?? false
        } ?? false
        if restoreFocus, let saved {
            if let view = saved as? NSView {
                if view.window === window && !view.isHiddenOrHasHiddenAncestor && view.acceptsFirstResponder {
                    window.makeFirstResponder(view)
                    return
                }
            } else {
                window.makeFirstResponder(saved)
                return
            }
        }
        if currentWasInsideDetail {
            window.makeFirstResponder(nil)
        }
    }
}
