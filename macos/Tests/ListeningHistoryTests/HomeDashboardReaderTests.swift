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

    func testLegacySchemaKeepsSQLMetricsWithoutGenreOverride() async throws {
        let url = try fixture(legacy: true)
        let state = await HomeDatabaseLoader.load(url: url, request: request())
        XCTAssertEqual(state?.current.durationMilliseconds, 18000)
        XCTAssertNil(state?.genres)
    }

    func testInvalidEventsCannotHideInPositiveGroups() throws {
        let url = try fixture(extra: "UPDATE activity_duration SET duration_ms = -1 WHERE local_hour = 1")
        try ListeningDatabase.withReadOnlySession(at: url) { session in
            XCTAssertThrowsError(try session.dashboardRows(startDate: "2024-02-01", endDate: "2024-02-01"))
        }
    }
}
