import AppKit

/// Owns scoped-filter open/clear/apply coordination and the pending Songs
/// action / visit-restore state that used to live on
/// `DashboardWindowController`.
///
/// Coupling choice: a weak back-reference to the controller
/// (`weak var owner`, set once in the controller's `init`) rather than
/// injected closures. The moved code reads and mutates live controller
/// state throughout — notably the value-typed `navigationRouter` struct,
/// the mutable `songsView`/`artistsView` hosts, `currentSection`, and
/// `selectedDayISO` — so closure injection would need a getter/setter pair
/// for the router struct and would stop the bodies being a verbatim move.
/// The controller owns this coordinator strongly and the coordinator's
/// back-reference is weak, so there is no retain cycle and the methods can
/// only run while the controller (their only caller, via its delegation
/// wrappers) is alive.
///
/// No `deinit` cancellation is needed: the moved code stores no `Task`.
/// `applyScoped*FilterIfReady` fire unstructured `Task { [weak self] }`
/// work exactly as before (previously `[weak]` on the controller), and the
/// coordinator is released together with the controller, so the completion
/// guards fail the same way they did when the controller was deallocated.
/// The controller's `deinit`/`windowWillClose` teardown is untouched.
@MainActor
final class ScopedFilterCoordinator {
    weak var owner: DashboardWindowController?

    struct SongsVisitRestore {
        let query: String?
        let sort: SongSort?
        let selectionID: String?
        let scrollY: CGFloat?
    }

    var pendingSongsAction: MusicSongsAction?
    var pendingSongsVisitRestore: SongsVisitRestore?

    func clearPendingSongsAction() {
        pendingSongsAction = nil
        pendingSongsVisitRestore = nil
    }

    func makeHomeSelection(measure: HomeMeasure) -> HomeSelection {
        guard let owner else {
            preconditionFailure("ScopedFilterCoordinator owner is set by DashboardWindowController before use")
        }
        let s = owner.store.snapshot
        return HomeSelection.resolve(
            store: owner.store,
            snapshot: s,
            effectivePeriod: owner.effectiveHomePeriod(for: s),
            selectedDayISO: owner.selectedDayISO,
            database: owner.currentHomeDatabaseState(for: s),
            measure: measure
        )
    }

    func openScopedSongs(measure: HomeMeasure) {
        guard let owner else { return }
        let selection = makeHomeSelection(measure: measure)
        pendingSongsAction = nil
        pendingSongsVisitRestore = nil
        owner.navigationRouter.songsScopedFilter = selection
        owner.navigationRouter.songsScopedLoadedFilter = nil
        owner.navigationRouter.songsScopedLoadingFilter = nil
        owner.navigationRouter.preserveScopedFilterOnNextShow = .songs
        owner.navigation.select(.songs)
    }

    func openScopedArtists(measure: HomeMeasure) {
        guard let owner else { return }
        let selection = makeHomeSelection(measure: measure)
        owner.navigationRouter.artistsScopedFilter = selection
        owner.navigationRouter.artistsScopedLoadedFilter = nil
        owner.navigationRouter.artistsScopedLoadingFilter = nil
        owner.navigationRouter.preserveScopedFilterOnNextShow = .artists
        owner.navigation.select(.artists)
    }

    func openScopedFromRankings(_ kind: HomeRankingKind) {
        guard let owner else { return }
        let state = owner.currentHomeDatabaseState(for: owner.store.snapshot)
        switch kind {
        case .songs:
            // Same measure as the ranking: sparse Daily Tracks coverage ranks by listening time.
            let usesPlays = state.map {
                $0.current.dailyTracksCoverage != .none && !$0.current.playsCoverageIsSparse
            } ?? false
            openScopedSongs(measure: usesPlays ? .plays : .songs)
        case .artists:
            let usesPlays = state.map {
                $0.current.activityCoverage == .none && $0.current.dailyTracksCoverage != .none
            } ?? false
            openScopedArtists(measure: usesPlays ? .plays : .artists)
        }
    }

    func clearSongsScopedFilter() {
        guard let owner else { return }
        owner.navigationRouter.songsScopedFilter = nil
        owner.navigationRouter.songsScopedLoadedFilter = nil
        owner.navigationRouter.songsScopedLoadingFilter = nil
        owner.navigationRouter.songsScopedLoadToken &+= 1
        owner.songsView?.explorer.clearScopedFilter()
    }

