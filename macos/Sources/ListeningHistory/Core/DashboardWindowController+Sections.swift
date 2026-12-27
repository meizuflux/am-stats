import AppKit

/// Test seam for the full Songs Explorer index preload. Production always
/// forwards directly to `SongsArchive.loadPrepared`.
enum HomeBackgroundPreloadHooks {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var preparedSongsLoader:
        (@Sendable (String) async -> SongExplorerLoadResult)?

    static func setPreparedSongsLoader(
        _ loader: (@Sendable (String) async -> SongExplorerLoadResult)?
    ) {
        lock.withLock { preparedSongsLoader = loader }
    }

    static func loadPreparedSongs(beside path: String) async -> SongExplorerLoadResult {
        let loader = lock.withLock { preparedSongsLoader }
        if let loader { return await loader(path) }
        return await SongsArchive.loadPrepared(beside: path)
    }
}

private func loadLegacyRankingsArchive(
    beside sourcePath: String,
    hasDatabase: Bool
) async -> SongsArchive? {
    guard !hasDatabase else { return nil }
    return await Task.detached(priority: .userInitiated) {
        guard !Task.isCancelled else { return nil }
        return SongsArchive.load(beside: sourcePath)
    }.value
}

extension DashboardWindowController {
    // MARK: - Sections

