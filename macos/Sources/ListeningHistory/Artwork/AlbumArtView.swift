import AppKit

/// One lazy local manifest, optional catalog resolver, and bounded rate-limited
/// Apple artwork fetcher per browsing session.
@MainActor
final class CoverLibrary {
    let sourcePath: String
    private let artworkCache: AppArtworkCache
    private var loadedLocalStore: ArtworkStore?
    private lazy var loading = Task { [sourcePath] in
        let manifestURL = ArtworkStore.manifestURL(beside: URL(fileURLWithPath: sourcePath))
        return await Task.detached(priority: .utility) {
            ArtworkStore.load(manifestURL: manifestURL)
        }.value
    }
    private let playlistStore: PlaylistArtworkStore
    private let artistStore: PlaylistArtworkStore
    private let remoteFetcher: AppleArtworkFetcher?
    private let isRemoteFetchEnabled: @MainActor () -> Bool
    private let catalogIDResolver: (@Sendable (String?, String?) async -> String?)?
    let requireVisibleWindow: Bool
    let scrollDebounce: TimeInterval
    private var activeRemoteTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    nonisolated(unsafe) private var settingsObserver: NSObjectProtocol?

    init?(
        sourcePath: String?,
        remoteFetcher: AppleArtworkFetcher? = nil,
        isRemoteFetchEnabled: (@MainActor () -> Bool)? = nil,
        requireVisibleWindow: Bool = true,
        scrollDebounce: TimeInterval = 0.18,
        catalogIDResolver: (@Sendable (String?, String?) async -> String?)? = nil,
        artworkCache: AppArtworkCache = .shared
    ) {
        guard let sourcePath else { return nil }
        self.sourcePath = sourcePath
        let snapshotURL = URL(fileURLWithPath: sourcePath)
        self.artworkCache = artworkCache
        self.playlistStore = PlaylistArtworkStore(
            directoryURL: PlaylistArtworkStore.directoryURL(beside: snapshotURL)
        )
        self.artistStore = PlaylistArtworkStore(
            directoryURL: PlaylistArtworkStore.directoryURL(beside: snapshotURL, subdirectory: "artists"),
            keyBuilder: ArtworkKeyHasher.artist(name:),
            cacheEntryLimit: 64,
            cacheByteLimit: 32 * 1024 * 1024
        )
        self.remoteFetcher = remoteFetcher ?? AppleArtworkFetcher(
            cacheDirectory: artworkCache.remoteDirectoryURL
        )
        self.isRemoteFetchEnabled = isRemoteFetchEnabled ?? { ArtworkFetchPolicy.isLiveFetchingAllowed() }
        self.requireVisibleWindow = requireVisibleWindow
        self.scrollDebounce = max(0, scrollDebounce)
        self.catalogIDResolver = catalogIDResolver ?? { title, artist in
            guard let index = await ArtworkCatalogIndex.load(beside: sourcePath) else { return nil }
            return index.resolveCatalogID(title: title, artist: artist)
        }
        self.settingsObserver = NotificationCenter.default.addObserver(
            forName: .appSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.cancelRemoteTasksIfDisabled()
            }
        }
    }

    deinit {
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
    }

    var canFetchRemotely: Bool {
        remoteFetcher != nil && isRemoteFetchEnabled()
    }

    private func cancelRemoteTasksIfDisabled() {
        guard !canFetchRemotely else { return }
        let tasks = activeRemoteTasks.values
        activeRemoteTasks.removeAll()
        for task in tasks { task.cancel() }
    }

    func registerRemoteTask(_ task: Task<Void, Never>, for owner: AlbumArtView) {
        let key = ObjectIdentifier(owner)
        if let existing = activeRemoteTasks[key], existing != task {
            existing.cancel()
        }
        activeRemoteTasks[key] = task
    }

    func unregisterRemoteTask(for owner: AlbumArtView) {
        activeRemoteTasks.removeValue(forKey: ObjectIdentifier(owner))
    }

    func playlistImage(title: String?) async -> NSImage? {
        await playlistStore.image(title: title)
    }

    /// Synchronous memory-only probe used to avoid placeholder flicker on cell
    /// reuse. Returns nil on any miss — including before the manifest has
    /// loaded — so callers fall back to the async `localImage` path unchanged.
    /// Catalog-index and remote fallbacks stay on the async path.
    func cachedLocalImage(
        id: String?,
        title: String?,
        artist: String?,
        album: String?,
        preferAlbumArtist: Bool = false
    ) -> NSImage? {
        if id == nil, title == nil, album == nil, let artist, !artist.isEmpty,
           let portrait = artistStore.cachedImage(title: artist) {
            return portrait
        }
        guard let localStore = loadedLocalStore,
              let matched = matchingEntry(
                  in: localStore,
                  catalogID: id,
                  title: title,
                  artist: artist,
                  album: album,
                  preferAlbumArtist: preferAlbumArtist
              ) else { return nil }
        return localStore.cachedImage(for: matched)
    }

    func cachedPlaylistImage(title: String?) -> NSImage? {
        playlistStore.cachedImage(title: title)
    }

    func artistImage(name: String?) async -> NSImage? {
        await artistStore.image(title: name)
    }

    /// Local-only lookup; never triggers network I/O or waits for visibility/debounce.
    func localImage(
        id: String?,
        title: String?,
        artist: String?,
        album: String?,
        preferAlbumArtist: Bool = false,
        allowTitleOnlyFallback: Bool = true
    ) async -> NSImage? {
        if id == nil, title == nil, album == nil, let artist, !artist.isEmpty,
           let portrait = await artistStore.image(title: artist) {
            return portrait
        }
        guard let localStore = await loading.value, !Task.isCancelled else { return nil }
        loadedLocalStore = localStore
        var matched = matchingEntry(
            in: localStore,
            catalogID: id,
            title: title,
            artist: artist,
            album: album,
            preferAlbumArtist: preferAlbumArtist
        )
        let hasArtist = artist?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        // Fall back to ArtworkCatalogIndex for artist-only / title-only rows so local
        // artwork always wins before any optional Apple lookup, unless title-only
        // fallback is explicitly disabled (e.g. missing-artist activity_only tracks).
        if matched == nil,
           hasArtist || allowTitleOnlyFallback,
           let resolved = await ArtworkCatalogIndex.load(beside: sourcePath)?.resolve(title: title, artist: artist) {
            matched = matchingResolvedEntry(
                in: localStore,
                catalogID: resolved.id,
                title: resolved.title,
                artist: resolved.artist
            )
        }
        guard let matched else { return nil }
        if let cached = localStore.cachedImage(for: matched) { return cached }
        await localStore.prepareImage(for: matched)
        return localStore.cachedImage(for: matched)
    }

    private func matchingEntry(
        in store: ArtworkStore,
        catalogID: String?,
        title: String?,
        artist: String?,
        album: String?,
        preferAlbumArtist: Bool
    ) -> ArtworkEntry? {
        if let exact = store.entry(catalogID: catalogID) {
            return exact
        }
        guard artist?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return nil }
        if preferAlbumArtist {
            return store.entry(album: album, artist: artist)
                ?? store.entry(title: title, artist: artist)
        }
        return store.entry(title: title, artist: artist)
            ?? store.entry(album: album, artist: artist)
    }

    private func matchingResolvedEntry(
        in store: ArtworkStore,
        catalogID: String,
        title: String?,
        artist: String?
    ) -> ArtworkEntry? {
        store.entry(catalogID: catalogID) ?? store.entry(title: title, artist: artist)
    }

    /// Returns local artwork if present (never initiates unsolicited network requests).
    func image(
        id: String?,
        title: String?,
        artist: String?,
        album: String?,
        preferAlbumArtist: Bool = false,
        allowTitleOnlyFallback: Bool = true
    ) async -> NSImage? {
        if let local = await localImage(
            id: id,
            title: title,
            artist: artist,
            album: album,
            preferAlbumArtist: preferAlbumArtist,
            allowTitleOnlyFallback: allowTitleOnlyFallback
        ) {
            return local
        }
        guard !Task.isCancelled, let fetcher = remoteFetcher else { return nil }
        let catalogIDs = await resolveCatalogIDs(
            id: id,
            title: title,
            artist: artist,
            allowTitleOnlyFallback: allowTitleOnlyFallback
        )
        for catalogID in catalogIDs {
            if Task.isCancelled { return nil }
            if let image = await fetcher.image(forCatalogID: catalogID, allowNetwork: false) {
                return image
            }
        }
        return nil
    }

    func resolveCatalogID(
        id: String?,
        title: String?,
        artist: String?,
        allowTitleOnlyFallback: Bool = true
    ) async -> String? {
        if let direct = AppleArtworkFetcher.validatedCatalogID(id) {
            return direct
        }
        let hasArtist = artist?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        guard hasArtist || allowTitleOnlyFallback else { return nil }
        guard let catalogIDResolver, !Task.isCancelled else { return nil }
        let resolved = await catalogIDResolver(title, artist)
        guard !Task.isCancelled else { return nil }
        return AppleArtworkFetcher.validatedCatalogID(resolved)
    }

    static let maxCatalogIDCandidates = 12

    func resolveCatalogIDs(
        id: String?,
        title: String?,
        artist: String?,
        allowTitleOnlyFallback: Bool = true
    ) async -> [String] {
        var ids: [String] = []
        var seen = Set<String>()
        func append(_ raw: String?) {
            guard ids.count < Self.maxCatalogIDCandidates,
                  let valid = AppleArtworkFetcher.validatedCatalogID(raw),
                  seen.insert(valid).inserted else { return }
            ids.append(valid)
        }
        append(id)
        let hasArtist = artist?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        guard hasArtist || allowTitleOnlyFallback else { return ids }
        if let resolved = await resolveCatalogID(
            id: id,
            title: title,
            artist: artist,
            allowTitleOnlyFallback: allowTitleOnlyFallback
        ) {
            append(resolved)
        }
        guard !Task.isCancelled,
              let index = await ArtworkCatalogIndex.load(beside: sourcePath) else { return ids }
        for raw in index.resolveCatalogIDs(title: title, artist: artist) {
            append(raw)
            if ids.count >= Self.maxCatalogIDCandidates { break }
        }
        return ids
    }

    func cachedRemoteImage(catalogID: String?) async -> NSImage? {
        guard let fetcher = remoteFetcher else { return nil }
        return await fetcher.image(forCatalogID: catalogID, allowNetwork: false)
    }

    func fetchRemoteImage(catalogID: String, priority: Int = Int.max / 2) async -> NSImage? {
        guard canFetchRemotely, let fetcher = remoteFetcher else { return nil }
        return await fetcher.image(forCatalogID: catalogID, allowNetwork: true, priority: priority)
    }

    func fetchRemoteImage(
        id: String?,
        title: String?,
        artist: String?,
        priority: Int = Int.max / 2,
        allowTitleOnlyFallback: Bool = true
    ) async -> NSImage? {
        let catalogIDs = await resolveCatalogIDs(
            id: id,
            title: title,
            artist: artist,
            allowTitleOnlyFallback: allowTitleOnlyFallback
        )
        for catalogID in catalogIDs {
            if Task.isCancelled { return nil }
            if let image = await fetchRemoteImage(catalogID: catalogID, priority: priority) {
                return image
            }
        }
        return nil
    }

    func fetchRemoteImages(catalogIDs: [String], priority: Int = Int.max / 2) async -> [String: NSImage] {
        guard canFetchRemotely, let fetcher = remoteFetcher else { return [:] }
        return await fetcher.images(forCatalogIDs: catalogIDs, allowNetwork: true, priority: priority)
    }
}

