import AppKit
import DuckDB
import XCTest
@testable import ListeningHistory

final class ListeningDatabaseTests: XCTestCase {
    private func makeTempDirectory(_ label: String = "listening-db") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeDatabase(
        to url: URL,
        schemaVersion: Int = 1,
        dailyAvailable: Bool = true,
        includeActivity: Bool = true
    ) throws {
        let database = try Database(store: .file(at: url))
        let connection = try database.connect()
        try connection.execute("""
            CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL);
            CREATE TABLE activity_duration (
                local_date VARCHAR NOT NULL,
                local_hour TINYINT NOT NULL,
                artist_key VARCHAR,
                artist_name VARCHAR,
                song_key VARCHAR,
                song_title VARCHAR,
                duration_ms BIGINT NOT NULL
            );
            CREATE TABLE daily_song_plays (
                local_date VARCHAR NOT NULL,
                artist_key VARCHAR NOT NULL,
                artist_name VARCHAR NOT NULL,
                song_key VARCHAR NOT NULL,
                song_title VARCHAR NOT NULL,
                plays BIGINT NOT NULL,
                skips BIGINT NOT NULL,
                source VARCHAR NOT NULL
            );
            """)
        let metadata: [(String, String)] = [
            ("schema_version", "\(schemaVersion)"),
            ("activity_start_date", "2024-01-31"),
            ("activity_end_date", "2024-02-01"),
            ("activity_event_count", "7"),
            ("activity_total_ms", "340000"),
            ("daily_tracks_available", dailyAvailable ? "1" : "0"),
            ("daily_tracks_start_date", dailyAvailable ? "2024-01-31" : ""),
            ("daily_tracks_through_date", dailyAvailable ? "2024-02-01" : "")
        ]
        for (key, value) in metadata {
            try connection.execute("INSERT INTO metadata VALUES ('\(key)', '\(value)')")
        }
        if includeActivity {
            try connection.execute("""
                INSERT INTO activity_duration VALUES
                ('2024-01-31', 22, 'sample f', 'Sample F', 'zeta', 'Zeta', 10000),
                ('2024-01-31', 23, 'artist a', 'Artist A', 'alpha song', 'Alpha Song', 60000),
                ('2024-02-01', 0, 'artist a', 'Artist A', 'alpha song', 'Alpha Song', 30000),
                ('2024-02-01', 0, 'sample b', 'Sample B', 'beta song', 'Beta Song', 120000),
                ('2024-02-01', 1, 'sample c', 'Sample C', 'gamma', 'Gamma', 50000),
                ('2024-02-01', 2, 'sample d', 'Sample D', 'delta', 'Delta', 40000),
                ('2024-02-01', 3, 'sample e', 'Sample E', 'epsilon', 'Epsilon', 30000);
                """)
        }
        if dailyAvailable {
            try connection.execute("""
                INSERT INTO daily_song_plays VALUES
                ('2024-01-31', 'artist a', 'Artist A', 'alpha song', 'Alpha Song', 2, 1, 'daily_tracks_exact'),
                ('2024-01-31', 'sample f', 'Sample F', 'zeta', 'Zeta', 1, 0, 'daily_tracks_exact'),
                ('2024-02-01', 'artist a', 'Artist A', 'alpha song', 'Alpha Song', 3, 0, 'daily_tracks_exact'),
                ('2024-02-01', 'sample b', 'Sample B', 'beta song', 'Beta Song', 4, 0, 'daily_tracks_exact'),
                ('2024-02-01', 'sample c', 'Sample C', 'gamma', 'Gamma', 6, 0, 'daily_tracks_exact'),
                ('2024-02-01', 'sample d', 'Sample D', 'delta', 'Delta', 2, 0, 'daily_tracks_exact'),
                ('2024-02-01', 'sample e', 'Sample E', 'epsilon', 'Epsilon', 7, 0, 'daily_tracks_exact');
                """)
        }
        // Force deterministic release before tests open the file read-only.
        _ = connection
        _ = database
    }

