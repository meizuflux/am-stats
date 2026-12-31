import AppKit
import DuckDB
import XCTest
@testable import ListeningHistory

enum ScopedOverviewTestSupport {
    private static let cacheLock = NSLock()
    private static nonisolated(unsafe) var cachedURLs: [String: URL] = [:]

    static func sql(_ value: String?) -> String {
        guard let value else { return "NULL" }
        return "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }

    static func writeDatabase(
        to url: URL,
        dailyAvailable: Bool = true,
        dailyStart: String = "2024-01-01",
        dailyThrough: String = "2024-01-05"
    ) throws {
        let key = "\(dailyAvailable)-\(dailyStart)-\(dailyThrough)"
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let existing = cachedURLs[key], FileManager.default.fileExists(atPath: existing.path) {
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: existing, to: url)
            return
        }
        let cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scoped-overview-shared-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let cached = cacheDir.appendingPathComponent("\(key).duckdb")
        let activityRows: [V2ActivityRow] = [
            V2ActivityRow(date: "2023-12-15", artist: "Artist A", title: "Song Dec", genre: "Pop", milliseconds: 9_000, playlistRef: "p1", playlistTitle: "Mix One", trackID: 10),
            V2ActivityRow(date: "2024-01-01", artist: "Artist A", title: "Song 1", genre: "Pop", milliseconds: 10_000, playlistRef: "p1", playlistTitle: "Mix One", trackID: 1),
            V2ActivityRow(date: "2024-01-02", artist: "Artist A", title: "Song 1", genre: "Pop", milliseconds: 5_000, playlistRef: "p2", playlistTitle: "Mix Two", trackID: 1),
            V2ActivityRow(date: "2024-01-01", artist: "Artist B", title: "Song 2", genre: "Pop", milliseconds: 30_000, playlistRef: "p2", playlistTitle: "Mix Two", trackID: 2),
            V2ActivityRow(date: "2024-01-02", artist: "Artist C", title: "Song 3", genre: "Pop", milliseconds: 20_000, playlistRef: "p2", playlistTitle: "Mix Two", trackID: 3),
            V2ActivityRow(date: "2024-01-03", artist: "Artist D", title: "Song 4", genre: "Pop", milliseconds: 25_000, playlistRef: "p2", playlistTitle: "Mix Two", trackID: 4),
            V2ActivityRow(date: "2024-01-04", artist: "Artist E", title: "Song 5", genre: "Pop", milliseconds: 12_000, playlistRef: "p2", playlistTitle: "Mix Two", trackID: 5),
            V2ActivityRow(date: "2024-01-05", artist: "Artist F", title: "Song 6", genre: "Pop", milliseconds: 8_000, playlistRef: "p2", playlistTitle: "Mix Two", trackID: 6),
            V2ActivityRow(date: "2024-01-02", artist: nil, title: "Unknown Song", genre: "Pop", milliseconds: 7_000, playlistRef: "p2", playlistTitle: "Mix Two", trackID: 7)
        ]
        let countRows: [V2DailyCountRow] = dailyAvailable ? [
            V2DailyCountRow(sourceDay: "2024-01-01", localDay: "2024-01-01", artist: "Artist A", title: "Song 1", plays: 4, skips: 0, trackID: 1),
            V2DailyCountRow(sourceDay: "2024-01-02", localDay: "2024-01-02", artist: "Artist A", title: "Song 1", plays: 6, skips: 0, trackID: 1),
            V2DailyCountRow(sourceDay: "2024-01-01", localDay: "2024-01-01", artist: "Artist B", title: "Song 2", plays: 30, skips: 0, trackID: 2),
            V2DailyCountRow(sourceDay: "2024-01-02", localDay: "2024-01-02", artist: "Artist C", title: "Song 3", plays: 20, skips: 0, trackID: 3),
            V2DailyCountRow(sourceDay: "2024-01-03", localDay: "2024-01-03", artist: "Artist D", title: "Song 4", plays: 15, skips: 0, trackID: 4),
            V2DailyCountRow(sourceDay: "2024-01-04", localDay: "2024-01-04", artist: "Artist E", title: "Song 5", plays: 5, skips: 0, trackID: 5),
            V2DailyCountRow(sourceDay: "2024-01-05", localDay: "2024-01-05", artist: "Artist F", title: "Song 6", plays: 1, skips: 0, trackID: 6)
        ].filter { $0.sourceDay >= dailyStart && $0.sourceDay <= dailyThrough } : []
        try DuckDBTestFixture.writeV2Database(
            to: cached,
            activityRows: activityRows,
            countRows: countRows,
            dailyAvailability: dailyAvailable ? "available" : "missing"
        )
        cachedURLs[key] = cached
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: cached, to: url)
    }
}