/// Reusable album artwork tile with rounded corners, a crisp aspect-fill
/// image, and an opaque tonal monogram placeholder that stays legible when
/// Reduce Transparency is enabled.
///
/// Local artwork always takes priority with no visibility delay. Optional Apple
/// artwork fetching only fires when enabled, after scroll debounce, and only
/// while the view is actually displayed in an unclipped visible viewport.
final class AlbumArtView: NSView {
    private struct PendingDisplay {
        weak var library: CoverLibrary?
        let id: String?
        let title: String?
        let artist: String?
        let album: String?
        let preferAlbumArtist: Bool
        let allowTitleOnlyFallback: Bool
        var localAttempted: Bool = false
    }

    private(set) var request: Task<Void, Never>?
    private var pendingDisplay: PendingDisplay?
    private var requestGeneration: UInt64 = 0
    private var colorSeedText: String = ""
    private var observedRemoteFetchEnabled = false
    nonisolated(unsafe) private var clipObserver: NSObjectProtocol?
    nonisolated(unsafe) private var settingsObserver: NSObjectProtocol?
    private weak var observedClipView: NSClipView?

    deinit {
        request?.cancel()
        if let clipObserver {
            NotificationCenter.default.removeObserver(clipObserver)
        }
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
    }

    func displayPlaylist(
        using library: CoverLibrary?,
        playlistTitle: String,
        fallbackSongID: String? = nil,
        fallbackTitle: String? = nil,
        fallbackArtist: String? = nil
    ) {
        cancelActiveRequest(clearPending: true)
        colorSeedText = playlistTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        monogram = Self.monogram(from: playlistTitle)
        guard let library else {
            artwork = nil
            observedRemoteFetchEnabled = false
            return
        }
        if let custom = library.cachedPlaylistImage(title: playlistTitle) {
            artwork = custom
            return
        }
        artwork = nil
        let generation = requestGeneration
        let task = Task { [weak self] in
            let custom = await library.playlistImage(title: playlistTitle)
            guard !Task.isCancelled, let self, self.requestGeneration == generation else { return }
            if let custom {
                self.artwork = custom
                self.request = nil
                return
            }
            if fallbackSongID != nil || fallbackTitle != nil || fallbackArtist != nil {
                self.request = nil
                self.display(
                    using: library,
                    id: fallbackSongID,
                    title: fallbackTitle ?? playlistTitle,
                    artist: fallbackArtist
                )
            } else {
                self.request = nil
            }
        }
        request = task
    }