    func testInclusiveRangeAcrossMonthBoundaryCountsRankingsDailyAndHeatmap() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)

        let summary = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01")
        )
        XCTAssertEqual(summary.activityCoverage, .full)
        XCTAssertEqual(summary.dailyTracksCoverage, .full)
        XCTAssertEqual(summary.durationMilliseconds, 340_000)
        XCTAssertEqual(summary.plays, 25)
        XCTAssertEqual(summary.distinctArtists, 6)
        XCTAssertEqual(summary.distinctSongs, 6)

        // Top five songs by Daily Tracks plays, independent from duration.
        XCTAssertEqual(summary.topSongs.map(\.title), ["Epsilon", "Gamma", "Alpha Song", "Beta Song", "Delta"])
        XCTAssertEqual(summary.topSongs.map(\.plays), [7, 6, 5, 4, 2])
        XCTAssertEqual(summary.topSongs.map(\.milliseconds), [30_000, 50_000, 90_000, 120_000, 40_000])
        // Top five artists by listening duration.
        XCTAssertEqual(summary.topArtists.map(\.title), ["Sample B", "Artist A", "Sample C", "Sample D", "Sample E"])
        XCTAssertEqual(summary.topArtists.map(\.milliseconds), [120_000, 90_000, 50_000, 40_000, 30_000])
        XCTAssertEqual(summary.topArtists.map(\.plays), [4, 5, 6, 2, 7])

        XCTAssertEqual(summary.dailyActivity, [
            ListeningDayActivity(date: "2024-01-31", milliseconds: 70_000, plays: 3),
            ListeningDayActivity(date: "2024-02-01", milliseconds: 270_000, plays: 22)
        ])

        // 2024-01-31 was Wednesday (row 2), 2024-02-01 Thursday (row 3).
        XCTAssertEqual(summary.heatmap.coverage, .full)
        XCTAssertEqual(summary.heatmap.values.count, 7)
        XCTAssertTrue(summary.heatmap.values.allSatisfy { $0.count == 24 })
        XCTAssertEqual(summary.heatmap.values[2][23], 60_000)
        XCTAssertEqual(summary.heatmap.values[2][22], 10_000)
        XCTAssertEqual(summary.heatmap.values[3][0], 120_000 + 30_000)
        XCTAssertEqual(summary.heatmap.values[3][1], 50_000)
        XCTAssertEqual(summary.heatmap.values[3][2], 40_000)
        XCTAssertEqual(summary.heatmap.values[3][3], 30_000)
        XCTAssertEqual(summary.heatmap.values[0][0], 0)
    }

    func testArtistFilterAndSingleDayInclusiveBounds() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)
        let summary = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01", artist: "Artist A")
        )
        XCTAssertEqual(summary.durationMilliseconds, 90_000)
        XCTAssertEqual(summary.plays, 5)
        XCTAssertEqual(summary.distinctArtists, 1)
        XCTAssertEqual(summary.distinctSongs, 1)
        XCTAssertEqual(summary.topSongs.count, 1)
        XCTAssertEqual(summary.topSongs.first?.title, "Alpha Song")
        XCTAssertEqual(summary.topArtists.map(\.title), ["Artist A"])
        XCTAssertEqual(summary.dailyActivity.map(\.milliseconds), [60_000, 30_000])
        XCTAssertEqual(summary.dailyActivity.map(\.plays), [2, 3])
        XCTAssertEqual(summary.heatmap.values[2][23], 60_000)
        XCTAssertEqual(summary.heatmap.values[3][0], 30_000)
        XCTAssertEqual(summary.heatmap.values[3][1], 0)

        let oneDay = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-02-01", endDate: "2024-02-01")
        )
        XCTAssertEqual(oneDay.durationMilliseconds, 270_000)
        XCTAssertEqual(oneDay.plays, 22)
        XCTAssertEqual(oneDay.dailyActivity.count, 1)
    }

    func testPartialAndMissingCoverageAreDistinctFromZero() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)

        let partial = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-01-30", endDate: "2024-01-31")
        )
        XCTAssertEqual(partial.activityCoverage, .partial)
        XCTAssertEqual(partial.dailyTracksCoverage, .partial)
        XCTAssertEqual(partial.durationMilliseconds, 70_000)
        XCTAssertEqual(partial.plays, 3)
        XCTAssertEqual(partial.dailyActivity, [
            ListeningDayActivity(date: "2024-01-30", milliseconds: nil, plays: nil),
            ListeningDayActivity(date: "2024-01-31", milliseconds: 70_000, plays: 3)
        ])

        let missing = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-02-02", endDate: "2024-02-03")
        )
        XCTAssertEqual(missing.activityCoverage, .none)
        XCTAssertEqual(missing.dailyTracksCoverage, .none)
        XCTAssertNil(missing.durationMilliseconds)
        XCTAssertNil(missing.plays)
        XCTAssertNil(missing.distinctArtists)
        XCTAssertNil(missing.distinctSongs)
        XCTAssertTrue(missing.topSongs.isEmpty)
        XCTAssertTrue(missing.topArtists.isEmpty)
        XCTAssertEqual(missing.heatmap.coverage, .none)
        XCTAssertTrue(missing.heatmap.values.flatMap { $0 }.allSatisfy { $0 == nil })
        XCTAssertEqual(missing.dailyActivity.map(\.milliseconds), [nil, nil])
        XCTAssertEqual(missing.dailyActivity.map(\.plays), [nil, nil])

        let coveredZero = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-02-01", endDate: "2024-02-01", artist: "Nobody")
        )
        XCTAssertEqual(coveredZero.activityCoverage, .full)
        XCTAssertEqual(coveredZero.durationMilliseconds, 0)
        XCTAssertEqual(coveredZero.plays, 0)
        XCTAssertEqual(coveredZero.topSongs, [])
        XCTAssertEqual(coveredZero.dailyActivity.first?.milliseconds, 0)
        XCTAssertEqual(coveredZero.dailyActivity.first?.plays, 0)
        XCTAssertEqual(coveredZero.heatmap.coverage, .full)
        XCTAssertEqual(coveredZero.heatmap.values[0][0], 0)
    }

    func testDailyTracksUnavailableNeverInfersPlaysFromDurationEvents() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url, dailyAvailable: false)

        let summary = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01")
        )
        XCTAssertEqual(summary.activityCoverage, .full)
        XCTAssertEqual(summary.dailyTracksCoverage, .none)
        XCTAssertEqual(summary.durationMilliseconds, 340_000)
        XCTAssertNil(summary.plays)
        XCTAssertTrue(summary.dailyActivity.allSatisfy { $0.plays == nil })
        XCTAssertTrue(summary.topSongs.allSatisfy { $0.plays == nil })
        XCTAssertTrue(summary.topArtists.allSatisfy { $0.plays == nil })
        XCTAssertFalse(summary.topSongs.isEmpty)
    }

    func testSchemaRangeAndMissingErrors() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let missing = dir.appendingPathComponent("missing.duckdb")
        XCTAssertThrowsError(try ListeningDatabase.load(
            at: missing,
            query: ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01")
        )) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, .missingDatabase)
        }

        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url, schemaVersion: 2)
        XCTAssertThrowsError(try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01")
        )) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, .unsupportedSchema(2))
        }

        let valid = dir.appendingPathComponent("valid.duckdb")
        try writeDatabase(to: valid)
        XCTAssertThrowsError(try ListeningDatabase.load(
            at: valid,
            query: ListeningQuery(startDate: "2024-02-02", endDate: "2024-02-01")
        )) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, .invalidRange)
        }
    }

    func testHomeRequestBuildsCurrentAndPriorRangesForRollingAndCalendarScopes() throws {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/synthetic_snapshot.json")
        let store = DashboardStore.load(path: fixture.path)
        let source = "/tmp/dashboard.json"

        let rolling30 = try XCTUnwrap(HomeDatabaseRequest.make(
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: nil,
            sourcePath: source
        ))
        XCTAssertEqual(rolling30.startDate, "2024-02-15")
        XCTAssertEqual(rolling30.endDate, "2024-03-15")
        XCTAssertEqual(rolling30.priorStartDate, "2024-01-16")
        XCTAssertEqual(rolling30.priorEndDate, "2024-02-14")
        XCTAssertEqual(rolling30.priorSuffix, "vs prior 30d")
        XCTAssertNil(rolling30.artist)

        store.setRange(.days7)
        let rolling7 = try XCTUnwrap(HomeDatabaseRequest.make(
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: nil,
            sourcePath: source
        ))
        XCTAssertEqual(rolling7.startDate, "2024-03-09")
        XCTAssertEqual(rolling7.priorStartDate, "2024-03-02")
        XCTAssertEqual(rolling7.priorEndDate, "2024-03-08")

        let month = try XCTUnwrap(ListeningPeriod.month(year: 2024, month: 3, in: store))
        store.selectPeriod(month)
        let monthRequest = try XCTUnwrap(HomeDatabaseRequest.make(
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: store.period,
            sourcePath: source
        ))
        XCTAssertEqual(monthRequest.startDate, "2024-03-01")
        XCTAssertEqual(monthRequest.endDate, "2024-03-15")
        XCTAssertEqual(monthRequest.priorStartDate, "2024-02-01")
        XCTAssertEqual(monthRequest.priorEndDate, "2024-02-15")
        XCTAssertEqual(monthRequest.priorLabel, "Feb 1–15, 2024")
        XCTAssertEqual(monthRequest.priorSuffix, "vs Feb 1–15")

        XCTAssertTrue(store.toggleArtist(named: "Artist 04"))
        let filtered = try XCTUnwrap(HomeDatabaseRequest.make(
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: store.period,
            sourcePath: source
        ))
        XCTAssertEqual(filtered.artist, "Artist 04")
        XCTAssertEqual(filtered.currentQuery.artist, "Artist 04")
        XCTAssertEqual(filtered.priorQuery?.artist, "Artist 04")

        _ = store.clearArtistFilter()
        store.setRange(.allTime)
        let allTime = try XCTUnwrap(HomeDatabaseRequest.make(
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: nil,
            sourcePath: source
        ))
        XCTAssertNil(allTime.priorStartDate)
        XCTAssertNil(allTime.priorQuery)
        XCTAssertNil(allTime.priorSuffix)
    }

    @MainActor
    func testHomeMetricsAndChartsUseDatabaseCurrentAndPriorWithCoverage() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)
        // Extend only this fixture with a nonempty preceding two-day window.
        do {
            let database = try Database(store: .file(at: url))
            let connection = try database.connect()
            try connection.execute("""
                UPDATE metadata SET value = '2024-01-29'
                    WHERE key IN ('activity_start_date', 'daily_tracks_start_date');
                UPDATE metadata SET value = '8' WHERE key = 'activity_event_count';
                UPDATE metadata SET value = '400000' WHERE key = 'activity_total_ms';
                INSERT INTO activity_duration VALUES
                    ('2024-01-29', 12, 'a', 'A', 's', 'S', 60000);
                INSERT INTO daily_song_plays VALUES
                    ('2024-01-29', 'a', 'A', 's', 'S', 3, 0, 'daily_tracks_exact');
                """)
        }
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2024-01-29", artist: "A", genre: nil, milliseconds: 60_000),
            DashboardRow(date: "2024-01-31", artist: "A", genre: nil, milliseconds: 70_000),
            DashboardRow(date: "2024-02-01", artist: "A", genre: nil, milliseconds: 270_000)
        ], endDate: try XCTUnwrap(CivilDate.parseISO("2024-02-01")))
        store.setCustomRange(days: 2)
        let request = try XCTUnwrap(HomeDatabaseRequest.make(
            store: store, snapshot: store.snapshot, effectivePeriod: nil,
            sourcePath: dir.appendingPathComponent("dashboard.json").path))
        XCTAssertEqual(request.currentQuery, ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01"))
        XCTAssertEqual(request.priorQuery, ListeningQuery(startDate: "2024-01-29", endDate: "2024-01-30"))
        let current = try ListeningDatabase.load(at: url, query: request.currentQuery)
        let prior = try ListeningDatabase.load(at: url, query: XCTUnwrap(request.priorQuery))
        let state = HomeDatabaseState(request: request, current: current, prior: prior)

        let data = HomeMetricsBuilder.build(
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: nil,
            scope: .all,
            statsArchive: nil,
            songsArchive: nil,
            database: state
        )
        XCTAssertEqual(data.listeningTime, "6m")
        XCTAssertEqual(data.totalPlays, "25")
        XCTAssertEqual(data.uniqueArtists, "6")
        XCTAssertEqual(data.uniqueSongs, "6")
        XCTAssertEqual(data.listeningDelta?.direction, .up)
        XCTAssertNotNil(data.playsDelta)
        XCTAssertNotNil(data.artistsDelta)
        XCTAssertNotNil(data.songsDelta)
        XCTAssertTrue(data.playsAvailable)
        XCTAssertTrue(data.songsAvailable)
        XCTAssertTrue(data.listeningHelp.contains("Compared to prior 2d"))

        // Equal lengths alone are insufficient. Jan 31 belongs to the current window.
        let overlap = HomeDatabaseRequest(
            sourcePath: request.sourcePath, startDate: request.startDate, endDate: request.endDate,
            priorStartDate: "2024-01-30", priorEndDate: "2024-01-31",
            priorLabel: "Jan 30–31", priorSuffix: "vs Jan 30–31", artist: nil)
        let overlappingPrior = try ListeningDatabase.load(at: url, query: XCTUnwrap(overlap.priorQuery))
        let rejected = HomeMetricsBuilder.build(
            store: store, snapshot: store.snapshot, effectivePeriod: nil, scope: .all,
            statsArchive: nil, songsArchive: nil,
            database: HomeDatabaseState(request: overlap, current: current, prior: overlappingPrior))
        XCTAssertEqual(rejected.totalPlays, "25")
        XCTAssertNil(rejected.listeningDelta)
        XCTAssertNil(rejected.playsDelta)
        XCTAssertNil(rejected.artistsDelta)
        XCTAssertNil(rejected.songsDelta)
        XCTAssertFalse(rejected.listeningHelp.contains("Compared to"))

        // Missing coverage stays distinct from zero in Home metrics.
        let missing = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-02-02", endDate: "2024-02-03")
        )
        let missingRequest = HomeDatabaseRequest(
            sourcePath: "/tmp/dashboard.json",
            startDate: "2024-02-02",
            endDate: "2024-02-03",
            priorStartDate: nil,
            priorEndDate: nil,
            priorLabel: nil,
            priorSuffix: nil,
            artist: nil
        )
        let missingData = HomeMetricsBuilder.build(
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: nil,
            scope: .all,
            statsArchive: nil,
            songsArchive: nil,
            database: HomeDatabaseState(request: missingRequest, current: missing, prior: nil)
        )
        XCTAssertEqual(missingData.listeningTime, "—")
        XCTAssertEqual(missingData.totalPlays, "—")
        XCTAssertEqual(missingData.uniqueArtists, "—")
        XCTAssertEqual(missingData.uniqueSongs, "—")
        XCTAssertFalse(missingData.playsAvailable)
        XCTAssertFalse(missingData.songsAvailable)
        XCTAssertNil(missingData.listeningDelta)
        XCTAssertNil(missingData.playsDelta)
        XCTAssertNil(missingData.artistsDelta)
        XCTAssertNil(missingData.songsDelta)

        // Daily activity series and rankings consume the same scoped summary.
        let twoDayStore = DashboardStore(
            rawRows: [
                DashboardRow(date: "2024-01-31", artist: "Artist A", genre: "Rock", milliseconds: 70_000),
                DashboardRow(date: "2024-02-01", artist: "Artist A", genre: "Rock", milliseconds: 270_000)
            ],
            endDate: try XCTUnwrap(CivilDate.parseISO("2024-02-01"))
        )
        twoDayStore.setCustomRange(days: 2)
        let series = HomeActivitySeriesBuilder.build(
            snapshot: twoDayStore.snapshot,
            period: nil,
            dailyActivity: current.dailyActivity
        )
        XCTAssertEqual(series.buckets.map(\.milliseconds), [70_000, 270_000])
        XCTAssertEqual(series.buckets.map(\.isoStart), ["2024-01-31", "2024-02-01"])

        _ = NSApplication.shared
        let rankings = HomeRankings(frame: .zero)
        rankings.configure(
            scope: .all,
            snapshot: store.snapshot,
            catalog: nil,
            covers: nil,
            alwaysShow: true
        )
        rankings.applyDatabase(state)
        let stacks = rankings.arrangedSubviews.compactMap { $0 as? NSStackView }
        let columns = try XCTUnwrap(stacks.first { $0.arrangedSubviews.first is HomeRankingColumn })
        let songs = try XCTUnwrap(columns.arrangedSubviews.first as? HomeRankingColumn)
        let artists = try XCTUnwrap(columns.arrangedSubviews.last as? HomeRankingColumn)
        let songLabels = songs.accessibilityLabelsForTesting
        let artistLabels = artists.accessibilityLabelsForTesting
        XCTAssertEqual(songLabels.count, 5)
        XCTAssertEqual(artistLabels.count, 5)
        XCTAssertTrue(songLabels.first?.contains("Epsilon") == true)
        XCTAssertTrue(songLabels.first?.contains("7 plays") == true)
        XCTAssertTrue(songLabels.last?.contains("Delta") == true)
        XCTAssertTrue(artistLabels.first?.contains("Sample B") == true)
    }

    @MainActor
    func testHomePlaylistRangeChange() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json")
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/synthetic_snapshot.json")
        try FileManager.default.copyItem(at: fixture, to: dashboard)
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)
        do {
            let db = try Database(store: .file(at: url))
            let connection = try db.connect()
            try connection.execute("""
                INSERT INTO metadata VALUES ('activity_playlist_version','1');
                ALTER TABLE activity_duration ADD COLUMN playlist_id VARCHAR;
                ALTER TABLE activity_duration ADD COLUMN playlist_title VARCHAR;
                UPDATE activity_duration SET playlist_id = 'a', playlist_title = 'First'
                    WHERE artist_key = 'artist a';
                UPDATE activity_duration SET playlist_id = 'b', playlist_title = 'Second'
                    WHERE artist_key IN ('sample f','sample b');
                """)
        }
        try ListeningDatabase.withReadOnlySession(at: url) { session in
            let filtered = ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01", artist: "Artist A")
            XCTAssertEqual(try session.playlists(query: filtered), [HomePlaylist(title: "First", listenedMs: 90000)])
            let empty = ListeningQuery(startDate: "2024-02-01", endDate: "2024-02-01", artist: "Sample C")
            XCTAssertEqual(try session.playlists(query: empty), [])
        }
        let store = DashboardStore.load(path: dashboard.path)
        let controller = DashboardWindowController(store: store, afterImport: true)
        defer { controller.close() }
        let view = controller.homePlaylistsView
        func titles() -> [String] {
            view.playlistTitlesForTesting
        }
        func select(_ month: Int) throws {
            let period = try XCTUnwrap(ListeningPeriod.month(year: 2024, month: month, in: store))
            store.selectPeriod(period)
            controller.render(store.snapshot)
        }
        func settle() async throws {
            for _ in 0..<300 {
                if controller.homeDatabaseCoordinator.state != nil { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTFail("Home query timed out")
        }
        try select(1)
        try await settle()
        XCTAssertEqual(titles(), ["First", "Second"])
        try select(2)
        XCTAssertEqual(titles(), [])
        try await settle()
        XCTAssertEqual(titles(), ["Second", "First"])
        XCTAssertEqual(controller.homeDatabaseCoordinator.state?.playlists?.map(\.listenedMs), [120000, 30000])
        view.update(insights: nil, resolved: true)
        XCTAssertEqual(titles(), ["Second", "First"])
        try select(3)
        try select(1)
        XCTAssertEqual(titles(), ["First", "Second"])
        try select(3)
        try await settle()
        XCTAssertEqual(titles(), [])
    }

    @MainActor
    func testHomeDatabaseCoordinatorLoadsOffMainAndCaches() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/synthetic_snapshot.json")
        let dashboard = dir.appendingPathComponent("dashboard.json")
        try FileManager.default.copyItem(at: fixture, to: dashboard)
        try writeDatabase(to: dir.appendingPathComponent("listening.duckdb"))
        let store = DashboardStore.load(path: dashboard.path)
        let coordinator = HomeDatabaseCoordinator()
        let immediate = coordinator.resolve(
            sourcePath: dashboard.path,
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: nil,
            onChange: { _ in }
        )
        XCTAssertNil(immediate)
        var loaded: HomeDatabaseState?
        for _ in 0..<250 {
            if let state = coordinator.state {
                loaded = state
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let state = try XCTUnwrap(loaded)
        XCTAssertEqual(state.request, coordinator.request)
        XCTAssertNil(state.playlists)
        let view = HomePlaylistsView(frame: .zero)
        view.apply(state, loading: false, covers: nil)
        XCTAssertTrue(view.emptyTextForTesting.contains("Reimport"))
        let cached = coordinator.resolve(
            sourcePath: dashboard.path,
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: nil,
            onChange: { _ in }
        )
        XCTAssertEqual(cached, state)
    }

    func testPartialPeriodMatchedDayPlaysAndSongsDeltas() async throws {
        let dir = try makeTempDirectory("matched-deltas")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")

        let database = try Database(store: .file(at: url))
        let connection = try database.connect()
        try connection.execute("""
            CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL);
            CREATE TABLE activity_duration (
                local_date VARCHAR NOT NULL,
                local_hour TINYINT NOT NULL,
                artist_key VARCHAR,
                artist_name VARCHAR,
                song_key VARCHAR,
                song_title VARCHAR,
                duration_ms BIGINT NOT NULL
            );
            CREATE TABLE daily_song_plays (
                local_date VARCHAR NOT NULL,
                artist_key VARCHAR NOT NULL,
                artist_name VARCHAR NOT NULL,
                song_key VARCHAR NOT NULL,
                song_title VARCHAR NOT NULL,
                plays BIGINT NOT NULL,
                skips BIGINT NOT NULL,
                source VARCHAR NOT NULL
            );
            """)
        let metadata: [(String, String)] = [
            ("schema_version", "1"),
            ("activity_start_date", "2026-09-01"),
            ("activity_end_date", "2026-10-02"),
            ("activity_event_count", "5"),
            ("activity_total_ms", "500000"),
            ("daily_tracks_available", "1"),
            ("daily_tracks_start_date", "2026-09-01"),
            ("daily_tracks_through_date", "2026-10-02")
        ]
        for (k, v) in metadata {
            try connection.execute("INSERT INTO metadata VALUES ('\(k)', '\(v)')")
        }
        try connection.execute("""
            INSERT INTO activity_duration VALUES
            ('2026-09-01', 12, 'a', 'A', 's1', 'S1', 100000),
            ('2026-09-02', 12, 'a', 'A', 's2', 'S2', 100000),
            ('2026-09-03', 12, 'a', 'A', 's3', 'S3', 100000),
            ('2026-09-03', 13, 'a', 'A', 's4', 'S4', 100000),
            ('2026-10-01', 12, 'a', 'A', 's1', 'S1', 100000),
            ('2026-10-02', 12, 'a', 'A', 's2', 'S2', 100000),
            ('2026-10-02', 13, 'a', 'A', 's5', 'S5', 100000);
            INSERT INTO daily_song_plays VALUES
            ('2026-09-01', 'a', 'A', 's1', 'S1', 4, 0, 'daily_tracks_exact'),
            ('2026-09-02', 'a', 'A', 's2', 'S2', 6, 0, 'daily_tracks_exact'),
            ('2026-09-03', 'a', 'A', 's3', 'S3', 50, 0, 'daily_tracks_exact'),
            ('2026-10-01', 'a', 'A', 's1', 'S1', 5, 0, 'daily_tracks_exact'),
            ('2026-10-02', 'a', 'A', 's2', 'S2', 10, 0, 'daily_tracks_exact');
            """)
        _ = connection
        _ = database

        // Request 3 days in Oct (Oct 1–3) against 3 days in Sep (Sep 1–3); Oct 3 is outside coverage.
        // Matched days must strictly be Oct 1–2 vs Sep 1–2 (ignoring Sep 3's 50 plays & 2 extra songs!).
        let request = HomeDatabaseRequest(
            sourcePath: dir.appendingPathComponent("dashboard.json").path,
            startDate: "2026-10-01",
            endDate: "2026-10-03",
            priorStartDate: "2026-09-01",
            priorEndDate: "2026-09-03",
            priorLabel: "Sep 1–3, 2026",
            priorSuffix: "vs Sep 1–3",
            artist: nil
        )
        let loaded = await HomeDatabaseLoader.load(url: url, request: request)
        let state = try XCTUnwrap(loaded)
        XCTAssertEqual(state.current.dailyTracksCoverage, .partial)
        XCTAssertEqual(state.current.activityCoverage, .partial)

        let plays = try XCTUnwrap(state.playsDelta())
        XCTAssertEqual(plays.priorValue, 10) // 4 + 6, NOT 60
        XCTAssertEqual(plays.delta.text, "+50% vs Sep 1–2") // 15 vs 10
        XCTAssertEqual(plays.delta.direction, .up)

        let songs = try XCTUnwrap(state.songsDelta())
        XCTAssertEqual(songs.priorValue, 2) // s1, s2 (NOT s3, s4 on Sep 3)
        XCTAssertEqual(songs.delta.text, "+50% vs Sep 1–2") // 3 (s1, s2, s5) vs 2
        XCTAssertEqual(songs.delta.direction, .up)
    }

    // MARK: - Calendar journal query API

    func testMonthSummariesTrackCoverageCountsPeakAndDailyCounters() throws {
        let dir = try makeTempDirectory("calendar-months")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)

        let months = try ListeningDatabase.monthSummaries(
            at: url,
            yearRange: 2024...2024
        )
        XCTAssertEqual(months.count, 12)
        XCTAssertEqual(months.map(\.monthKey).first, "2024-01")
        XCTAssertEqual(months.map(\.monthKey).last, "2024-12")

        let january = months[0]
        XCTAssertEqual(january.year, 2024)
        XCTAssertEqual(january.month, 1)
        XCTAssertEqual(january.key, "2024-01")
        XCTAssertEqual(january.dayCount, 31)
        XCTAssertEqual(january.coveredDayCount, 1)
        XCTAssertEqual(january.activeDays, 1)
        XCTAssertEqual(january.activeDayCount, 1)
        XCTAssertEqual(january.totalMilliseconds, 70_000)
        XCTAssertEqual(january.plays, 3)
        XCTAssertEqual(january.skips, 1)
        XCTAssertEqual(january.peakDayISO, "2024-01-31")
        XCTAssertEqual(january.peakDay, "2024-01-31")
        XCTAssertEqual(january.peakMilliseconds, 70_000)
        XCTAssertEqual(january.peakDayMilliseconds, 70_000)
        XCTAssertEqual(january.activityCoverage, .partial)
        XCTAssertEqual(january.dailyTracksCoverage, .partial)

        let february = months[1]
        XCTAssertEqual(february.dayCount, 29) // leap year
        XCTAssertEqual(february.coveredDayCount, 1)
        XCTAssertEqual(february.activeDays, 1)
        XCTAssertEqual(february.totalMilliseconds, 270_000)
        XCTAssertEqual(february.plays, 22)
        XCTAssertEqual(february.skips, 0)
        XCTAssertEqual(february.peakDayISO, "2024-02-01")
        XCTAssertEqual(february.peakMilliseconds, 270_000)
        XCTAssertEqual(february.activityCoverage, .partial)
        XCTAssertEqual(february.dailyTracksCoverage, .partial)

        let march = months[2]
        XCTAssertEqual(march.dayCount, 31)
        XCTAssertEqual(march.coveredDayCount, 0)
        XCTAssertEqual(march.activeDays, 0)
        XCTAssertNil(march.totalMilliseconds)
        XCTAssertNil(march.plays)
        XCTAssertNil(march.skips)
        XCTAssertNil(march.peakDayISO)
        XCTAssertEqual(march.peakMilliseconds, 0)
        XCTAssertEqual(march.activityCoverage, .none)
        XCTAssertEqual(march.dailyTracksCoverage, .none)

        // Half-open range and label-order convenience overloads stay equivalent.
        let halfOpen = try ListeningDatabase.monthSummaries(at: url, yearRange: 2024..<2025)
        XCTAssertEqual(halfOpen.count, 12)
        XCTAssertEqual(halfOpen[0], january)
        let multiYear = try ListeningDatabase.monthSummaries(yearRange: 2024...2025, at: url)
        XCTAssertEqual(multiYear.count, 24)
        XCTAssertEqual(multiYear[1], february)
    }

    func testDayRangeSummariesKeepMissingCoverageDistinctAndRankEachDay() throws {
        let dir = try makeTempDirectory("calendar-days")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)

        let days = try ListeningDatabase.dayRangeSummaries(
            at: url,
            startISO: "2024-01-30",
            endISO: "2024-02-02"
        )
        XCTAssertEqual(days.map(\.iso), [
            "2024-01-30", "2024-01-31", "2024-02-01", "2024-02-02"
        ])
        XCTAssertEqual(days.map(\.date), days.map(\.iso))

        let before = days[0]
        XCTAssertNil(before.milliseconds)
        XCTAssertNil(before.plays)
        XCTAssertNil(before.skips)
        XCTAssertNil(before.distinctArtists)
        XCTAssertNil(before.distinctSongs)
        XCTAssertNil(before.topTrack)
        XCTAssertNil(before.topArtist)
        XCTAssertFalse(before.isActive)
        XCTAssertEqual(before.activityCoverage, .none)
        XCTAssertEqual(before.dailyTracksCoverage, .none)

        let firstDay = days[1]
        XCTAssertEqual(firstDay.milliseconds, 70_000)
        XCTAssertEqual(firstDay.plays, 3)
        XCTAssertEqual(firstDay.skips, 1)
        XCTAssertEqual(firstDay.distinctArtists, 2)
        XCTAssertEqual(firstDay.distinctSongs, 2)
        XCTAssertEqual(firstDay.activityCoverage, .full)
        XCTAssertEqual(firstDay.dailyTracksCoverage, .full)
        XCTAssertTrue(firstDay.isActive)
        let firstTrack = try XCTUnwrap(firstDay.topTrack)
        XCTAssertEqual(firstTrack.title, "Alpha Song")
        XCTAssertEqual(firstTrack.artist, "Artist A")
        XCTAssertEqual(firstTrack.milliseconds, 60_000)
        XCTAssertEqual(firstTrack.plays, 2)
        XCTAssertEqual(firstTrack.skips, 1)
        let firstArtist = try XCTUnwrap(firstDay.topArtist)
        XCTAssertEqual(firstArtist.title, "Artist A")
        XCTAssertEqual(firstArtist.milliseconds, 60_000)
        XCTAssertEqual(firstArtist.plays, 2)
        XCTAssertEqual(firstArtist.skips, 1)

        let secondDay = days[2]
        XCTAssertEqual(secondDay.milliseconds, 270_000)
        XCTAssertEqual(secondDay.plays, 22)
        XCTAssertEqual(secondDay.skips, 0)
        XCTAssertEqual(secondDay.distinctArtists, 5)
        XCTAssertEqual(secondDay.distinctSongs, 5)
        XCTAssertEqual(secondDay.topTrack?.title, "Epsilon") // 7 plays leads Daily Tracks
        XCTAssertEqual(secondDay.topTrack?.milliseconds, 30_000)
        XCTAssertEqual(secondDay.topArtist?.title, "Sample B") // 120s leads duration
        XCTAssertEqual(secondDay.topArtist?.milliseconds, 120_000)

        let after = days[3]
        XCTAssertNil(after.milliseconds)
        XCTAssertNil(after.plays)
        XCTAssertNil(after.skips)
        XCTAssertEqual(after.activityCoverage, .none)
        XCTAssertEqual(after.dailyTracksCoverage, .none)

        let single = try ListeningDatabase.dayRangeSummaries(
            startISO: "2024-02-01",
            endISO: "2024-02-01",
            at: url
        )
        XCTAssertEqual(single.count, 1)
        XCTAssertEqual(single[0].iso, "2024-02-01")
        XCTAssertEqual(single[0].milliseconds, 270_000)
    }

    func testDayDetailProvidesTopTracksArtistsSkipsAndHonestCoverage() throws {
        let dir = try makeTempDirectory("calendar-detail")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)

        let january = try ListeningDatabase.dayDetail(at: url, iso: "2024-01-31")
        XCTAssertEqual(january.iso, "2024-01-31")
        XCTAssertEqual(january.date, "2024-01-31")
        XCTAssertEqual(january.isoDay, "2024-01-31")
        XCTAssertEqual(january.totalMilliseconds, 70_000)
        XCTAssertEqual(january.milliseconds, 70_000)
        XCTAssertEqual(january.plays, 3)
        XCTAssertEqual(january.skips, 1)
        XCTAssertEqual(january.distinctArtists, 2)
        XCTAssertEqual(january.distinctSongs, 2)
        XCTAssertEqual(january.activityCoverage, .full)
        XCTAssertEqual(january.dailyTracksCoverage, .full)
        XCTAssertEqual(january.topTracks.map(\.title), ["Alpha Song", "Zeta"])
        XCTAssertEqual(january.topTracks.map(\.plays), [2, 1])
        XCTAssertEqual(january.topTracks.map(\.skips), [1, 0])
        XCTAssertEqual(january.topTracks.map(\.milliseconds), [60_000, 10_000])
        XCTAssertEqual(january.topSongs, january.topTracks)
        XCTAssertEqual(january.topArtists.map(\.title), ["Artist A", "Sample F"])
        XCTAssertEqual(january.topArtists.map(\.milliseconds), [60_000, 10_000])
        XCTAssertEqual(january.topArtists.map(\.plays), [2, 1])
        XCTAssertEqual(january.topArtists.map(\.skips), [1, 0])

        let february = try ListeningDatabase.dayDetail(iso: "2024-02-01", at: url)
        XCTAssertEqual(february.totalMilliseconds, 270_000)
        XCTAssertEqual(february.plays, 22)
        XCTAssertEqual(february.skips, 0)
        XCTAssertEqual(february.topTracks.first?.title, "Epsilon")
        XCTAssertEqual(february.topTracks.first?.plays, 7)
        XCTAssertEqual(february.topArtists.first?.title, "Sample B")

        let missing = try ListeningDatabase.dayDetail(at: url, iso: "2024-02-02")
        XCTAssertNil(missing.totalMilliseconds)
        XCTAssertNil(missing.plays)
        XCTAssertNil(missing.skips)
        XCTAssertNil(missing.distinctArtists)
        XCTAssertNil(missing.distinctSongs)
        XCTAssertTrue(missing.topTracks.isEmpty)
        XCTAssertTrue(missing.topArtists.isEmpty)
        XCTAssertEqual(missing.activityCoverage, .none)
        XCTAssertEqual(missing.dailyTracksCoverage, .none)
    }

    func testCalendarQueriesNeverInferPlaysFromDurationWithoutDailyTracks() throws {
        let dir = try makeTempDirectory("calendar-no-daily")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url, dailyAvailable: false)

        let months = try ListeningDatabase.monthSummaries(at: url, yearRange: 2024...2024)
        XCTAssertEqual(months[0].totalMilliseconds, 70_000)
        XCTAssertNil(months[0].plays)
        XCTAssertNil(months[0].skips)
        XCTAssertEqual(months[0].activityCoverage, .partial)
        XCTAssertEqual(months[0].dailyTracksCoverage, .none)
        XCTAssertEqual(months[1].totalMilliseconds, 270_000)
        XCTAssertNil(months[1].plays)
        XCTAssertNil(months[1].skips)

        let days = try ListeningDatabase.dayRangeSummaries(
            at: url,
            startISO: "2024-01-31",
            endISO: "2024-02-01"
        )
        XCTAssertEqual(days.map(\.milliseconds), [70_000, 270_000])
        XCTAssertEqual(days.map(\.plays), [nil, nil])
        XCTAssertEqual(days.map(\.skips), [nil, nil])
        XCTAssertTrue(days.allSatisfy { $0.dailyTracksCoverage == .none })
        XCTAssertTrue(days.allSatisfy { $0.topTrack?.plays == nil })
        XCTAssertTrue(days.allSatisfy { $0.topTrack?.skips == nil })
        XCTAssertTrue(days.allSatisfy { $0.topArtist?.plays == nil })
        XCTAssertTrue(days.allSatisfy { $0.topArtist?.skips == nil })

        let detail = try ListeningDatabase.dayDetail(at: url, iso: "2024-02-01")
        XCTAssertEqual(detail.totalMilliseconds, 270_000)
        XCTAssertNil(detail.plays)
        XCTAssertNil(detail.skips)
        XCTAssertEqual(detail.dailyTracksCoverage, .none)
        XCTAssertFalse(detail.topTracks.isEmpty)
        XCTAssertTrue(detail.topTracks.allSatisfy { $0.plays == nil && $0.skips == nil })
        XCTAssertTrue(detail.topTracks.allSatisfy { $0.milliseconds != nil })
        XCTAssertEqual(detail.topTracks.first?.title, "Beta Song")
        XCTAssertFalse(detail.topArtists.isEmpty)
        XCTAssertTrue(detail.topArtists.allSatisfy { $0.plays == nil && $0.skips == nil })
        XCTAssertTrue(detail.topArtists.allSatisfy { $0.milliseconds != nil })
    }

    func testReadOnlyCacheReusesHandleAndInvalidatesOnAtomicReplacement() throws {
        let dir = try makeTempDirectory("cache-replacement")
        defer {
            ListeningDatabase.invalidateReadOnlyCache()
            try? FileManager.default.removeItem(at: dir)
        }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)
        ListeningDatabase.invalidateReadOnlyCache()
        let baselineOpens = ListeningDatabase.readOnlyCacheOpenCount()
        let query = ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01")

        let first = try ListeningDatabase.load(at: url, query: query)
        let second = try ListeningDatabase.load(at: url, query: query)
        XCTAssertEqual(first.durationMilliseconds, 340_000)
        XCTAssertEqual(second.durationMilliseconds, 340_000)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 1)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheEntryCount(), 1)

        // Calendar queries share the same validated read-only handle.
        let detail = try ListeningDatabase.dayDetail(at: url, iso: "2024-01-31")
        XCTAssertEqual(detail.totalMilliseconds, 70_000)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 1)

        weak let oldDatabase = ListeningDatabase.readOnlyCachedDatabase(at: url)
        XCTAssertNotNil(oldDatabase)

        let replacement = dir.appendingPathComponent("replacement.duckdb")
        try writeDatabase(to: replacement)
        do {
            let database = try Database(store: .file(at: replacement))
            let connection = try database.connect()
            try connection.execute("""
                UPDATE metadata SET value = '2024-02-02' WHERE key = 'activity_end_date';
                INSERT INTO activity_duration VALUES
                    ('2024-02-02', 4, 'sample z', 'Sample Z', 'omega', 'Omega', 5000);
                """)
            _ = connection
            _ = database
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: replacement)

        let updated = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-02-02", endDate: "2024-02-02")
        )
        XCTAssertEqual(updated.activityCoverage, .full)
        XCTAssertEqual(updated.durationMilliseconds, 5_000)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 2)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheEntryCount(), 1)
        XCTAssertNil(oldDatabase)
        XCTAssertNotNil(ListeningDatabase.readOnlyCachedDatabase(at: url))
    }

    func testReadOnlyCacheClosesPreviousSnapshotOnSwitchAndInvalidation() throws {
        let root = try makeTempDirectory("cache-switch")
        defer {
            ListeningDatabase.invalidateReadOnlyCache()
            try? FileManager.default.removeItem(at: root)
        }
        let dirA = root.appendingPathComponent("snapshots/A", isDirectory: true)
        let dirB = root.appendingPathComponent("snapshots/B", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let urlA = dirA.appendingPathComponent("listening.duckdb")
        let urlB = dirB.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: urlA)
        try writeDatabase(to: urlB)
        ListeningDatabase.invalidateReadOnlyCache()
        let baselineOpens = ListeningDatabase.readOnlyCacheOpenCount()
        let query = ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01")

        _ = try ListeningDatabase.load(at: urlA, query: query)
        weak let handleA = ListeningDatabase.readOnlyCachedDatabase(at: urlA)
        XCTAssertNotNil(handleA)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheEntryCount(), 1)

        _ = try ListeningDatabase.dayRangeSummaries(
            at: urlA,
            startISO: "2024-01-31",
            endISO: "2024-02-01"
        )
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 1)

        _ = try ListeningDatabase.load(at: urlB, query: query)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 2)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheEntryCount(), 1)
        XCTAssertNil(handleA)
        weak let handleB = ListeningDatabase.readOnlyCachedDatabase(at: urlB)
        XCTAssertNotNil(handleB)

        ListeningDatabase.invalidateReadOnlyCache()
        XCTAssertEqual(ListeningDatabase.readOnlyCacheEntryCount(), 0)
        XCTAssertNil(handleB)

        let reopened = try ListeningDatabase.load(at: urlA, query: query)
        XCTAssertEqual(reopened.durationMilliseconds, 340_000)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 3)
    }

    func testSiblingReadersReuseSingleCachedReadOnlyDatabaseOpen() throws {
        let dir = try makeTempDirectory("cache-sibling-readers")
        defer {
            ListeningDatabase.invalidateReadOnlyCache()
            try? FileManager.default.removeItem(at: dir)
        }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)
        do {
            let database = try Database(store: .file(at: url))
            let connection = try database.connect()
            try connection.execute("""
                CREATE TABLE songs_metadata(id INTEGER PRIMARY KEY, schema_version INTEGER, through DATE);
                INSERT INTO songs_metadata VALUES (1, 1, '2024-02-01');
                CREATE TABLE songs_catalog(id VARCHAR PRIMARY KEY, position INTEGER, title VARCHAR, artist VARCHAR);
                INSERT INTO songs_catalog VALUES ('s1', 0, 'Alpha Song', 'Artist A');
                CREATE TABLE songs_monthly(song_id VARCHAR, position INTEGER, month VARCHAR,
                    plays BIGINT, skips BIGINT, milliseconds BIGINT);
                INSERT INTO songs_monthly VALUES ('s1', 0, '2024-02', 3, 0, 30000);
                """)
            _ = connection
            _ = database
        }
        ListeningDatabase.invalidateReadOnlyCache()
        let baselineOpens = ListeningDatabase.readOnlyCacheOpenCount()
        let query = ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01")

        let summary = try ListeningDatabase.load(at: url, query: query)
        XCTAssertEqual(summary.durationMilliseconds, 340_000)
        weak var cached = ListeningDatabase.readOnlyCachedDatabase(at: url)
        XCTAssertNotNil(cached)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 1)

        let timeline = try XCTUnwrap(CalendarDayTimelineCache.querySync(
            at: url, isoDay: "2024-01-31", artistKey: "artist a"))
        XCTAssertEqual(timeline.totalMilliseconds, 60_000)
        XCTAssertTrue(ListeningDatabase.readOnlyCachedDatabase(at: url) === cached)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 1)

        let archive = try XCTUnwrap(SongsDatabaseReader.read(url))
        XCTAssertEqual(archive.songs.map(\.id), ["s1"])
        XCTAssertTrue(ListeningDatabase.readOnlyCachedDatabase(at: url) === cached)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 1)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheEntryCount(), 1)

        ListeningDatabase.invalidateReadOnlyCache()
        XCTAssertEqual(ListeningDatabase.readOnlyCacheEntryCount(), 0)
        XCTAssertNil(ListeningDatabase.readOnlyCachedDatabase(at: url))
        XCTAssertNil(cached)
    }

    func testCalendarQueryValidationMissingAndUnsupportedSchemaErrors() throws {
        let dir = try makeTempDirectory("calendar-errors")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)

        XCTAssertThrowsError(try ListeningDatabase.dayRangeSummaries(
            at: url,
            startISO: "2024-02-02",
            endISO: "2024-02-01"
        )) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, .invalidRange)
        }
        XCTAssertThrowsError(try ListeningDatabase.dayRangeSummaries(
            at: url,
            startISO: "2024-02-30",
            endISO: "2024-03-01"
        )) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, .invalidRange)
        }
        XCTAssertThrowsError(try ListeningDatabase.dayDetail(at: url, iso: "not-a-day")) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, .invalidRange)
        }
        XCTAssertThrowsError(try ListeningDatabase.monthSummaries(
            at: url,
            yearRange: 1800...1801
        )) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, .invalidRange)
        }
        XCTAssertThrowsError(try ListeningDatabase.monthSummaries(
            at: url,
            yearRange: 1900...2100
        )) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, .invalidRange)
        }

        let missing = dir.appendingPathComponent("missing.duckdb")
        XCTAssertThrowsError(try ListeningDatabase.monthSummaries(
            at: missing,
            yearRange: 2024...2024
        )) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, .missingDatabase)
        }
        XCTAssertThrowsError(try ListeningDatabase.dayRangeSummaries(
            at: missing,
            startISO: "2024-01-31",
            endISO: "2024-02-01"
        )) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, .missingDatabase)
        }
        XCTAssertThrowsError(try ListeningDatabase.dayDetail(at: missing, iso: "2024-01-31")) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, .missingDatabase)
        }

        let unsupported = dir.appendingPathComponent("unsupported.duckdb")
        try writeDatabase(to: unsupported, schemaVersion: 2)
        XCTAssertThrowsError(try ListeningDatabase.dayDetail(
            at: unsupported,
            iso: "2024-01-31"
        )) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, .unsupportedSchema(2))
        }
    }
}