@MainActor
final class HomeInteractionTests: XCTestCase {
    private func host(_ view: NSView, size: NSSize, frame: NSRect? = nil) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let container = FlippedView(frame: NSRect(origin: .zero, size: size))
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = frame ?? NSRect(origin: .zero, size: size)
        container.addSubview(view)
        window.contentView = container
        window.orderFrontRegardless()
        container.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return window
    }

    func testOpeningRevealWaitsForDataAndPassesThroughClicks() throws {
        guard !Motion.systemReduceMotion else {
            throw XCTSkip("Animated reveal requires motion enabled")
        }
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2024-01-04", artist: "A", genre: nil, milliseconds: 120_000)
        ], endDate: try XCTUnwrap(CivilDate.parseISO("2024-01-04")))
        let charts = HomeChartsPairView(frame: .zero)
        let window = host(charts, size: NSSize(width: 960, height: HomeChartsPairView.chartHeight))
        defer { window.close() }
        charts.update(snapshot: store.snapshot, period: nil, selectedDayISO: nil, loading: true)
        charts.revealOnOpen()
        charts.layoutSubtreeIfNeeded()
        XCTAssertFalse(charts.isRevealing)
        charts.applyDatabase(nil, loading: false)
        charts.layoutSubtreeIfNeeded()
        XCTAssertFalse(charts.subviews.contains { $0 is ImportFlowView })
        XCTAssertTrue(charts.isRevealing)
        XCTAssertTrue(charts.hitTest(CGPoint(x: 120, y: 100)) === charts.activityChart)
        charts.isHidden = true
        XCTAssertFalse(charts.isRevealing)
    }

    func testBucketPlaysOnlySumWhenEveryDayIsCovered() {
        let snapshot = DashboardStore.load(path: InsightTestSupport.dashboardFixtureURL.path).snapshot
        let count = snapshot.dayCount
        let covered = (0..<count).map { _ in ListeningDayActivity(date: "2025-01-01", milliseconds: 60_000, plays: 2) }
        let full = HomeActivitySeriesBuilder.build(snapshot: snapshot, period: nil, trimLeadingSparse: false, dailyActivity: covered)
        XCTAssertEqual(full.granularity, .day)
        XCTAssertEqual(full.buckets.count, count)
        XCTAssertTrue(full.buckets.allSatisfy { $0.plays == 2 })
        var partial = covered
        partial[count / 2] = ListeningDayActivity(date: "2025-01-01", milliseconds: 60_000, plays: nil)
        let missingDay = snapshot.windowStartDayNumber + count / 2
        let gapped = HomeActivitySeriesBuilder.build(snapshot: snapshot, period: nil, trimLeadingSparse: false, dailyActivity: partial)
        XCTAssertTrue(gapped.buckets.contains { $0.startDayNumber <= missingDay && missingDay <= $0.endDayNumber && $0.plays == nil })
        XCTAssertTrue(gapped.buckets.contains { !($0.startDayNumber <= missingDay && missingDay <= $0.endDayNumber) && $0.plays == 2 })
    }

    func testOverviewHomeIsIsolatedWithoutOutboundNavigationOrLinks() async throws {
        _ = NSApplication.shared
        let suiteName = "HomeIsolationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = DashboardStore.load(path: InsightTestSupport.dashboardFixtureURL.path)
        let controller = DashboardWindowController(store: store, sessionStore: SessionStateStore(defaults: defaults))
        defer { controller.window?.close() }
        controller.usesSynchronousHomeDatabase = true
        controller.setRange(.allTime)

        // Populate rankings and playlists with >5 songs/artists so "See all" links appear.
        let topSongs = (1...5).map { i in
            ListeningRankItem(
                artistKey: "artist \(i)",
                songKey: "song \(i)",
                title: "Song \(i)",
                artist: "Artist \(i)",
                milliseconds: 60_000,
                plays: Int64(20 - i)
            )
        }
        let topArtists = (1...5).map { i in
            ListeningRankItem(
                artistKey: "artist \(i)",
                songKey: nil,
                title: "Artist \(i)",
                artist: nil,
                milliseconds: Int64((10 - i) * 60_000),
                plays: nil
            )
        }
        let summary = ListeningSummary(
            query: ListeningQuery(startDate: "2024-01-01", endDate: "2024-03-15"),
            coverage: ListeningDatabaseCoverage(activityStartDate: "2024-01-01", activityEndDate: "2024-03-15", dailyTracksAvailable: true, dailyTracksStartDate: "2024-01-01", dailyTracksThroughDate: "2024-03-15"),
            activityCoverage: .full, dailyTracksCoverage: .full, durationMilliseconds: 600_000, plays: 90,
            distinctArtists: 6, distinctSongs: 6, topSongs: topSongs, topArtists: topArtists, dailyActivity: [],
            heatmap: ListeningHeatmap(values: Array(repeating: Array<Int64?>(repeating: 0, count: 24), count: 7), coverage: .full)
        )
        let req = HomeDatabaseRequest(sourcePath: "synthetic", startDate: "2024-01-01", endDate: "2024-03-15", priorStartDate: nil, priorEndDate: nil, priorLabel: nil, priorSuffix: nil, artist: nil)
        let dbState = HomeDatabaseState(request: req, current: summary, prior: nil, playlists: [HomePlaylist(title: "Mix One", listenedMs: 300_000)])
        controller.homeRankings.applyDatabase(dbState)
        controller.homePlaylistsView.apply(dbState, loading: false, covers: nil)
        let libraryInsights = LibraryInsights(
            schemaVersion: 1,
            throughDate: "2024-03-15",
            summary: .init(tracks: 1, albums: 1, artists: 1, playlists: 2, importedTracks: 0, favoritePlaylists: 0, favorites: 0, tracksInPlaylists: 1, tracksInNoPlaylist: 0, playlistOnlyTracks: 0, playlistItemReferences: 1, playlistsWithItems: 1),
            additions: .init(tracksByYear: [], tracksByMonth: [], albumsByYear: [], albumsByMonth: [], artistsByYear: [], playlistsByYear: [], playlistsByMonth: [], earliestTrackAdded: nil, latestTrackAdded: nil, earliestAlbumAdded: nil, latestAlbumAdded: nil),
            playlists: .init(total: 2, withItems: 1, totalItems: 1, averageItems: 1, byType: [], largest: [], recentlyAdded: [], topByPlayTime: nil),
            favorites: .init(total: 0, byType: [], byYear: [], byMonth: []),
            activity: .init(byYear: [], byMonth: [], firstDate: nil, lastDate: nil, transactionTypes: [], addedTracks: 0, removedTracks: 0, addedPlaylists: 0, removedPlaylists: 0),
            listening: .init(inLibraryMs: 0, notInLibraryMs: 0, inLibraryShare: 0, topArtists: [], libraryTracksPlayed: 0, libraryTracksUnplayed: 0),
            limitations: [],
            extended: nil
        )
        controller.homePlaylistsView.update(insights: libraryInsights, covers: nil, resolved: true)

        XCTAssertNotNil(controller.homeMetricsRow.onOpenPlays)
        XCTAssertNotNil(controller.homeMetricsRow.onOpenArtists)
        XCTAssertNotNil(controller.homeMetricsRow.onOpenSongs)
        let metricLabels = controller.homeMetricsRow.accessibilityLabelsForTesting
        XCTAssertEqual(metricLabels.count, 4)
        XCTAssertTrue(metricLabels.allSatisfy { !$0.isEmpty })

        let chart = controller.homeChartsPair.activityChart
        XCTAssertNotNil(chart.onSelectBucket)

        XCTAssertNotNil(controller.homeRankings.onOpen)
        let columns = InsightTestSupport.allViews(controller.homeRankings).compactMap { $0 as? HomeRankingColumn }
        XCTAssertEqual(columns.count, 2)
        for column in columns {
            XCTAssertTrue(column.showsSeeAllForTesting)
            XCTAssertTrue(column.isInteractiveForTesting)
        }

        XCTAssertNotNil(controller.homePlaylistsView.onSeeAll)
        XCTAssertEqual(controller.homePlaylistsView.seeAllTitleForTesting, "See all playlists")
        XCTAssertEqual(controller.currentSection, .overview)

        // 5. Genre rows on Home do not navigate away.
        for genreRow in controller.genreBreakdownView.genreRowViewsForTesting {
            XCTAssertNil(genreRow.onSelectGenre)
        }

        // 6. Sidebar navigation still works for every destination.
        for section in [HistorySection.years, .songs, .artists, .albums, .library, .overview] {
            controller.navigation.select(section)
            XCTAssertEqual(controller.currentSection, section)
        }
    }
    private func waitUntil(timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    @MainActor
    func testScopedBrowserQueriesMatchMetricsOrderingAndUnavailableCoverage() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scoped-overview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try ScopedOverviewTestSupport.writeDatabase(to: url)
        let store = DashboardStore.load(path: url.path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        defer { window.close() }
        controller.prepareForScreenshotCapture()
        controller.setCustomRange(days: 5)
        await waitUntil { controller.homeDatabaseCoordinator.state?.request.endDate == "2024-01-05" }
        let state = try XCTUnwrap(controller.homeDatabaseCoordinator.state)
        XCTAssertEqual(state.current.plays, 81)

        controller.homeMetricsRow.onOpenPlays?()
        await waitUntil {
            let explorer = controller.songsView?.explorer
            return explorer?.scopedSelection != nil && explorer?.scopedLoadingForTesting == false
        }
        let songs = try XCTUnwrap(controller.songsView)
        let explorer = songs.explorer
        XCTAssertEqual(controller.currentSection, .songs)
        XCTAssertEqual(explorer.scopedSelection?.measure, .plays)
        XCTAssertEqual(explorer.displayedSongs.map(\.title), ["Song 2", "Song 3", "Song 4", "Song 1", "Song 5", "Song 6"])
        XCTAssertEqual(explorer.displayedSongs.reduce(0) { $0 + $1.totalPlays }, 81)
        XCTAssertEqual(explorer.displayedSongs.prefix(5).map(\.title), state.current.topSongs.map(\.title))
        XCTAssertFalse(explorer.scopedShowsAllTimeForTesting)

        // Clear restores the ordinary browse state, and sidebar visits stay unscoped.
        explorer.onClearScopedFilter?()
        XCTAssertNil(explorer.scopedSelection)
        controller.navigation.select(.overview)
        controller.navigation.select(.songs)
        XCTAssertNil(try XCTUnwrap(controller.songsView).explorer.scopedSelection)

        controller.navigation.select(.overview)
        controller.homeMetricsRow.onOpenSongs?()
        await waitUntil {
            let explorer = controller.songsView?.explorer
            return explorer?.scopedSelection?.measure == .songs && explorer?.scopedLoadingForTesting == false
        }
        let timeExplorer = try XCTUnwrap(controller.songsView).explorer
        XCTAssertEqual(timeExplorer.displayedSongs.map(\.title), ["Song 2", "Song 4", "Song 3", "Song 1", "Song 5", "Song 6", "Unknown Song"])
        XCTAssertEqual(timeExplorer.displayedSongs.reduce(Int64(0)) { $0 + $1.totalMilliseconds }, 117_000)

        controller.navigation.select(.overview)
        controller.homeMetricsRow.onOpenArtists?()
        await waitUntil {
            guard let artists = controller.artistsView else { return false }
            return artists.scopedSelection != nil && artists.scopedBannerForTesting?.loading == false
        }
        let artists = try XCTUnwrap(controller.artistsView)
        XCTAssertEqual(artists.store.items.map(\.name), ["Artist B", "Artist D", "Artist C", "Artist A", "Artist E", "Artist F"])
        XCTAssertEqual(artists.store.items.compactMap(\.creditedMilliseconds).reduce(0, +), 110_000)

        // Selecting a year with no Daily Tracks coverage explains why and offers All Time.
        controller.navigation.select(.overview)
        let year2023 = try XCTUnwrap(ListeningPeriod.year(2023, in: store))
        store.selectPeriod(year2023)
        controller.render(store.snapshot)
        await waitUntil { controller.homeDatabaseCoordinator.state?.request.endDate == "2023-12-31" }
        controller.homeMetricsRow.onOpenPlays?()
        await waitUntil { controller.songsView?.explorer.scopedSelection?.measure == .plays }
        let unavailable = try XCTUnwrap(controller.songsView).explorer
        XCTAssertTrue(unavailable.scopedShowsAllTimeForTesting)
        XCTAssertTrue(unavailable.scopedMessageForTesting?.contains("Daily Tracks") == true)
        XCTAssertTrue(unavailable.displayedSongs.isEmpty)
        unavailable.onAllTime?()
        XCTAssertNil(unavailable.scopedSelection)
    }

    @MainActor
    func testReturnJourneyRestoresOverviewScopedFilterSelectionAndScroll() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("return-journey-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try ScopedOverviewTestSupport.writeDatabase(to: url)
        let store = DashboardStore.load(path: url.path)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 520))
        controller.prepareForScreenshotCapture()
        defer { window.close() }
        controller.setCustomRange(days: 5)
        controller.toggleArtist("Artist A")
        await waitUntil {
            controller.homeDatabaseCoordinator.state?.request.artistKey == "artist a"
                && controller.homeDatabaseCoordinator.state?.request.endDate == "2024-01-05"
        }
        window.contentView?.layoutSubtreeIfNeeded()
        controller.scrollView.layoutSubtreeIfNeeded()
        controller.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 60))
        controller.scrollView.reflectScrolledClipView(controller.scrollView.contentView)
        let overviewScroll = controller.scrollView.contentView.bounds.origin.y

        controller.homeMetricsRow.onOpenPlays?()
        await waitUntil {
            let explorer = controller.songsView?.explorer
            return explorer?.scopedSelection != nil && explorer?.scopedLoadingForTesting == false
        }
        let songs = try XCTUnwrap(controller.songsView)
        let explorer = songs.explorer
        let filter = try XCTUnwrap(explorer.scopedSelection)
        let song = try XCTUnwrap(explorer.displayedSongs.first)
        explorer.setSearchQuery("song")
        explorer.selectSong(id: song.id)
        let selectedID = try XCTUnwrap(explorer.selectedSongID)
        let query = explorer.query
        let sort = explorer.sort
        songs.layoutSubtreeIfNeeded()
        songs.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 24))
        songs.scrollView.reflectScrolledClipView(songs.scrollView.contentView)
        songs.openSelectedSongHistory()
        await waitUntil { controller.musicDetailCoordinator.isVisible && controller.musicNavigation.current != nil }
        XCTAssertTrue(controller.musicDetailCoordinator.isVisible)

        let shell = try XCTUnwrap(window as? DashboardWindow)
        XCTAssertTrue(shell.onNavigateBack?() == true)
        XCTAssertFalse(controller.musicDetailCoordinator.isVisible)
        XCTAssertEqual(controller.currentSection, .songs)
        XCTAssertEqual(explorer.scopedSelection, filter)
        XCTAssertEqual(explorer.selectedSongID, selectedID)
        XCTAssertEqual(explorer.query, query)
        XCTAssertEqual(explorer.sort, sort)

        XCTAssertTrue(shell.onNavigateBack?() == true)
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertEqual(controller.store.customDayCount, 5)
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist A")
        XCTAssertEqual(controller.scrollView.contentView.bounds.origin.y, overviewScroll, accuracy: 1.0)
        XCTAssertNil(controller.navigationRouter.songsScopedFilter)

        XCTAssertTrue(shell.onNavigateForward?() == true)
        XCTAssertEqual(controller.currentSection, .songs)
        await waitUntil {
            let explorer = controller.songsView?.explorer
            return explorer?.scopedSelection == filter && explorer?.scopedLoadingForTesting == false
        }
        let restored = try XCTUnwrap(controller.songsView).explorer
        XCTAssertEqual(restored.scopedSelection, filter)
        await waitUntil { restored.selectedSongID == selectedID }
        XCTAssertEqual(restored.selectedSongID, selectedID)
        XCTAssertEqual(restored.query, query)
        XCTAssertEqual(restored.sort, sort)

        // Clearing the temporary filter restores ordinary state and stays independent of sidebar visits.
        restored.onClearScopedFilter?()
        XCTAssertNil(restored.scopedSelection)
        controller.navigation.select(.overview)
        controller.navigation.select(.songs)
        XCTAssertNil(try XCTUnwrap(controller.songsView).explorer.scopedSelection)
    }

    @MainActor
    func testGenreArtistPopoverRowsOpenArtistDetail() async throws {
        _ = NSApplication.shared
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2024-01-04", artist: "Artist A", genre: "Pop", milliseconds: 120_000),
            DashboardRow(date: "2024-01-04", artist: "Artist B", genre: "Pop", milliseconds: 60_000)
        ], endDate: try XCTUnwrap(CivilDate.parseISO("2024-01-04")))
        let controller = DashboardWindowController(store: store)
        defer { controller.window?.close() }
        let genre = try XCTUnwrap(store.snapshot.genreBreakdown.first)
        let menu = controller.makeGenreArtistsMenu(for: genre)
        let item = try XCTUnwrap(menu.items.first { ($0.representedObject as? String) == "Artist A" })
        XCTAssertTrue(item.isEnabled)
        XCTAssertNotNil(item.target)
        XCTAssertNotNil(item.action)
        controller.openGenreArtistFromMenu(item)
        await waitUntil { controller.musicNavigation.current == .artist(id: nil, name: "Artist A") }
        XCTAssertEqual(controller.musicNavigation.current, .artist(id: nil, name: "Artist A"))
    }

    @MainActor
    func testActivityBucketSelectionOpensCalendarAndBackReturnsToOverview() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chart-bucket-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try ScopedOverviewTestSupport.writeDatabase(to: url)
        let store = DashboardStore.load(path: url.path)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        defer { window.close() }
        controller.setCustomRange(days: 5)
        await waitUntil { controller.homeDatabaseCoordinator.state?.request.endDate == "2024-01-05" }
        let chart = controller.homeChartsPair.activityChart
        let bucket = try XCTUnwrap(chart.series.buckets.first { !$0.isGap })
        let callback = try XCTUnwrap(chart.onSelectBucket)
        callback(bucket)
        XCTAssertEqual(controller.currentSection, .years)
        XCTAssertEqual(controller.store.period?.kind, .month)
        XCTAssertEqual(controller.selectedDayISO, bucket.isoStart)
        let shell = try XCTUnwrap(window as? DashboardWindow)
        XCTAssertTrue(shell.onNavigateBack?() == true)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertEqual(controller.currentSection, .years)
        XCTAssertTrue(shell.onNavigateBack?() == true)
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertEqual(controller.store.customDayCount, 5)
    }

    @MainActor
    func testScopedArtistsIgnoresLateOrdinaryPreviewAndPreservesScopedItems() async throws {
        _ = NSApplication.shared
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2024-01-01", artist: "All Time Artist", genre: "Rock", milliseconds: 900_000),
            DashboardRow(date: "2024-01-05", artist: "Scoped Artist", genre: "Pop", milliseconds: 60_000)
        ], endDate: try XCTUnwrap(CivilDate.parseISO("2024-01-05")))
        let view = ArtistsBrowseView()
        let selection = HomeSelection(
            startDate: "2024-01-05",
            endDate: "2024-01-05",
            artist: .none,
            measure: .artists,
            scope: MusicDetailScope(kind: .dayRange(startISO: "2024-01-05", endISO: "2024-01-05"), label: "Jan 5, 2024"),
            activityCoverage: .full,
            dailyTracksCoverage: .none
        )
        let banner = ScopedFilterBanner(detail: selection.filterSummary, message: nil, loading: false, showsAllTime: false)
        view.beginScopedFilter(selection, banner: banner)
        view.applyScopedItems(
            [MusicArtistBrowseEntry(name: "Scoped Artist", creditedMilliseconds: 60_000)],
            selection: selection,
            banner: banner
        )

        let loader = DashboardSectionLoader()
        loader.loadArtists(into: view, store: store)
        await waitUntil { !loader.isLoadingArtistsForTesting }

        XCTAssertEqual(view.scopedItemsForTesting.map(\.name), ["Scoped Artist"])
        XCTAssertFalse(view.store.previewOnly)
        XCTAssertEqual(
            MusicArtistBrowseEntry.countText(displayed: 1, total: 1, trimmed: "", index: nil, inventory: false, scoped: true),
            "1 artist"
        )
        XCTAssertFalse(
            MusicArtistBrowseEntry.countText(displayed: 1, total: 1, trimmed: "", index: nil, inventory: false, scoped: true)
                .contains("All Time")
        )

        view.clearScopedFilter()
        XCTAssertTrue(view.scopedItemsForTesting.map(\.name).contains("All Time Artist"))
    }

    @MainActor
    func testAlbumsLoadFailureMarksLoadFailedAndRetrySuccessClearsIt() async throws {
        _ = NSApplication.shared
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2024-01-01", artist: "Artist A", genre: "Rock", milliseconds: 900_000)
        ], endDate: try XCTUnwrap(CivilDate.parseISO("2024-01-01")))
        let view = AlbumsBrowseView()
        let loader = DashboardSectionLoader()

        // A failed index build must surface an explicit unavailable state
        // instead of leaving Albums blank with no explanation.
        loader.loadAlbums(into: view, store: store, indexLoader: { _, _ in .failed })
        await waitUntil { !loader.isLoadingAlbumsForTesting }
        XCTAssertTrue(view.store.loadFailed)
        XCTAssertEqual(
            MusicAlbumBrowseEntry.emptyState(displayed: 0, total: 0, trimmed: "", index: nil, inventory: false, loadFailed: true)?.title,
            "Albums unavailable"
        )
        XCTAssertNil(
            MusicAlbumBrowseEntry.emptyState(displayed: 0, total: 0, trimmed: "", index: nil, inventory: false, loadFailed: false)
        )

        // A successful retry clears the failure flag.
        let index = MusicDetailIndex(store: store, songs: nil, days: nil, songsStatus: .missing, daysStatus: .missing)
        loader.loadAlbums(into: view, store: store, indexLoader: { _, _ in .loaded(index) })
        await waitUntil { !loader.isLoadingAlbumsForTesting }
        XCTAssertFalse(view.store.loadFailed)
    }

    @MainActor
    func testAlbumsStaleAndCancelledLoadsStaySilent() async throws {
        _ = NSApplication.shared
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2024-01-01", artist: "Artist A", genre: "Rock", milliseconds: 900_000)
        ], endDate: try XCTUnwrap(CivilDate.parseISO("2024-01-01")))

        for result in [MusicDetailLoadResult.stale, .cancelled] {
            let view = AlbumsBrowseView()
            let loader = DashboardSectionLoader()
            loader.loadAlbums(into: view, store: store, indexLoader: { _, _ in result })
            await waitUntil { !loader.isLoadingAlbumsForTesting }
            XCTAssertFalse(view.store.loadFailed)
        }
    }

    @MainActor
    func testAlbumsLoadFailureWhileScopedIsSavedNotShownAndRestoredOnClear() async throws {
        _ = NSApplication.shared
        let selection = HomeSelection(
            startDate: "2024-01-05",
            endDate: "2024-01-05",
            artist: .none,
            measure: .artists,
            scope: MusicDetailScope(kind: .dayRange(startISO: "2024-01-05", endISO: "2024-01-05"), label: "Jan 5, 2024"),
            activityCoverage: .full,
            dailyTracksCoverage: .none
        )
        let banner = ScopedFilterBanner(detail: selection.filterSummary, message: nil, loading: false, showsAllTime: false)
        let view = AlbumsBrowseView()
        view.beginScopedFilter(selection, banner: banner)

        // Scoped mode must not show failure text: the flag is saved with the
        // ordinary state instead of being applied to the visible store.
        view.markOrdinaryLoadFailed()
        XCTAssertFalse(view.store.loadFailed)

        view.clearScopedFilter()
        XCTAssertTrue(view.store.loadFailed)
    }

    @MainActor
    func testGenreRowAccessibilityAndKeyboardActivation() {
        let row = GenreRowView()
        let genre = GenreStat(
            index: 0, key: "rock", name: "Rock", milliseconds: 60_000, minutes: 1,
            share: 0.5, windowMilliseconds: 120_000, windowMinutes: 2,
            shareOfWindowGenre: 0.5, isOther: false, isUnknown: false, memberCount: 1
        )
        row.configure(genre: genre)
        var selected: [GenreStat] = []
        row.onSelectGenre = { selected.append($0) }

        XCTAssertTrue(row.isAccessibilityElement())
        XCTAssertEqual(row.accessibilityRole(), .button)
        XCTAssertEqual(row.accessibilityLabel(), "Rock, 1m, 50.0%")
        XCTAssertTrue(row.acceptsFirstResponder)

        row.keyDown(with: keyEvent(36))
        row.keyDown(with: keyEvent(49))
        XCTAssertEqual(selected, [genre, genre])
        XCTAssertTrue(row.accessibilityPerformPress())
        XCTAssertEqual(selected.count, 3)

        let other = GenreRowView()
        let otherGenre = GenreStat(
            index: 1, key: "other", name: "Other", milliseconds: 30_000, minutes: 1,
            share: 0.25, windowMilliseconds: 120_000, windowMinutes: 2,
            shareOfWindowGenre: 0.25, isOther: true, isUnknown: false, memberCount: 3
        )
        other.configure(genre: otherGenre)
        var otherSelected = 0
        other.onSelectGenre = { _ in otherSelected += 1 }
        XCTAssertFalse(other.acceptsFirstResponder)
        XCTAssertNotEqual(other.accessibilityRole(), .button)
        other.keyDown(with: keyEvent(36))
        XCTAssertEqual(otherSelected, 0)
        XCTAssertFalse(other.accessibilityPerformPress())
    }

    private func makeArtistBrowseStore(pageSize: Int = 100) -> BrowseStore<MusicArtistBrowseEntry> {
        BrowseStore<MusicArtistBrowseEntry>(
            items: [
                MusicArtistBrowseEntry(name: "Beta", creditedMilliseconds: 4000),
                MusicArtistBrowseEntry(name: "Alpha", creditedMilliseconds: 3000),
                MusicArtistBrowseEntry(name: "Alphabet", creditedMilliseconds: 2000),
                MusicArtistBrowseEntry(name: "AlphaTwo", creditedMilliseconds: 1000)
            ],
            pageSize: pageSize,
            matches: { MusicArtistBrowseEntry.matches($0, $1) },
            order: { MusicArtistBrowseEntry.order($0, $1, sortIndex: $2) }
        )
    }

    @MainActor
    func testBrowseStoreSynchronousSetQueryAppliesImmediately() {
        let store = makeArtistBrowseStore()
        store.setQuery("alpha")
        XCTAssertEqual(store.visible.map(\.name), ["Alpha", "Alphabet", "AlphaTwo"])
        store.setQuery("")
        XCTAssertEqual(store.visible.map(\.name), ["Beta", "Alpha", "Alphabet", "AlphaTwo"])
    }

    @MainActor
    func testBrowseStoreDebouncedQueryDefersThenAppliesLatestKeystroke() async {
        let store = makeArtistBrowseStore()
        store.setQueryDebounced("alp")
        XCTAssertEqual(store.query, "alp")
        XCTAssertEqual(store.visible.map(\.name), ["Beta", "Alpha", "Alphabet", "AlphaTwo"])
        store.setQueryDebounced("beta")
        await waitUntil { store.visible.map(\.name) == ["Beta"] }
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(store.visible.map(\.name), ["Beta"])
    }

    @MainActor
    func testBrowseStoreSynchronousQueryCancelsPendingDebouncedRecompute() async {
        let store = makeArtistBrowseStore(pageSize: 1)
        store.setQueryDebounced("beta")
        store.setQuery("alpha")
        XCTAssertEqual(store.visible.map(\.name), ["Alpha", "Alphabet", "AlphaTwo"])
        store.showMore()
        store.showMore()
        let expandedLimit = store.displayLimit
        XCTAssertEqual(expandedLimit, 3)
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(store.visible.map(\.name), ["Alpha", "Alphabet", "AlphaTwo"])
        XCTAssertEqual(store.displayLimit, expandedLimit)
    }

}
