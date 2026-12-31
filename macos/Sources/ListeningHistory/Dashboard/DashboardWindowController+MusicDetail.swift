import AppKit

extension DashboardWindowController {
    func configureMusicDetail() {
        musicDetailCoordinator.isSidebarMode = true
        musicDetailCoordinator.snapshotKey = { [weak self] in
            self.map { MusicDetailIndexCache.snapshotKey(store: $0.store) }
        }
        musicDetailCoordinator.makeScope = { [weak self] in self?.currentMusicDetailScope() ?? .allTime }
        musicDetailCoordinator.onHistoryChange = { [weak self] in self?.updateHistoryButtons() }
        musicDetailCoordinator.onPresent = { [weak self] in self?.playlistDetailPanel.hide() }
        musicDetailCoordinator.animateHide = { [weak self] finish in
            // The slide-out is driven by `updateMusicInspectorLayout` (called from
            // `onVisibilityChange(false)` right after this closure is stored).
            guard let self else { finish(); return }
            self.inspectorLayout.finishHide = finish
        }
        musicDetailCoordinator.onVisibilityChange = { [weak self] visible in
            guard let self else { return }
            self.updateMusicInspectorLayout(animated: true)
        }
        musicDetailCoordinator.onCommitRoute = { [weak self] in
            self?.navigationRouter.commitMusicRoute()
        }
    }

    func makeMusicOrigin() -> MusicOriginState {
        MusicOriginState(
            section: currentSection,
            timeRange: store.selectedRange,
            customDayCount: store.customDayCount,
            artistFilter: store.snapshot.selectedArtist,
            selectedDayISO: selectedDayISO,
            scrollY: Double(scrollView.contentView.bounds.origin.y),
            scopedFilter: currentSection == .songs
                ? navigationRouter.songsScopedFilter
                : (currentSection == .artists ? navigationRouter.artistsScopedFilter : nil),
            expandedRanking: currentSection == .overview ? homeRankings.expanded : nil,
            expandedRankingQuery: currentSection == .overview ? homeRankings.expandedQuery : nil
        )
    }

    func currentMusicDetailScope() -> MusicDetailScope {
        guard currentSection == .overview || currentSection == .years else {
            return .allTime
        }
        let s = store.snapshot
        return HomeSelection.resolve(
            store: store,
            snapshot: s,
            effectivePeriod: effectiveHomePeriod(for: s),
            selectedDayISO: selectedDayISO,
            database: currentHomeDatabaseState(for: s),
            measure: .listeningTime
        ).scope
    }

    func openMusicDetail(_ route: MusicRoute, origin: MusicOriginState? = nil) {
        musicDetailCoordinator.open(route, origin: origin)
    }

    /// Opens one Overview playlist in the right-hand panel for the current period.
    /// Falls back to the Library page when the row has no stable playlist identity.
    func openPlaylistDetail(_ playlist: HomePlaylist) {
        guard let key = playlist.key, let request = homeDatabaseCoordinator.request else {
            navigation.select(.library)
            return
        }
        let detail = PlaylistDetailRequest(
            key: key,
            title: playlist.title,
            startDate: request.startDate,
            endDate: request.endDate,
            periodLabel: currentMusicDetailScope().label,
            artist: request.artist,
            artistKey: request.artistKey,
            artistIsUnknown: request.artistIsUnknown
        )
        let wasVisible = musicDetailCoordinator.isVisible
        musicDetailCoordinator.cancelHideForSiblingPanel()
        musicDetailCoordinator.detailView?.isHidden = true
        playlistDetailPanel.show(
            detail,
            databaseURL: ListeningDatabaseLocation.url(beside: store.sourcePath),
            covers: covers
        )
        let wasHidden = musicDetailHost.isHidden || !wasVisible
        musicDetailHost.isHidden = false
        if wasHidden { updateMusicInspectorLayout(animated: true) }
    }

    func openArtistDetail(_ name: String?) {
        musicDetailCoordinator.openArtist(name)
    }

    func dismissMusicDetail(restoreFocus: Bool = true) {
        musicDetailCoordinator.dismiss(restoreFocus: restoreFocus)
    }

    func openSongs(with action: MusicSongsAction) {
        dismissMusicDetail(restoreFocus: false)
        pendingSongsAction = action
        navigation.select(.songs)
        applyPendingSongsActionIfReady()
    }

    func applyPendingSongsActionIfReady() {
        guard let songs = songsView,
              songs.explorer.archive != nil || songs.explorer.scopedSelection != nil else { return }
        if let action = pendingSongsAction {
            pendingSongsAction = nil
            pendingSongsVisitRestore = nil
            songs.select(songID: action.songID, query: action.query)
        } else if let restore = pendingSongsVisitRestore {
            pendingSongsVisitRestore = nil
            applySongsVisitRestore(restore, to: songs)
        }
    }

    func restoreSongsVisit(_ restore: SongsVisitRestore) {
        let scopedLoading = songsView?.explorer.scopedLoadingForTesting == true
        if let songs = songsView, songs.explorer.archive != nil, !scopedLoading {
            pendingSongsVisitRestore = nil
            applySongsVisitRestore(restore, to: songs)
        } else {
            pendingSongsVisitRestore = restore
            if let songs = songsView {
                if let sort = restore.sort { songs.explorer.setSort(sort) }
                if let query = restore.query { songs.explorer.setSearchQuery(query) }
            }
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
}
