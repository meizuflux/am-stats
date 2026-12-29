import AppKit
import DuckDB
import XCTest
@testable import ListeningHistory

enum ScopedOverviewTestSupport {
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
        try? FileManager.default.removeItem(at: url)
        let database = try Database(store: .file(at: url))
        let con = try database.connect()
        try con.execute("""
            CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL);
            CREATE TABLE activity_duration (
                local_date VARCHAR NOT NULL, local_hour TINYINT NOT NULL,
                artist_key VARCHAR, artist_name VARCHAR, song_key VARCHAR, song_title VARCHAR,
                duration_ms BIGINT NOT NULL, genre VARCHAR, playlist_id VARCHAR,
                playlist_title VARCHAR, album_title VARCHAR);
            CREATE TABLE daily_song_plays (
                local_date VARCHAR NOT NULL, artist_key VARCHAR NOT NULL, artist_name VARCHAR NOT NULL,
                song_key VARCHAR NOT NULL, song_title VARCHAR NOT NULL, plays BIGINT NOT NULL,
                skips BIGINT NOT NULL, source VARCHAR NOT NULL);
            CREATE TABLE songs_metadata(id INTEGER PRIMARY KEY, schema_version INTEGER, through DATE);
            CREATE TABLE songs_catalog(id VARCHAR PRIMARY KEY, position INTEGER, title VARCHAR, artist VARCHAR);
            CREATE TABLE songs_monthly(song_id VARCHAR, position INTEGER, month VARCHAR,
                plays BIGINT, skips BIGINT, milliseconds BIGINT);
            """)
        let metadata: [(String, String)] = [
            ("schema_version", "1"),
            ("activity_start_date", "2023-12-01"),
            ("activity_end_date", "2024-01-05"),
            ("daily_tracks_available", dailyAvailable ? "1" : "0"),
            ("daily_tracks_start_date", dailyAvailable ? dailyStart : ""),
            ("daily_tracks_through_date", dailyAvailable ? dailyThrough : "")
        ]
        for (key, value) in metadata {
            try con.execute("INSERT INTO metadata VALUES (\(sql(key)), \(sql(value)))")
        }
        let activityRows: [(String, String, String, String, String, Int64)] = [
            ("2023-12-15", "artist a", "Artist A", "song dec", "Song Dec", 9_000),
            ("2024-01-01", "artist a", "Artist A", "song 1", "Song 1", 10_000),
            ("2024-01-02", "artist a", "Artist A", "song 1", "Song 1", 5_000),
            ("2024-01-01", "artist b", "Artist B", "song 2", "Song 2", 30_000),
            ("2024-01-02", "artist c", "Artist C", "song 3", "Song 3", 20_000),
            ("2024-01-03", "artist d", "Artist D", "song 4", "Song 4", 25_000),
            ("2024-01-04", "artist e", "Artist E", "song 5", "Song 5", 12_000),
            ("2024-01-05", "artist f", "Artist F", "song 6", "Song 6", 8_000),
            ("2024-01-02", "", "", "unknown song", "Unknown Song", 7_000)
        ]
        for (index, row) in activityRows.enumerated() {
            let playlistID = index < 2 ? "p1" : "p2"
            let playlistTitle = index < 2 ? "Mix One" : "Mix Two"
            try con.execute("""
                INSERT INTO activity_duration VALUES (
                    \(sql(row.0)), 0, \(sql(row.1)), \(sql(row.2)), \(sql(row.3)), \(sql(row.4)),
                    \(row.5), 'Pop', \(sql(playlistID)), \(sql(playlistTitle)), NULL)
                """)
        }
        let dailyRows: [(String, String, String, String, String, Int64)] = [
            ("2024-01-01", "artist a", "Artist A", "song 1", "Song 1", 4),
            ("2024-01-02", "artist a", "Artist A", "song 1", "Song 1", 6),
            ("2024-01-01", "artist b", "Artist B", "song 2", "Song 2", 30),
            ("2024-01-02", "artist c", "Artist C", "song 3", "Song 3", 20),
            ("2024-01-03", "artist d", "Artist D", "song 4", "Song 4", 15),
            ("2024-01-04", "artist e", "Artist E", "song 5", "Song 5", 5),
            ("2024-01-05", "artist f", "Artist F", "song 6", "Song 6", 1)
        ]
        for row in dailyRows {
            try con.execute("""
                INSERT INTO daily_song_plays VALUES (
                    \(sql(row.0)), \(sql(row.1)), \(sql(row.2)), \(sql(row.3)), \(sql(row.4)),
                    \(row.5), 0, 'daily_tracks_exact')
                """)
        }
        try con.execute("INSERT INTO songs_metadata VALUES (1, 1, DATE '2024-01-05')")
        let catalog = [
            ("cat-1", 0, "Song 1", "Artist A", 10),
            ("cat-2", 1, "Song 2", "Artist B", 30),
            ("cat-3", 2, "Song 3", "Artist C", 20),
            ("cat-4", 3, "Song 4", "Artist D", 15),
            ("cat-5", 4, "Song 5", "Artist E", 5),
            ("cat-6", 5, "Song 6", "Artist F", 1)
        ]
        for row in catalog {
            try con.execute("INSERT INTO songs_catalog VALUES (\(sql(row.0)), \(row.1), \(sql(row.2)), \(sql(row.3)))")
            try con.execute("""
                INSERT INTO songs_monthly VALUES (
                    \(sql(row.0)), 0, '2024-01', \(row.4), 0, 10000)
                """)
        }
        _ = con
        _ = database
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
        for genreRow in controller.genreRowViews {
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

}
