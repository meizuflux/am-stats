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
    private(set) var currentIndex: MusicDetailIndex?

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

    struct Location {
        let stack: [MusicRoute]
        let origin: MusicOriginState?
        let forward: [(route: MusicRoute, origin: MusicOriginState?)]
    }

    var location: Location {
        Location(stack: navigation.stack, origin: navigation.origin, forward: forwardRoutes)
    }

    func restore(_ location: Location) {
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
            loadTask = Task { [weak self] in
                let result = await loader(store, path)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.loadGeneration == generation else { return }
                    self.loadTask = nil
                    guard case .loaded(let loadedIndex) = result else { return }
                    self.currentIndex = loadedIndex
                    self.forwardRoutes = location.forward
                    self.capturePreviousResponder()
                    self.navigation.open(first, from: location.origin)
                    for route in location.stack.dropFirst() { self.navigation.push(route) }
                    if let route = self.navigation.current {
                        self.render(loadedIndex, route: route, canGoBack: true)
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

    var isVisible: Bool {
        guard let hostView else { return false }
        return !hostView.isHidden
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
    /// `.loaded`, keeping the stack aligned with the visible overlay if a load
    /// is cancelled or stale.
    func open(_ route: MusicRoute, origin: MusicOriginState? = nil, scope: MusicDetailScope? = nil) {
        guard let host = hostView else { return }
        let state = origin ?? makeOrigin()
        let targetScope = scope ?? makeScope()
        if !isVisible {
            capturePreviousResponder()
        }
        cancelPendingLoad()
        guard let view = ensureDetailView() else { return }

        // Fast path in sidebar mode: index is already cached in memory — open synchronously in frame 0.
        if isSidebarMode, let cachedIndex = currentIndex {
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

        // Optimistic UI in sidebar mode: open immediately with route preview while loading index off-main.
        if isSidebarMode {
            let wasHidden = host.isHidden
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
        loadTask = Task { [weak self] in
            let result = await loader(store, path)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.loadGeneration == generation else { return }
                self.loadTask = nil
                guard case .loaded(let index) = result else {
                    if self.isSidebarMode {
                        self.hideOverlay(restoreFocus: true)
                    } else if !self.isVisible {
                        self.previousResponder = nil
                    }
                    return
                }
                self.discardForwardRoutes()
                self.onCommitRoute?()
                self.originScope = targetScope
                self.activeScope = targetScope
                self.navigation.open(route, from: state)
                self.currentIndex = index
                if let current = self.navigation.current {
                    self.render(index, route: current, canGoBack: self.navigation.canGoBack)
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

    func openAlbum(title: String?, artist: String?) {
        guard let route = MusicRoute.creditedAlbum(title: title, artist: artist) else { return }
        open(route)
    }

    func openSong(id: String?, title: String?, artist: String?) {
        guard let route = MusicRoute.songLink(id: id, title: title, artist: artist) else { return }
        open(route)
    }

    /// Closes the detail overlay, cancels pending work, and optionally restores
    /// the previously focused responder beneath the overlay.
    func dismiss(restoreFocus: Bool = true) {
        discardForwardRoutes()
        _ = navigation.close()
        cancelPendingLoad()
        detailView?.cancelPendingBehaviorLoad()
        hideOverlay(restoreFocus: restoreFocus)
    }

    /// Rewinds one page in the detail stack or closes the overlay and restores
    /// focus to the source responder, invalidating any pending replacement load.
    /// Returns `true` when handled.
    @discardableResult
    func handleBack() -> Bool {
        guard isVisible, let current = navigation.current else { return false }
        forwardRoutes.append((current, navigation.origin))
        cancelPendingLoad()
        switch navigation.back() {
        case .route(let route):
            guard let index = currentIndex else { return false }
            render(index, route: route, canGoBack: navigation.canGoBack)
            return true
        case .origin:
            detailView?.cancelPendingBehaviorLoad()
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

    private func render(_ index: MusicDetailIndex, route: MusicRoute, canGoBack: Bool) {
        guard let view = detailView, let host = hostView else { return }
        let wasHidden = host.isHidden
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
        let wasVisible = hostView.map { !$0.isHidden } ?? false
        hostView?.isHidden = true
        if wasVisible {
            onVisibilityChange?(false)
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