    func startTopographyLoad() {
        let path = store.sourcePath
        guard ListeningDatabaseLocation.url(beside: path) == nil else { return }
        Task.detached(priority: .utility) { [weak self] in
            let archive = TopographyArchive.load(beside: path)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.applyTopography(archive)
            }
        }
    }

    func applyTopography(_ archive: TopographyArchive?) {
        homeChartsPair.topographyArchive = archive
        let database = currentHomeDatabaseState(for: store.snapshot)
        homeChartsPair.update(
            snapshot: store.snapshot,
            period: effectiveHomePeriod(for: store.snapshot),
            selectedDayISO: selectedDayISO,
            database: database,
            loading: currentSection == .overview && database == nil && homeDatabaseCoordinator.isLoading
        )
    }

    func startArtworkCatalogLoad() {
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

    func startBackgroundPreloads() {
        guard let sourcePath = store.sourcePath,
              URL(fileURLWithPath: sourcePath).lastPathComponent == "dashboard.json" else {
            return
        }
        // Preload Statistics and Song Explorer archives off main actor so opening
        // Songs stays instant and never blocks UI clicks on JSON decode/sort.
        // Day detail stays lazy and loads through CalendarDayInspectorView + DayDetailLoadCache
        // only when a day is selected; no eager days.json decode blocks startup.
        let hasDatabase = ListeningDatabaseLocation.url(beside: sourcePath) != nil
        prefetchTopArtwork(stats: nil, songsData: nil)
        statisticsPreloadTask = Task { [weak self] in
            if hasDatabase {
                guard let self, !Task.isCancelled else { return }
                // DuckDB snapshots read Home directly from listening.duckdb.
                // statistics.json and topography.json are disabled WIP stages,
                // and Songs loads on demand when the user opens it.
                Task.detached(priority: .utility) { [store = self.store] in
                    guard !Task.isCancelled else { return }
                    _ = await MusicDetailIndexCache.shared.load(store: store, beside: sourcePath)
                }
                Task.detached(priority: .utility) { [weak self] in
                    let insights = LibraryInsights.load(beside: sourcePath)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard let self else { return }
                        self.homeLibraryInsights = insights
                        self.hasLoadedHomeLibrary = true
                        self.homePlaylistsView.update(insights: insights, covers: self.covers, resolved: true)
                    }
                }
                return
            }
            async let statsTask = StatisticsArchive.loadPrepared(beside: sourcePath)
            async let songsTask = HomeBackgroundPreloadHooks.loadPreparedSongs(beside: sourcePath)
            // Legacy snapshots without DuckDB can feed Top Songs from the plain
            // songs archive immediately, without waiting for the full search index.
            async let rankingsArchiveTask = loadLegacyRankingsArchive(
                beside: sourcePath, hasDatabase: hasDatabase)
            if let rankingsArchive = await rankingsArchiveTask,
               !Task.isCancelled, let self {
                self.homeRankings.load(rankingsArchive)
                if self.homeSongsArchive == nil {
                    self.homeSongsArchive = rankingsArchive
                    self.updateHomeMetrics(
                        for: self.store.snapshot,
                        scope: self.currentHomeSongScope(for: self.store.snapshot)
                    )
                }
            }
            let songsResult = await songsTask
            guard !Task.isCancelled else { return }
            let songsData: SongExplorerPreparedData?
            if case .loaded(let prepared) = songsResult {
                songsData = prepared
            } else {
                songsData = nil
            }
            let scopeIndex = songsData.map { HomeMetricsBuilder.buildSongScopeIndex(from: $0.archive) } ?? [:]
            await MainActor.run {
                guard let self else { return }
                self.homeSongsArchive = songsData?.archive
                self.homeSongScopeIndex = scopeIndex
                self.navigation.updateArchiveSongCount(scopeIndex[.all]?.uniqueSongs)
                self.homeRankings.load(songsData?.archive)
                self.updateHomeMetrics(for: self.store.snapshot, scope: self.currentHomeSongScope(for: self.store.snapshot))
                if let existingSongs = self.songsView, let songsData, existingSongs.explorer.archive == nil {
                    existingSongs.explorer.applyPrepared(songsData)
                }
            }
            let stats = await statsTask
            guard !Task.isCancelled, let self else { return }
            self.homeStatsArchive = stats
            self.updateHomeMetrics(for: self.store.snapshot, scope: self.currentHomeSongScope(for: self.store.snapshot))
            self.sectionLoader.recordPreloadedSongsData(songsData)
            // Warm the detail index and library playlists in the background.
            Task.detached(priority: .utility) { [store = self.store] in
                guard !Task.isCancelled else { return }
                _ = await MusicDetailIndexCache.shared.load(store: store, beside: sourcePath)
            }
            Task.detached(priority: .utility) { [weak self] in
                let insights = LibraryInsights.load(beside: sourcePath)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.homeLibraryInsights = insights
                    self.hasLoadedHomeLibrary = true
                    self.homePlaylistsView.update(insights: insights, covers: self.covers, resolved: true)
                }
            }
        }
    }

    func prefetchTopArtwork(stats: StatisticsArchive?, songsData: SongExplorerPreparedData?) {
        _ = stats; _ = songsData
        guard let covers, covers.canFetchRemotely, let path = store.sourcePath else { return }
        ArtworkPrefetchCoordinator.shared.scheduleTier1(
            beside: path,
            covers: covers,
            landingYear: ListeningPeriod.latestListeningYear(in: store)?.startYear
        )
    }

    func scheduleTier1ArtworkPrefetch() {
        guard let covers, let path = store.sourcePath else { return }
        ArtworkPrefetchCoordinator.shared.scheduleTier1(
            beside: path,
            covers: covers,
            landingYear: ListeningPeriod.latestListeningYear(in: store)?.startYear
        )
    }

    func scheduleTier2ArtworkPrefetch() {
        guard let covers, let path = store.sourcePath else { return }
        ArtworkPrefetchCoordinator.shared.scheduleTier2(
            beside: path,
            covers: covers,
            landingYear: ListeningPeriod.latestListeningYear(in: store)?.startYear
        )
    }

    func show(section requestedSection: HistorySection) {
        let section = requestedSection.isWorkInProgress ? .overview : requestedSection
        defer { updateHistoryButtons() }
        let previousSection = currentSection
        let sectionChanged = previousSection != section
        if sectionChanged { recordSectionDeparture() }
        if section != .songs {
            pendingSongsAction = nil
            pendingSongsVisitRestore = nil
        }
        if sectionChanged || musicDetailCoordinator.isVisible {
            musicDetailCoordinator.dismiss(restoreFocus: false)
        }
        captureOverviewContextIfNeeded()
        currentSection = section
        unifiedTopBar?.setSectionTitle(section.title, animated: sectionChanged)
        if previousSection == .songs && section != .songs {
            songsView?.cancelPendingLoads()
        }
        if (section != .overview && section != .years), let window {
            window.makeFirstResponder(nil)
        }
        let showDashboard = (section == .overview)
        // Settle every host before changing visibility so old animations never
        // keep running against hidden views or leave alpha below 1.
        for host in [scrollView, calendarHost, songsHost, libraryHost, artistsHost, albumsHost] {
            Motion.settle(host)
        }
        setDashboardVisible(showDashboard)
        setHost(calendarHost, visible: section == .years)
        setHost(songsHost, visible: section == .songs)
        setHost(libraryHost, visible: section == .library)
        setHost(artistsHost, visible: section == .artists)
        setHost(albumsHost, visible: section == .albums)

        switch section {
        case .overview:
            if sectionChanged { reveal(scrollView) } else { Motion.settle(scrollView) }
        case .years:
            if calendarNeedsRefresh || sectionChanged {
                calendarNeedsRefresh = false
                updateCalendarJournal(for: store.snapshot)
            }
            if sectionChanged { reveal(calendarHost) } else { Motion.settle(calendarHost) }
        case .songs:
            loadSongsView()
            if sectionChanged { reveal(songsHost) } else { Motion.settle(songsHost) }
        case .library:
            loadLibraryView()
            if sectionChanged { reveal(libraryHost) } else { Motion.settle(libraryHost) }
        case .artists:
            loadArtistsView()
            if sectionChanged { reveal(artistsHost) } else { Motion.settle(artistsHost) }
        case .albums:
            loadAlbumsView()
            if sectionChanged { reveal(albumsHost) } else { Motion.settle(albumsHost) }
        case .eras, .insights, .replay, .statistics, .discovery:
            break
        }
        if sectionChanged {
            saveSessionState()
        }
    }

    func reveal(_ view: NSView?) {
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

    func pin(_ child: NSView, to host: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(child)
        let constraints = [
            child.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            child.topAnchor.constraint(equalTo: host.topAnchor),
            child.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ]
        if let previous = sectionHostConstraints[ObjectIdentifier(host)] {
            NSLayoutConstraint.deactivate(previous)
        }
        sectionHostConstraints[ObjectIdentifier(host)] = constraints
        if !host.isHidden {
            NSLayoutConstraint.activate(constraints)
        }
    }

    func setDashboardVisible(_ visible: Bool) {
        scrollView.isHidden = !visible
        if visible {
            applyHomeOrCalendarChrome()
            updateHomeResponsiveSpacing()
        }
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
    func setHost(_ host: NSView?, visible: Bool) {
        guard let host else { return }
        host.isHidden = !visible
        let key = ObjectIdentifier(host)
        let constraints = sectionHostConstraints[key] ?? []
        guard !constraints.isEmpty else { return }
        if visible {
            let valid = constraints.filter {
                guard let first = $0.firstItem as? NSView, let second = $0.secondItem as? NSView else { return false }
                if first === host { return second.superview === host }
                if second === host { return first.superview === host }
                return first.isDescendant(of: host) && second.isDescendant(of: host)
            }
            if valid.count != constraints.count {
                NSLayoutConstraint.deactivate(constraints)
                sectionHostConstraints[key] = valid.isEmpty ? nil : valid
            }
            guard !valid.isEmpty, !valid.contains(where: { $0.isActive }) else { return }
            NSLayoutConstraint.activate(valid)
        } else if constraints.contains(where: { $0.isActive }) {
            NSLayoutConstraint.deactivate(constraints)
        }
    }

    func loadSongsView() {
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

    func loadLibraryView() {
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

    func loadArtistsView() {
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
            async let result = MusicDetailIndexCache.shared.load(store: store, beside: path)
            let preview = await Task.detached(priority: .userInitiated) {
                MusicArtistBrowseEntry.preview(from: store)
            }.value
            guard !Task.isCancelled, self?.artistsLoadGeneration == generation else { return }
            view?.store.setItems(preview)
            guard case .loaded(let index) = await result else {
                guard !Task.isCancelled, self?.artistsLoadGeneration == generation else { return }
                view?.store.previewOnly = true
                self?.artistsLoadTask = nil
                return
            }
            let entries = await Task.detached(priority: .userInitiated) { index.artistBrowseEntries }.value
            guard !Task.isCancelled, self?.artistsLoadGeneration == generation else { return }
            self?.artistsLoadTask = nil
            view?.configure(index: index, artists: entries)
        }
    }

    func loadAlbumsView() {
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
}