    func clearArtistsScopedFilter() {
        guard let owner else { return }
        owner.navigationRouter.artistsScopedFilter = nil
        owner.navigationRouter.artistsScopedLoadedFilter = nil
        owner.navigationRouter.artistsScopedLoadingFilter = nil
        owner.navigationRouter.artistsScopedLoadToken &+= 1
        owner.artistsView?.clearScopedFilter()
    }

    func applyScopedSongsFilterIfReady() {
        guard let owner, let songs = owner.songsView else { return }
        guard let selection = owner.navigationRouter.songsScopedFilter else {
            songs.explorer.clearScopedFilter()
            return
        }
        if songs.explorer.scopedSelection == selection,
           owner.navigationRouter.songsScopedLoadedFilter == selection || owner.navigationRouter.songsScopedLoadingFilter == selection {
            return
        }
        owner.navigationRouter.songsScopedLoadToken &+= 1
        let token = owner.navigationRouter.songsScopedLoadToken
        owner.navigationRouter.songsScopedLoadingFilter = selection
        owner.navigationRouter.songsScopedLoadedFilter = nil
        songs.explorer.beginScopedFilter(selection)
        guard let sourcePath = owner.store.sourcePath,
              let url = ListeningDatabaseLocation.url(beside: sourcePath) else {
            owner.navigationRouter.songsScopedLoadingFilter = nil
            owner.navigationRouter.songsScopedLoadedFilter = selection
            songs.explorer.applyScopedUnavailable(
                selection: selection,
                message: "Scoped results require listening.duckdb."
            )
            return
        }
        guard selection.isAvailable else {
            owner.navigationRouter.songsScopedLoadingFilter = nil
            owner.navigationRouter.songsScopedLoadedFilter = selection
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
            guard let self, let owner = self.owner, owner.navigationRouter.songsScopedLoadToken == token,
                  owner.navigationRouter.songsScopedFilter == selection,
                  owner.currentSection == .songs,
                  let songs = owner.songsView else { return }
            owner.navigationRouter.songsScopedLoadingFilter = nil
            owner.navigationRouter.songsScopedLoadedFilter = selection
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
        guard let owner, let artists = owner.artistsView else { return }
        guard let selection = owner.navigationRouter.artistsScopedFilter else {
            artists.clearScopedFilter()
            return
        }
        if artists.scopedSelection == selection,
           owner.navigationRouter.artistsScopedLoadedFilter == selection || owner.navigationRouter.artistsScopedLoadingFilter == selection {
            return
        }
        owner.navigationRouter.artistsScopedLoadToken &+= 1
        let token = owner.navigationRouter.artistsScopedLoadToken
        owner.navigationRouter.artistsScopedLoadingFilter = selection
        owner.navigationRouter.artistsScopedLoadedFilter = nil
        artists.beginScopedFilter(
            selection,
            banner: ScopedFilterBanner(
                detail: selection.filterSummary,
                message: nil,
                loading: true,
                showsAllTime: false
            )
        )
        guard let sourcePath = owner.store.sourcePath,
              let url = ListeningDatabaseLocation.url(beside: sourcePath) else {
            owner.navigationRouter.artistsScopedLoadingFilter = nil
            owner.navigationRouter.artistsScopedLoadedFilter = selection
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
            owner.navigationRouter.artistsScopedLoadingFilter = nil
            owner.navigationRouter.artistsScopedLoadedFilter = selection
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
            guard let self, let owner = self.owner, owner.navigationRouter.artistsScopedLoadToken == token,
                  owner.navigationRouter.artistsScopedFilter == selection,
                  owner.currentSection == .artists,
                  let artists = owner.artistsView else { return }
            owner.navigationRouter.artistsScopedLoadingFilter = nil
            owner.navigationRouter.artistsScopedLoadedFilter = selection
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

    func openSongs(with action: MusicSongsAction) {
        guard let owner else { return }
        owner.dismissMusicDetail(restoreFocus: false)
        pendingSongsAction = action
        owner.navigation.select(.songs)
        applyPendingSongsActionIfReady()
    }

    func applyPendingSongsActionIfReady() {
        guard let owner, let songs = owner.songsView,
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
        guard let owner else { return }
        let scopedLoading = owner.songsView?.explorer.scopedLoadingForTesting == true
        if let songs = owner.songsView, songs.explorer.archive != nil, !scopedLoading {
            pendingSongsVisitRestore = nil
            applySongsVisitRestore(restore, to: songs)
        } else {
            pendingSongsVisitRestore = restore
            if let songs = owner.songsView {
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