    func display(using library: CoverLibrary?, id: String? = nil, title: String? = nil,
                 artist: String? = nil, album: String? = nil,
                 preferAlbumArtist: Bool = false, allowTitleOnlyFallback: Bool = true) {
        cancelActiveRequest(clearPending: true)
        let name = title ?? album ?? artist ?? ""
        colorSeedText = [title, album, artist]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\u{1F}")
        monogram = Self.monogram(from: name)
        guard let library, !name.isEmpty else {
            artwork = nil
            observedRemoteFetchEnabled = false
            return
        }
        observedRemoteFetchEnabled = library.canFetchRemotely
        // Memory hit: show immediately without nil-ing artwork into a
        // placeholder flash, and skip the async chain. The generation was
        // already bumped by cancelActiveRequest, so a newer display() wins.
        if let cached = library.cachedLocalImage(
            id: id,
            title: title,
            artist: artist,
            album: album,
            preferAlbumArtist: preferAlbumArtist
        ) {
            artwork = cached
            return
        }
        artwork = nil

        let generation = requestGeneration
        let pending = PendingDisplay(
            library: library,
            id: id,
            title: title,
            artist: artist,
            album: album,
            preferAlbumArtist: preferAlbumArtist,
            allowTitleOnlyFallback: allowTitleOnlyFallback
        )
        pendingDisplay = pending

        let task = Task { [weak self] in
            defer {
                if let self, self.requestGeneration == generation {
                    library.unregisterRemoteTask(for: self)
                    self.request = nil
                }
            }
            let local = await library.localImage(
                id: id,
                title: title,
                artist: artist,
                album: album,
                preferAlbumArtist: preferAlbumArtist,
                allowTitleOnlyFallback: allowTitleOnlyFallback
            )
            guard !Task.isCancelled, let self, self.requestGeneration == generation else { return }
            if let local {
                self.pendingDisplay = nil
                self.detachClipObserver()
                self.artwork = local
                return
            }
            self.pendingDisplay?.localAttempted = true
            guard library.canFetchRemotely else {
                self.detachClipObserver()
                return
            }
            // Check remote memory/disk cache before scheduling any debounced network fetch,
            // including IDs resolved via ArtworkCatalogIndex for artist-only / title-only rows
            // unless title-only fallback is disabled.
            let catalogIDs = await library.resolveCatalogIDs(
                id: id,
                title: title,
                artist: artist,
                allowTitleOnlyFallback: allowTitleOnlyFallback
            )
            for numericID in catalogIDs {
                guard !Task.isCancelled, self.requestGeneration == generation else { return }
                if let cached = await library.cachedRemoteImage(catalogID: numericID) {
                    guard !Task.isCancelled, self.requestGeneration == generation else { return }
                    self.pendingDisplay = nil
                    self.detachClipObserver()
                    self.artwork = cached
                    return
                }
            }
            guard !Task.isCancelled, self.requestGeneration == generation else { return }
            self.attachClipObserverIfNeeded()
            await self.performDebouncedRemoteFetch(library: library, generation: generation)
        }
        request = task
    }

