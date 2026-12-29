import DuckDB
import XCTest
@testable import ListeningHistory

final class HomeDashboardReaderTests: XCTestCase {
    private func fixture(legacy: Bool = false, extra: String = "") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        let db = try Database(store: .file(at: url))
        let con = try db.connect()
        try con.execute("""
            CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL);
            INSERT INTO metadata VALUES ('schema_version','1'), ('activity_start_date','2024-02-01'),
                ('activity_end_date','2024-02-02'), ('daily_tracks_available','0');
            CREATE TABLE activity_duration(local_date VARCHAR, local_hour TINYINT, artist_key VARCHAR,
                artist_name VARCHAR, song_key VARCHAR, song_title VARCHAR, duration_ms BIGINT, genre VARCHAR);
            CREATE TABLE daily_song_plays(local_date VARCHAR, artist_key VARCHAR, artist_name VARCHAR,
                song_key VARCHAR, song_title VARCHAR, plays BIGINT, skips BIGINT, source VARCHAR);
            INSERT INTO activity_duration VALUES
                ('2024-02-01', 1, 'a b', 'A B', 'one', 'One', 1000, 'Pop'),
                ('2024-02-01', 2, 'a b', 'A B', 'two', 'Two', 2000, 'Pop'),
                ('2024-02-01', 3, 'a b', 'A   b', 'one', 'One', 4000, 'Pop'),
                ('2024-02-01', 4, 'a-b', 'A-B', 'one', 'One', 5000, 'Pop'),
                ('2024-02-01', 5, NULL, NULL, NULL, NULL, 6000, NULL),
                ('2024-02-02', 6, NULL, NULL, NULL, NULL, 7000, NULL);
            """)
        if legacy {
            try con.execute("ALTER TABLE activity_duration DROP COLUMN genre")
        } else {
            try con.execute("INSERT INTO metadata VALUES ('activity_genre_version','1')")
        }
        if !extra.isEmpty { try con.execute(extra) }
        return url
    }

    private func request(_ artist: String? = nil) -> HomeDatabaseRequest {
        HomeDatabaseRequest(sourcePath: "dashboard.json", startDate: "2024-01-31", endDate: "2024-02-01",
                            priorStartDate: nil, priorEndDate: nil, priorLabel: nil, priorSuffix: nil,
                            artist: artist)
    }

    func testProjectionMatchesDashboardAndPreservesUnassignedTime() async throws {
        let url = try fixture()
        let day = "2024-02-01"
        let expected = [
            DashboardRow(date: day, artist: "A   b", genre: "Pop", milliseconds: 4000),
            DashboardRow(date: day, artist: "A B", genre: "Pop", milliseconds: 3000),
            DashboardRow(date: day, artist: "A-B", genre: "Pop", milliseconds: 5000),
            DashboardRow(date: day, artist: nil, genre: nil, milliseconds: 6000)
        ]
        let path = url.deletingLastPathComponent().appendingPathComponent("dashboard.json")
        try JSONEncoder().encode(DashboardDocument(schemaVersion: 1, endDate: day, rows: expected)).write(to: path)
        let legacy = try ListeningDataLoader.load(atPath: path.path)
        try ListeningDatabase.withReadOnlySession(at: url) { session in
            let rows = try XCTUnwrap(session.dashboardRows(startDate: day, endDate: day))
            XCTAssertEqual(rows, legacy.document.rows)
            let scoped = DashboardStore(rawRows: rows, endDate: legacy.endDate)
            XCTAssertEqual(scoped.snapshot.unassignedArtist?.milliseconds, 6000)
            XCTAssertThrowsError(try session.dashboardRows(startDate: "2024-02-02", endDate: day))
            XCTAssertThrowsError(try session.dashboardRows(startDate: "1900-01-01", endDate: day))
        }
        let state = await HomeDatabaseLoader.load(beside: path.path, request: request())
        XCTAssertEqual(state?.current.activityCoverage, .partial)
        let genres = try XCTUnwrap(state?.genres)
        XCTAssertEqual(genres.items, DashboardStore.load(path: path.path).snapshot.genreBreakdown)
        XCTAssertEqual(genres.totalMilliseconds, 18000)
    }

    func testCanonicalArtistWindowSharesAndUnknownGenre() async throws {
        let url = try fixture()
        let state = await HomeDatabaseLoader.load(url: url, request: request("a   B"))
        let item = try XCTUnwrap(state?.genres?.items.first)
        XCTAssertEqual(item.milliseconds, 7000)
        XCTAssertEqual(item.windowMilliseconds, 12000)
        XCTAssertEqual(item.shareOfWindowGenre, 7.0 / 12, accuracy: 0.00001)
        let unknown = try fixture(extra: "UPDATE activity_duration SET genre = NULL")
        let all = await HomeDatabaseLoader.load(url: unknown, request: request())
        XCTAssertEqual(all?.genres?.items.count, 1)
        XCTAssertEqual(all?.genres?.items.first?.isUnknown, true)
        XCTAssertEqual(all?.genres?.items.first?.milliseconds, 18000)
    }

    func testProgressiveLoaderPublishesCurrentBeforeDeferredStages() async throws {
        let url = try fixture(extra: """
            INSERT INTO metadata VALUES ('activity_playlist_version', '1');
            ALTER TABLE activity_duration ADD COLUMN playlist_id VARCHAR;
            ALTER TABLE activity_duration ADD COLUMN playlist_title VARCHAR;
            UPDATE activity_duration SET playlist_id = 'pl-1', playlist_title = 'Synthetic Mix'
                WHERE local_date = '2024-02-01' AND local_hour = 1;
            """)
        final class StageRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var stages: [HomeDatabaseLoadStage] = []
            func append(_ stage: HomeDatabaseLoadStage) { lock.withLock { stages.append(stage) } }
            func snapshot() -> [HomeDatabaseLoadStage] { lock.withLock { stages } }
        }
        let genreGate = DispatchSemaphore(value: 0)
        let recorder = StageRecorder()
        HomeDatabaseLoader.setStageHook { stage in
            recorder.append(stage)
            if stage == .genres {
                genreGate.wait()
            }
        }
        defer {
            genreGate.signal()
            HomeDatabaseLoader.setStageHook(nil)
        }

        let req = HomeDatabaseRequest(
            sourcePath: "dashboard.json",
            startDate: "2024-02-01",
            endDate: "2024-02-01",
            priorStartDate: nil,
            priorEndDate: nil,
            priorLabel: nil,
            priorSuffix: nil,
            artist: nil
        )
        let progress = HomeDatabaseLoader.loadProgressively(url: url, request: req)
        var updates: [HomeDatabaseState] = []
        for await update in progress.updates {
            updates.append(update)
            if updates.count == 1 {
                // First emission has current metrics/heatmap/rankings ready while genres & playlists wait.
                XCTAssertEqual(update.current.durationMilliseconds, 18_000)
                XCTAssertEqual(update.current.heatmap.coverage, .full)
                XCTAssertTrue(update.isPending(.genres))
                XCTAssertTrue(update.isPending(.playlists))
                XCTAssertFalse(update.isComplete)
                genreGate.signal()
            }
        }
        let completed = await progress.completion.value
        let finalState = try XCTUnwrap(completed)
        XCTAssertTrue(finalState.isComplete)
        XCTAssertEqual(finalState.current.durationMilliseconds, 18_000)
        XCTAssertEqual(finalState.genres?.totalMilliseconds, 18_000)
        XCTAssertEqual(finalState.playlists?.map(\.title), ["Synthetic Mix"])
        XCTAssertGreaterThanOrEqual(updates.count, 2)
        XCTAssertEqual(recorder.snapshot(), [.genres, .playlists])
    }

    func testRollupFastPathMatchesLiveSQLAndFallsBackCleanly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        func buildDB(name: String, withRollups: Bool) throws -> URL {
            let url = dir.appendingPathComponent(name)
            let db = try Database(store: .file(at: url))
            let con = try db.connect()
            try con.execute("""
                CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL);
                INSERT INTO metadata VALUES
                    ('schema_version', '1'),
                    ('activity_start_date', '2023-12-20'),
                    ('activity_end_date', '2024-03-10'),
                    ('daily_tracks_available', '1'),
                    ('daily_tracks_start_date', '2024-02-01'),
                    ('daily_tracks_through_date', '2024-03-10');
                CREATE TABLE activity_duration (
                    local_date VARCHAR NOT NULL, local_hour TINYINT NOT NULL,
                    artist_key VARCHAR, artist_name VARCHAR,
                    song_key VARCHAR, song_title VARCHAR,
                    duration_ms BIGINT NOT NULL
                );
                CREATE TABLE daily_song_plays (
                    local_date VARCHAR NOT NULL,
                    artist_key VARCHAR NOT NULL, artist_name VARCHAR NOT NULL,
                    song_key VARCHAR NOT NULL, song_title VARCHAR NOT NULL,
                    plays BIGINT NOT NULL, skips BIGINT NOT NULL, source VARCHAR NOT NULL
                );
                INSERT INTO activity_duration VALUES
                    ('2023-12-20', 8,  'alpha', 'Alpha', 's1', 'Song One',   20000),
                    ('2024-01-15', 9,  'alpha', 'Alpha', 's1', 'Song One',   60000),
                    ('2024-02-05', 14, 'alpha', 'Alpha', 's1', 'Song One',   30000),
                    ('2024-02-05', 15, 'beta',  'Beta',  's2', 'Song Two',   90000),
                    ('2024-03-10', 20, 'beta',  'Beta',  's2', 'Song Two',   40000);
                INSERT INTO daily_song_plays VALUES
                    ('2024-02-05', 'alpha', 'Alpha', 's1', 'Song One', 3, 1, 'daily_tracks_exact'),
                    ('2024-02-05', 'beta',  'Beta',  's2', 'Song Two', 5, 0, 'daily_tracks_exact'),
                    ('2024-03-10', 'alpha', 'Alpha', 's1', 'Song One', 4, 0, 'daily_tracks_exact');
                """)
            if withRollups {
                try con.execute("""
                    INSERT INTO metadata VALUES ('home_rollup_version', '1');
                    CREATE TABLE home_daily (
                        local_date VARCHAR PRIMARY KEY, duration_ms BIGINT, plays BIGINT
                    );
                    CREATE TABLE home_hourly (
                        local_date VARCHAR NOT NULL, local_hour TINYINT NOT NULL,
                        duration_ms BIGINT NOT NULL, PRIMARY KEY (local_date, local_hour)
                    );
                    CREATE TABLE home_summary (
                        period_key VARCHAR PRIMARY KEY, duration_ms BIGINT, plays BIGINT,
                        distinct_artists BIGINT, distinct_songs BIGINT
                    );
                    CREATE TABLE home_top_songs (
                        period_key VARCHAR NOT NULL, rank INTEGER NOT NULL,
                        artist_key VARCHAR, artist_name VARCHAR,
                        song_key VARCHAR NOT NULL, song_title VARCHAR,
                        plays BIGINT, skips BIGINT, duration_ms BIGINT,
                        PRIMARY KEY (period_key, rank)
                    );
                    CREATE TABLE home_top_artists (
                        period_key VARCHAR NOT NULL, rank INTEGER NOT NULL,
                        artist_key VARCHAR NOT NULL, artist_name VARCHAR,
                        duration_ms BIGINT, plays BIGINT, skips BIGINT,
                        PRIMARY KEY (period_key, rank)
                    );
                    INSERT INTO home_daily VALUES
                        ('2023-12-20', 20000, NULL),
                        ('2024-01-15', 60000, NULL),
                        ('2024-02-05', 120000, 8),
                        ('2024-03-10', 40000, 4);
                    INSERT INTO home_hourly VALUES
                        ('2023-12-20', 8, 20000),
                        ('2024-01-15', 9, 60000),
                        ('2024-02-05', 14, 30000),
                        ('2024-02-05', 15, 90000),
                        ('2024-03-10', 20, 40000);
                    INSERT INTO home_summary VALUES
                        ('all', 240000, 12, 2, 2),
                        ('2024', 220000, 12, 2, 2),
                        ('2024-01', 60000, NULL, 1, 1),
                        ('2024-02', 120000, 8, 2, 2),
                        ('2024-03', 40000, 4, 1, 1);
                    INSERT INTO home_top_songs VALUES
                        ('all', 1, 'alpha', 'Alpha', 's1', 'Song One', 7, 1, 110000),
                        ('all', 2, 'beta',  'Beta',  's2', 'Song Two', 5, 0, 130000),
                        ('2024', 1, 'alpha', 'Alpha', 's1', 'Song One', 7, 1, 90000),
                        ('2024', 2, 'beta',  'Beta',  's2', 'Song Two', 5, 0, 130000),
                        ('2024-01', 1, 'alpha', 'Alpha', 's1', 'Song One', NULL, NULL, 60000),
                        ('2024-02', 1, 'beta',  'Beta',  's2', 'Song Two', 5, 0, 90000),
                        ('2024-02', 2, 'alpha', 'Alpha', 's1', 'Song One', 3, 1, 30000),
                        ('2024-03', 1, 'alpha', 'Alpha', 's1', 'Song One', 4, 0, 0),
                        ('2024-03', 2, 'beta',  'Beta',  's2', 'Song Two', 0, 0, 40000);
                    INSERT INTO home_top_artists VALUES
                        ('all', 1, 'beta',  'Beta',  130000, 5, 0),
                        ('all', 2, 'alpha', 'Alpha', 110000, 7, 1),
                        ('2024', 1, 'beta',  'Beta',  130000, 5, 0),
                        ('2024', 2, 'alpha', 'Alpha', 90000,  7, 1),
                        ('2024-01', 1, 'alpha', 'Alpha', 60000, NULL, NULL),
                        ('2024-02', 1, 'beta',  'Beta',  90000, 5, 0),
                        ('2024-02', 2, 'alpha', 'Alpha', 30000, 3, 1),
                        ('2024-03', 1, 'beta',  'Beta',  40000, 0, 0),
                        ('2024-03', 2, 'alpha', 'Alpha', 0,     4, 0);
                    """)
            }
            return url
        }

        let liveURL = try buildDB(name: "live.duckdb", withRollups: false)
        let rollupURL = try buildDB(name: "rollup.duckdb", withRollups: true)

        let queries: [ListeningQuery] = [
            ListeningQuery(startDate: "2023-12-20", endDate: "2024-03-10"),
            ListeningQuery(startDate: "2024-01-01", endDate: "2024-12-31"),
            ListeningQuery(startDate: "2024-01-01", endDate: "2024-01-31"),
            ListeningQuery(startDate: "2024-02-01", endDate: "2024-02-29"),
            ListeningQuery(startDate: "2024-03-01", endDate: "2024-03-10"),
            ListeningQuery(startDate: "2024-02-01", endDate: "2024-02-15"), // arbitrary range fallback
            ListeningQuery(startDate: "2023-12-20", endDate: "2024-03-10", artist: "Alpha") // artist filter fallback
        ]
        for query in queries {
            let live = try ListeningDatabase.load(at: liveURL, query: query)
            let rolled = try ListeningDatabase.load(at: rollupURL, query: query)
            XCTAssertEqual(rolled, live, "Mismatch for \(query)")
        }

        let coverage = ListeningDatabaseCoverage(
            activityStartDate: "2023-12-20",
            activityEndDate: "2024-03-10",
            dailyTracksAvailable: true,
            dailyTracksStartDate: "2024-02-01",
            dailyTracksThroughDate: "2024-03-10"
        )
        XCTAssertEqual(ListeningDatabase.rollupPeriodKey(for: queries[0], coverage: coverage), "all")
        XCTAssertEqual(ListeningDatabase.rollupPeriodKey(for: queries[1], coverage: coverage), "2024")
        XCTAssertEqual(ListeningDatabase.rollupPeriodKey(for: queries[2], coverage: coverage), "2024-01")
        XCTAssertEqual(ListeningDatabase.rollupPeriodKey(for: queries[3], coverage: coverage), "2024-02")
        XCTAssertEqual(ListeningDatabase.rollupPeriodKey(for: queries[4], coverage: coverage), "2024-03")
        XCTAssertNil(ListeningDatabase.rollupPeriodKey(for: queries[5], coverage: coverage))
        XCTAssertNil(ListeningDatabase.rollupPeriodKey(for: queries[6], coverage: coverage))

        // Verify the rollup table is actually used (not silently recomputing base rows),
        // and that missing rollup rows fall back cleanly to live SQL.
        let probeURL = try buildDB(name: "probe.duckdb", withRollups: true)
        do {
            let db = try Database(store: .file(at: probeURL))
            let con = try db.connect()
            try con.execute("UPDATE home_summary SET duration_ms = 244444 WHERE period_key = 'all'")
            try con.execute("DELETE FROM home_summary WHERE period_key = '2024-02'")
        }
        let allFromRollup = try ListeningDatabase.load(at: probeURL, query: queries[0])
        XCTAssertEqual(allFromRollup.durationMilliseconds, 244_444)
        let febFallback = try ListeningDatabase.load(at: probeURL, query: queries[3])
        XCTAssertEqual(febFallback.durationMilliseconds, 120_000)
        XCTAssertEqual(febFallback.plays, 8)
    }

    @MainActor
    func testAllTimeDistinctSongsAndPreloadEmitSidebarCount() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        func makeDB(name: String, rollupCount: Int?) throws -> URL {
            let url = dir.appendingPathComponent(name)
            let db = try Database(store: .file(at: url))
            let con = try db.connect()
            try con.execute("""
                CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL);
                INSERT INTO metadata VALUES
                    ('schema_version', '1'),
                    ('activity_start_date', '2024-01-01'),
                    ('activity_end_date', '2024-01-02'),
                    ('daily_tracks_available', '0');
                CREATE TABLE activity_duration (
                    local_date VARCHAR NOT NULL, local_hour TINYINT NOT NULL,
                    artist_key VARCHAR, artist_name VARCHAR,
                    song_key VARCHAR, song_title VARCHAR,
                    duration_ms BIGINT NOT NULL
                );
                CREATE TABLE daily_song_plays (
                    local_date VARCHAR NOT NULL,
                    artist_key VARCHAR NOT NULL, artist_name VARCHAR NOT NULL,
                    song_key VARCHAR NOT NULL, song_title VARCHAR NOT NULL,
                    plays BIGINT NOT NULL, skips BIGINT NOT NULL, source VARCHAR NOT NULL
                );
                INSERT INTO activity_duration VALUES
                    ('2024-01-01', 10, 'alpha', 'Alpha', 's1', 'Song One', 60000),
                    ('2024-01-02', 11, 'beta',  'Beta',  's2', 'Song Two', 60000);
                """)
            if let rollupCount {
                try con.execute("""
                    CREATE TABLE home_summary (
                        period_key VARCHAR PRIMARY KEY, duration_ms BIGINT, plays BIGINT,
                        distinct_artists BIGINT, distinct_songs BIGINT
                    );
                    INSERT INTO home_summary VALUES ('all', 120000, NULL, 2, \(rollupCount));
                    """)
            }
            return url
        }

        // Prefers home_summary ('all') when present; falls back to distinctSongsCount otherwise.
        let withRollup = try makeDB(name: "listening.duckdb", rollupCount: 9)
        XCTAssertEqual(try ListeningDatabase.allTimeDistinctSongs(at: withRollup), 9)

        let withoutRollup = try makeDB(name: "no-rollups.duckdb", rollupCount: nil)
        XCTAssertEqual(try ListeningDatabase.allTimeDistinctSongs(at: withoutRollup), 2)

        let coordinator = DashboardPreloadCoordinator()
        let gotCount = expectation(description: "preload emits archiveSongCount")
        var observed: Int?
        coordinator.start(beside: withRollup.path) { update in
            if case .archiveSongCount(let count) = update {
                observed = count
                gotCount.fulfill()
            }
        }
        await fulfillment(of: [gotCount], timeout: 5.0)
        XCTAssertEqual(observed, 9)
    }
}
