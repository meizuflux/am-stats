import AppKit

extension DashboardWindowController {
    func show(section requestedSection: HistorySection) {
        let section = requestedSection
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
            scopedFilterCoordinator.clearPendingSongsAction()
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
        }
        if section == .songs { applyScopedSongsFilterIfReady() }
        if section == .artists { applyScopedArtistsFilterIfReady() }
        if sectionChanged {
            saveSessionState()
        }
    }

    func makeHomeSelection(measure: HomeMeasure) -> HomeSelection {
        scopedFilterCoordinator.makeHomeSelection(measure: measure)
    }

    func openScopedSongs(measure: HomeMeasure) {
        scopedFilterCoordinator.openScopedSongs(measure: measure)
    }

    func openScopedArtists(measure: HomeMeasure) {
        scopedFilterCoordinator.openScopedArtists(measure: measure)
    }

    func openScopedFromRankings(_ kind: HomeRankingKind) {
        scopedFilterCoordinator.openScopedFromRankings(kind)
    }

    func clearSongsScopedFilter() {
        scopedFilterCoordinator.clearSongsScopedFilter()
    }

    func clearArtistsScopedFilter() {
        scopedFilterCoordinator.clearArtistsScopedFilter()
    }

    private func clearSongsScopedFilterState() {
        clearSongsScopedFilter()
    }

    private func clearArtistsScopedFilterState() {
        clearArtistsScopedFilter()
    }

    func applyScopedSongsFilterIfReady() {
        scopedFilterCoordinator.applyScopedSongsFilterIfReady()
    }

    func applyScopedArtistsFilterIfReady() {
        scopedFilterCoordinator.applyScopedArtistsFilterIfReady()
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
            self.openMusicDetail(route, origin: scopedOrigin)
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
