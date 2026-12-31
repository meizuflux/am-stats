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
        scopedFilterCoordinator.openSongs(with: action)
    }

    func applyPendingSongsActionIfReady() {
        scopedFilterCoordinator.applyPendingSongsActionIfReady()
    }

    func restoreSongsVisit(_ restore: SongsVisitRestore) {
        scopedFilterCoordinator.restoreSongsVisit(restore)
    }
}