    private func cancelActiveRequest(clearPending: Bool) {
        requestGeneration &+= 1
        request?.cancel()
        request = nil
        if let library = pendingDisplay?.library {
            library.unregisterRemoteTask(for: self)
        }
        if clearPending {
            pendingDisplay = nil
            detachClipObserver()
        }
    }

    private func scheduleRemoteFetchIfNeeded() {
        guard artwork == nil,
              let pending = pendingDisplay,
              pending.localAttempted,
              let library = pending.library,
              library.canFetchRemotely else {
            return
        }
        guard isDisplayedInViewport(requireVisibleWindow: library.requireVisibleWindow) else {
            if request != nil {
                cancelActiveRequest(clearPending: false)
            }
            attachClipObserverIfNeeded()
            return
        }
        guard request == nil else { return }
        requestGeneration &+= 1
        let generation = requestGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performDebouncedRemoteFetch(library: library, generation: generation)
        }
        request = task
        library.registerRemoteTask(task, for: self)
    }

    private func performDebouncedRemoteFetch(library: CoverLibrary, generation: UInt64) async {
        defer {
            if requestGeneration == generation {
                library.unregisterRemoteTask(for: self)
                request = nil
            }
        }
        guard library.canFetchRemotely,
              isDisplayedInViewport(requireVisibleWindow: library.requireVisibleWindow),
              let pending = pendingDisplay else {
            return
        }
        if library.scrollDebounce > 0 {
            do {
                try await Task.sleep(nanoseconds: UInt64((library.scrollDebounce * 1_000_000_000).rounded()))
            } catch {
                return
            }
        }
        guard !Task.isCancelled,
              requestGeneration == generation,
              library.canFetchRemotely,
              isDisplayedInViewport(requireVisibleWindow: library.requireVisibleWindow) else {
            return
        }
        let priority: Int
        if let window {
            let topOffset = window.frame.height - convert(bounds, to: nil).maxY
            priority = max(0, Int(topOffset.rounded()))
        } else {
            priority = Int.max / 2
        }
        if let active = request {
            library.registerRemoteTask(active, for: self)
        }
        let remote = await library.fetchRemoteImage(
            id: pending.id,
            title: pending.title,
            artist: pending.artist,
            priority: priority,
            allowTitleOnlyFallback: pending.allowTitleOnlyFallback
        )
        guard !Task.isCancelled,
              requestGeneration == generation,
              library.canFetchRemotely,
              let remote else {
            return
        }
        pendingDisplay = nil
        detachClipObserver()
        artwork = remote
    }

    func isDisplayedInViewport(requireVisibleWindow: Bool = true) -> Bool {
        guard bounds.width > 0.5, bounds.height > 0.5,
              !isHidden, alphaValue > 0.01,
              let window else {
            return false
        }
        if requireVisibleWindow && !window.isVisible {
            return false
        }
        var current: NSView = self
        var visibleInCurrent = bounds
        while let parent = current.superview {
            if parent.isHidden || parent.alphaValue <= 0.01 {
                return false
            }
            visibleInCurrent = current.convert(visibleInCurrent, to: parent)
            if parent is NSClipView || parent.clipsToBounds {
                visibleInCurrent = visibleInCurrent.intersection(parent.bounds)
                if visibleInCurrent.isNull || visibleInCurrent.width <= 0.5 || visibleInCurrent.height <= 0.5 {
                    return false
                }
            }
            current = parent
        }
        return true
    }

    private func attachClipObserverIfNeeded() {
        let clip = enclosingScrollView?.contentView
        guard clip !== observedClipView else { return }
        detachClipObserver()
        guard let clip else { return }
        clip.postsBoundsChangedNotifications = true
        observedClipView = clip
        clipObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clip,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.scheduleRemoteFetchIfNeeded()
                }
            } else {
                Task { @MainActor in
                    self?.scheduleRemoteFetchIfNeeded()
                }
            }
        }
    }

    private func detachClipObserver() {
        if let clipObserver {
            NotificationCenter.default.removeObserver(clipObserver)
        }
        clipObserver = nil
        observedClipView = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            if pendingDisplay?.localAttempted == true {
                cancelActiveRequest(clearPending: false)
            }
            detachClipObserver()
        } else if pendingDisplay?.localAttempted == true, artwork == nil {
            attachClipObserverIfNeeded()
            scheduleRemoteFetchIfNeeded()
        }
    }

    override func layout() {
        super.layout()
        if pendingDisplay?.localAttempted == true, artwork == nil {
            scheduleRemoteFetchIfNeeded()
        }
    }

    override var isHidden: Bool {
        didSet {
            if isHidden, pendingDisplay?.localAttempted == true {
                cancelActiveRequest(clearPending: false)
            } else if !isHidden, pendingDisplay?.localAttempted == true, artwork == nil {
                scheduleRemoteFetchIfNeeded()
            }
        }
    }

    enum CornerStyle: Equatable {
        case rounded(radius: CGFloat)
        case circular
        case square
    }

    var artwork: NSImage? {
        didSet {
            guard artwork !== oldValue else { return }
            updateAccessibility()
            needsDisplay = true
        }
    }

    var monogram: String {
        get { _monogram }
        set {
            let cleaned = Self.sanitizedMonogram(newValue)
            guard cleaned != _monogram else { return }
            _monogram = cleaned
            updateAccessibility()
            needsDisplay = true
        }
    }

    private var _monogram: String = ""

    var cornerStyle: CornerStyle = .rounded(radius: Radius.r10) {
        didSet {
            guard cornerStyle != oldValue else { return }
            needsDisplay = true
        }
    }

    /// Explicit VoiceOver label. When nil, a privacy-safe placeholder or
    /// artwork label is derived from state.
    var accessibilityText: String? {
        didSet {
            guard accessibilityText != oldValue else { return }
            updateAccessibility()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    convenience init(cornerStyle: CornerStyle = .rounded(radius: Radius.r10)) {
        self.init(frame: .zero)
        self.cornerStyle = cornerStyle
        updateAccessibility()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        updateAccessibility()
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .appSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleSettingsDidChange()
                }
            } else {
                Task { @MainActor in
                    self?.handleSettingsDidChange()
                }
            }
        }
    }

    private func handleSettingsDidChange() {
        guard let pending = pendingDisplay else {
            observedRemoteFetchEnabled = false
            return
        }
        let enabled = pending.library?.canFetchRemotely ?? false
        let wasEnabled = observedRemoteFetchEnabled
        observedRemoteFetchEnabled = enabled
        guard enabled, !wasEnabled, pending.localAttempted, artwork == nil else { return }
        // Replacing any cancelled/stale task bumps the generation so the old
        // task cannot clear or overwrite the new retry request.
        if request != nil {
            cancelActiveRequest(clearPending: false)
        }
        scheduleRemoteFetchIfNeeded()
    }

    override var isFlipped: Bool { true }

    override var isOpaque: Bool { false }

    override var intrinsicContentSize: NSSize { NSSize(width: 44, height: 44) }

    private static func monogram(from value: String) -> String {
        value
            .split(whereSeparator: { $0.isWhitespace })
            .prefix(2)
            .compactMap { $0.first(where: { $0.isLetter || $0.isNumber }) }
            .map(String.init)
            .joined()
    }

    private static func sanitizedMonogram(_ value: String) -> String {
        let letters = value.uppercased().filter { $0.isLetter || $0.isNumber }
        return String(letters.prefix(2))
    }

    private func updateAccessibility() {
        if let accessibilityText, !accessibilityText.isEmpty {
            setAccessibilityLabel(accessibilityText)
        } else if artwork != nil {
            setAccessibilityLabel("Album artwork")
        } else if _monogram.isEmpty {
            setAccessibilityLabel("Album artwork placeholder")
        } else {
            setAccessibilityLabel("Album artwork placeholder \(_monogram)")
        }
        setAccessibilityHelp(artwork == nil ? "No local artwork available" : "Album artwork")
    }

    private func cornerPath(in rect: NSRect) -> NSBezierPath {
        switch cornerStyle {
        case .square:
            return NSBezierPath(rect: rect)
        case .circular:
            let radius = min(rect.width, rect.height) / 2
            return NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        case .rounded(let radius):
            let clamped = max(0, min(radius, min(rect.width, rect.height) / 2))
            return NSBezierPath(roundedRect: rect, xRadius: clamped, yRadius: clamped)
        }
    }

    private func aspectFillRect(for imageSize: NSSize, in bounds: NSRect) -> NSRect {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        let scale = max(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let size = NSSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return NSRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, bounds.height > 0,
              let context = NSGraphicsContext.current else { return }
        let path = cornerPath(in: bounds)
        context.saveGraphicsState()
        path.addClip()
        if let artwork, artwork.size.width > 0, artwork.size.height > 0 {
            let target = aspectFillRect(for: artwork.size, in: bounds)
            artwork.draw(
                in: target,
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high]
            )
        } else {
            drawPlaceholder(in: bounds)
        }
        context.restoreGraphicsState()

        let edgeAlpha: CGFloat = cornerStyle == .circular ? 0.14 : 0.11
        NSColor.white.withAlphaComponent(edgeAlpha).setStroke()
        let border = cornerPath(in: bounds.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        border.stroke()
    }

    private func drawPlaceholder(in rect: NSRect) {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let seedSource = colorSeedText.isEmpty ? _monogram : colorSeedText
        let seed = Theme.stableHash(seedSource)
        let hue = CGFloat((Double(seed % 360) * 137.508).truncatingRemainder(dividingBy: 360.0) / 360.0)
        // Opaque tonal fill in every mode; muted so missing art blends beside real covers.
        let saturation: CGFloat = reduceTransparency ? 0.22 : 0.26
        let brightness: CGFloat = 0.28
        let fill = NSColor(
            calibratedHue: hue,
            saturation: saturation,
            brightness: brightness,
            alpha: 1
        )
        let accent = NSColor(calibratedHue: (hue + 0.09).truncatingRemainder(dividingBy: 1),
                             saturation: saturation + 0.09, brightness: 0.39, alpha: 1)
        if let gradient = NSGradient(starting: accent, ending: fill) {
            gradient.draw(in: rect, angle: 55)
        } else {
            fill.setFill()
            NSBezierPath(rect: rect).fill()
        }

        guard !_monogram.isEmpty else { return }
        let side = min(rect.width, rect.height)
        let fontSize = max(9, min(side * 0.36, 64))
        let font = Typography.system(fontSize, .semibold)
        let textColor = NSColor(calibratedWhite: 0.96, alpha: 1)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .kern: fontSize * 0.02
        ]
        let string = NSAttributedString(string: _monogram, attributes: attributes)
        let size = string.size()
        let origin = NSPoint(
            x: rect.midX - size.width / 2,
            y: rect.midY - size.height / 2
        )
        string.draw(at: origin)
    }
}
