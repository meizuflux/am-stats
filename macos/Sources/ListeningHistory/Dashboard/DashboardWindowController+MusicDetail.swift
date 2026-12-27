import AppKit

extension DashboardWindowController {
    func configureMusicDetail() {
        musicDetailCoordinator.isSidebarMode = true
        musicDetailCoordinator.makeScope = { [weak self] in self?.currentMusicDetailScope() ?? .allTime }
        musicDetailCoordinator.onHistoryChange = { [weak self] in self?.updateHistoryButtons() }
        musicDetailCoordinator.onVisibilityChange = { [weak self] _ in self?.updateMusicInspectorLayout() }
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
            scrollY: Double(scrollView.contentView.bounds.origin.y)
        )
    }

    func currentMusicDetailScope() -> MusicDetailScope {
        guard currentSection == .overview || currentSection == .years else {
            return .allTime
        }
        let s = store.snapshot
        if let iso = selectedDayISO, let civil = CivilDate.parseISO(iso) {
            return MusicDetailScope(
                kind: .dayRange(startISO: iso, endISO: iso),
                label: civil.monthDayYear
            )
        }
        if let period = effectiveHomePeriod(for: s) {
            switch period.kind {
            case .year:
                return MusicDetailScope(kind: .year(period.startYear), label: period.title)
            case .month:
                return MusicDetailScope(kind: .month(period.startYear, period.startMonth), label: period.title)
            case .era:
                let start = CivilDate.fromDayNumber(period.days.lowerBound).isoString
                let end = CivilDate.fromDayNumber(period.days.upperBound).isoString
                return MusicDetailScope(kind: .dayRange(startISO: start, endISO: end), label: period.title)
            }
        }
        if s.range == .allTime {
            return .allTime
        }
        let start = CivilDate.fromDayNumber(s.windowStartDayNumber).isoString
        let end = CivilDate.fromDayNumber(s.endDayNumber).isoString
        let label: String
        switch s.range {
        case .days7: label = "Last 7 days"
        case .days30: label = "Last 30 days"
        case .days90: label = "Last 90 days"
        case .custom:
            let days = max(1, s.endDayNumber - s.windowStartDayNumber + 1)
            label = "Last \(days) days"
        case .allTime: label = "All Time"
        }
        return MusicDetailScope(kind: .dayRange(startISO: start, endISO: end), label: label)
    }

    /// Opens a detail route in the inspector sidebar scoped to the active period.
    func openMusicDetail(_ route: MusicRoute, origin: MusicOriginState? = nil) {
        musicDetailCoordinator.open(route, origin: origin)
    }

    func openArtistDetail(_ name: String?) {
        musicDetailCoordinator.openArtist(name)
    }

    func openSongDetail(id: String?, title: String?, artist: String?) {
        musicDetailCoordinator.openSong(id: id, title: title, artist: artist)
    }

    /// Closes the detail overlay and returns to the untouched source view.
    func dismissMusicDetail(restoreFocus: Bool = true) {
        musicDetailCoordinator.dismiss(restoreFocus: restoreFocus)
    }

    /// Jumps from a detail page's explicit Songs action to the Songs section,
    /// preserving exact song identity or falling back to a search query once
    /// the explorer has finished loading its archive.
    func openSongs(with action: MusicSongsAction) {
        dismissMusicDetail(restoreFocus: false)
        pendingSongsAction = action
        navigation.select(.songs)
        applyPendingSongsActionIfReady()
    }

    func applyPendingSongsActionIfReady() {
        guard let songs = songsView, songs.explorer.archive != nil else { return }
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
        if let songs = songsView, songs.explorer.archive != nil {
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
