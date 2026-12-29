import AppKit

extension DashboardWindowController {
    func show(section requestedSection: HistorySection) {
        let section = requestedSection.isWorkInProgress ? .overview : requestedSection
        defer { updateHistoryButtons() }
        let previousSection = currentSection
        let sectionChanged = previousSection != section
        if sectionChanged { recordSectionDeparture() }
        if !navigationRouter.restoringVisit {
            let preserve = navigationRouter.preserveScopedFilterOnNextShow
            if preserve != .songs && (section == .songs || previousSection == .songs) {
                clearSongsScopedFilterState()
            }
            if preserve != .artists && (section == .artists || previousSection == .artists) {
                clearArtistsScopedFilterState()
            }
            if preserve == section {
                navigationRouter.preserveScopedFilterOnNextShow = nil
            }
        }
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
        if section == .songs { applyScopedSongsFilterIfReady() }
        if section == .artists { applyScopedArtistsFilterIfReady() }
        if sectionChanged {
            saveSessionState()
        }
    }

    func makeHomeSelection(measure: HomeMeasure) -> HomeSelection {
        let s = store.snapshot
        return HomeSelection.resolve(
            store: store,
            snapshot: s,
            effectivePeriod: effectiveHomePeriod(for: s),
            selectedDayISO: selectedDayISO,
            database: currentHomeDatabaseState(for: s),
            measure: measure
        )
    }

    func openScopedSongs(measure: HomeMeasure) {
        let selection = makeHomeSelection(measure: measure)
        pendingSongsAction = nil
        pendingSongsVisitRestore = nil
        navigationRouter.songsScopedFilter = selection
        navigationRouter.songsScopedLoadedFilter = nil
        navigationRouter.songsScopedLoadingFilter = nil
        navigationRouter.preserveScopedFilterOnNextShow = .songs
        navigation.select(.songs)
    }

    func openScopedArtists(measure: HomeMeasure) {
        let selection = makeHomeSelection(measure: measure)
        navigationRouter.artistsScopedFilter = selection
        navigationRouter.artistsScopedLoadedFilter = nil
        navigationRouter.artistsScopedLoadingFilter = nil
        navigationRouter.preserveScopedFilterOnNextShow = .artists
        navigation.select(.artists)
    }

    func openScopedFromRankings(_ kind: HomeRankingKind) {
        let state = currentHomeDatabaseState(for: store.snapshot)
        switch kind {
        case .songs:
            let usesPlays = state.map { $0.current.dailyTracksCoverage != .none } ?? false
            openScopedSongs(measure: usesPlays ? .plays : .songs)
        case .artists:
            let usesPlays = state.map {
                $0.current.activityCoverage == .none && $0.current.dailyTracksCoverage != .none
            } ?? false
            openScopedArtists(measure: usesPlays ? .plays : .artists)
        }
    }

    func clearSongsScopedFilter() {
        navigationRouter.songsScopedFilter = nil
        navigationRouter.songsScopedLoadedFilter = nil
        navigationRouter.songsScopedLoadingFilter = nil
        navigationRouter.songsScopedLoadToken &+= 1
        songsView?.explorer.clearScopedFilter()
    }

    func clearArtistsScopedFilter() {
        navigationRouter.artistsScopedFilter = nil
        navigationRouter.artistsScopedLoadedFilter = nil
        navigationRouter.artistsScopedLoadingFilter = nil
        navigationRouter.artistsScopedLoadToken &+= 1
        artistsView?.clearScopedFilter()
    }

    private func clearSongsScopedFilterState() {
        navigationRouter.songsScopedFilter = nil
        navigationRouter.songsScopedLoadedFilter = nil
        navigationRouter.songsScopedLoadingFilter = nil
        navigationRouter.songsScopedLoadToken &+= 1
        songsView?.explorer.clearScopedFilter()
    }

    private func clearArtistsScopedFilterState() {
        navigationRouter.artistsScopedFilter = nil
        navigationRouter.artistsScopedLoadedFilter = nil
        navigationRouter.artistsScopedLoadingFilter = nil
        navigationRouter.artistsScopedLoadToken &+= 1
        artistsView?.clearScopedFilter()
    }

    func applyScopedSongsFilterIfReady() {
        guard let songs = songsView else { return }
        guard let selection = navigationRouter.songsScopedFilter else {
            songs.explorer.clearScopedFilter()
            return
        }
        if songs.explorer.scopedSelection == selection,
           navigationRouter.songsScopedLoadedFilter == selection || navigationRouter.songsScopedLoadingFilter == selection {
            return
        }
        navigationRouter.songsScopedLoadToken &+= 1
        let token = navigationRouter.songsScopedLoadToken
        navigationRouter.songsScopedLoadingFilter = selection
        navigationRouter.songsScopedLoadedFilter = nil
        songs.explorer.beginScopedFilter(selection)
        guard let sourcePath = store.sourcePath,
              let url = ListeningDatabaseLocation.url(beside: sourcePath) else {
            navigationRouter.songsScopedLoadingFilter = nil
            navigationRouter.songsScopedLoadedFilter = selection
            songs.explorer.applyScopedUnavailable(
                selection: selection,
                message: "Scoped results require listening.duckdb."
            )
            return
        }
        guard selection.isAvailable else {
            navigationRouter.songsScopedLoadingFilter = nil
            navigationRouter.songsScopedLoadedFilter = selection
            songs.explorer.applyScopedUnavailable(
                selection: selection,
                message: selection.unavailableMessage()
            )
            return
        }
        let partialNote = selection.isPartial
            ? "Partial coverage in this date range; totals include only covered days."
            : nil
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> ([SongRecord]?, String?) in
                do {
                    return (try ListeningDatabase.scopedSongs(at: url, selection: selection), partialNote)
                } catch {
                    return (nil, "Scoped results could not be read from listening.duckdb.")
                }
            }.value
            guard let self, self.navigationRouter.songsScopedLoadToken == token,
                  self.navigationRouter.songsScopedFilter == selection,
                  self.currentSection == .songs,
                  let songs = self.songsView else { return }
            self.navigationRouter.songsScopedLoadingFilter = nil
            self.navigationRouter.songsScopedLoadedFilter = selection
            if let records = result.0 {
                songs.explorer.applyScopedSongs(
                    selection: selection,
                    records: records,
                    message: result.1
                )
            } else {
                songs.explorer.applyScopedUnavailable(
                    selection: selection,
                    message: result.1 ?? selection.unavailableMessage()
                )
            }
            self.applyPendingSongsActionIfReady()
        }
    }

    func applyScopedArtistsFilterIfReady() {
        guard let artists = artistsView else { return }
        guard let selection = navigationRouter.artistsScopedFilter else {
            artists.clearScopedFilter()
            return
        }
        if artists.scopedSelection == selection,
           navigationRouter.artistsScopedLoadedFilter == selection || navigationRouter.artistsScopedLoadingFilter == selection {
            return
        }
        navigationRouter.artistsScopedLoadToken &+= 1
        let token = navigationRouter.artistsScopedLoadToken
        navigationRouter.artistsScopedLoadingFilter = selection
        navigationRouter.artistsScopedLoadedFilter = nil
        artists.beginScopedFilter(
            selection,
            banner: ScopedFilterBanner(
                detail: selection.filterSummary,
                message: nil,
                loading: true,
                showsAllTime: false
            )
        )
        guard let sourcePath = store.sourcePath,
              let url = ListeningDatabaseLocation.url(beside: sourcePath) else {
            navigationRouter.artistsScopedLoadingFilter = nil
            navigationRouter.artistsScopedLoadedFilter = selection
            artists.applyScopedUnavailable(
                selection: selection,
                banner: ScopedFilterBanner(
                    detail: selection.filterSummary,
                    message: "Scoped results require listening.duckdb.",
                    loading: false,
                    showsAllTime: true
                )
            )
            return
        }
        guard selection.isAvailable else {
            navigationRouter.artistsScopedLoadingFilter = nil
            navigationRouter.artistsScopedLoadedFilter = selection
            artists.applyScopedUnavailable(
                selection: selection,
                banner: ScopedFilterBanner(
                    detail: selection.filterSummary,
                    message: selection.unavailableMessage(),
                    loading: false,
                    showsAllTime: true
                )
            )
            return
        }
        let partialNote = selection.isPartial
            ? "Partial coverage in this date range; totals include only covered days."
            : nil
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> ([MusicArtistBrowseEntry]?, String?) in
                do {
                    return (try ListeningDatabase.scopedArtists(at: url, selection: selection), partialNote)
                } catch {
                    return (nil, "Scoped results could not be read from listening.duckdb.")
                }
            }.value
            guard let self, self.navigationRouter.artistsScopedLoadToken == token,
                  self.navigationRouter.artistsScopedFilter == selection,
                  self.currentSection == .artists,
                  let artists = self.artistsView else { return }
            self.navigationRouter.artistsScopedLoadingFilter = nil
            self.navigationRouter.artistsScopedLoadedFilter = selection
            if let entries = result.0 {
                artists.applyScopedItems(
                    entries,
                    selection: selection,
                    banner: ScopedFilterBanner(
                        detail: selection.filterSummary,
                        message: result.1,
                        loading: false,
                        showsAllTime: false
                    )
                )
            } else {
                artists.applyScopedUnavailable(
                    selection: selection,
                    banner: ScopedFilterBanner(
                        detail: selection.filterSummary,
                        message: result.1 ?? selection.unavailableMessage(),
                        loading: false,
                        showsAllTime: true
                    )
                )
            }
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
            existing.explorer.onClearScopedFilter = { [weak self] in self?.clearSongsScopedFilter() }
            existing.explorer.onAllTime = { [weak self] in self?.clearSongsScopedFilter() }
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
        view.explorer.onClearScopedFilter = { [weak self] in self?.clearSongsScopedFilter() }
        view.explorer.onAllTime = { [weak self] in self?.clearSongsScopedFilter() }
        view.onOpenSongDetail = { [weak self] route, origin in
            guard let self else { return }
            var scopedOrigin = origin
            if self.currentSection == .songs {
                scopedOrigin.scopedFilter = self.navigationRouter.songsScopedFilter
            }
            let resolvedRoute: MusicRoute
            if case let .song(_, _, id, title, artist) = route, id?.hasPrefix("scoped:") == true {
                resolvedRoute = MusicRoute.songLink(id: nil, title: title, artist: artist)
                    ?? route
            } else {
                resolvedRoute = route
            }
            self.openMusicDetail(resolvedRoute, origin: scopedOrigin)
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
        if let existing = artistsView, existing.superview === host {
            existing.onClearScopedFilter = { [weak self] in self?.clearArtistsScopedFilter() }
            existing.onAllTime = { [weak self] in self?.clearArtistsScopedFilter() }
            return
        }
        for view in host.subviews { view.removeFromSuperview() }
        let view = ArtistsBrowseView()
        view.covers = covers
        view.onClearScopedFilter = { [weak self] in self?.clearArtistsScopedFilter() }
        view.onAllTime = { [weak self] in self?.clearArtistsScopedFilter() }
        view.onOpenArtist = { [weak self] route in
            self?.musicDetailCoordinator.open(route)
        }
        pin(view, to: host)
        artistsView = view
        sectionLoader.loadArtists(into: view, store: store)
    }

    func loadAlbumsView() {
        guard let host = albumsHost else { return }
        if let existing = albumsView, existing.superview === host { return }
        for view in host.subviews { view.removeFromSuperview() }
        let view = AlbumsBrowseView()
        view.covers = covers
        view.onOpenAlbum = { [weak self] route in
            self?.musicDetailCoordinator.open(route)
        }
        pin(view, to: host)
        albumsView = view
        sectionLoader.loadAlbums(into: view, store: store)
    }
}
