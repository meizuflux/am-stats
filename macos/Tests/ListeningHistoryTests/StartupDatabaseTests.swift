import DuckDB
import Foundation
import XCTest
@testable import ListeningHistory

/// Synthetic regressions for database launch, store bootstrap boundaries,
/// settings/artwork path guards and startup preload behavior.
final class StartupDatabaseTests: XCTestCase {
    private func tempDirectory(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("startup-db-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func sqlString(_ value: String?) -> String {
        guard let value else { return "NULL" }
        return "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }

    private func writeDatabase(
        to url: URL,
        metadata: [(String, String)],
        rows: [(date: String, artist: String?, genre: String?, milliseconds: Int64)],
        includeGenreColumn: Bool = true,
        includeSongs: Bool = false
    ) throws {
        try? FileManager.default.removeItem(at: url)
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
                duration_ms BIGINT NOT NULL\(includeGenreColumn ? ", genre VARCHAR" : ""));
            CREATE TABLE daily_song_plays (
                local_date VARCHAR NOT NULL,
                artist_key VARCHAR NOT NULL,
                artist_name VARCHAR NOT NULL,
                song_key VARCHAR NOT NULL,
                song_title VARCHAR NOT NULL,
                plays BIGINT NOT NULL,
                skips BIGINT NOT NULL,
                source VARCHAR NOT NULL);
            """)
        for (key, value) in metadata {
            try connection.execute(
                "INSERT INTO metadata VALUES (\(sqlString(key)), \(sqlString(value)))"
            )
        }
        for row in rows {
            let artistKey = row.artist.map(ListeningDatabase.canonicalArtistKey)
            let genreColumn = includeGenreColumn ? ", genre" : ""
            let genreValue = includeGenreColumn ? ", \(sqlString(row.genre))" : ""
            try connection.execute("""
                INSERT INTO activity_duration
                    (local_date, local_hour, artist_key, artist_name, song_key, song_title, duration_ms\(genreColumn))
                VALUES (\(sqlString(row.date)), 0, \(sqlString(artistKey)), \(sqlString(row.artist)),
                        NULL, NULL, \(row.milliseconds)\(genreValue))
                """)
        }
        if includeSongs {
            try connection.execute("""
                CREATE TABLE songs_metadata (id INTEGER PRIMARY KEY, schema_version INTEGER, through DATE);
                CREATE TABLE songs_catalog (id VARCHAR PRIMARY KEY, position INTEGER, title VARCHAR, artist VARCHAR);
                CREATE TABLE songs_monthly (song_id VARCHAR, position INTEGER, month VARCHAR,
                    plays BIGINT, skips BIGINT, milliseconds BIGINT);
                INSERT INTO songs_metadata VALUES (1, 1, DATE '2024-03-15');
                INSERT INTO songs_catalog VALUES ('s1', 0, 'Song One', 'Artist A');
                INSERT INTO songs_catalog VALUES ('s2', 1, 'Song Two', 'Artist A');
                INSERT INTO songs_monthly VALUES ('s1', 0, '2024-03', 5, 0, 300000);
                INSERT INTO songs_monthly VALUES ('s2', 0, '2024-03', 2, 0, 100000);
                """)
        }
        withExtendedLifetime(connection) {}
        withExtendedLifetime(database) {}
    }

    private func standardMetadata() -> [(String, String)] {
        [
            ("schema_version", "1"),
            ("activity_start_date", "2024-01-01"),
            ("activity_end_date", "2024-03-15"),
            ("activity_event_count", "4"),
            ("activity_total_ms", "6500"),
            ("daily_tracks_available", "0"),
            ("daily_tracks_start_date", ""),
            ("daily_tracks_through_date", "")
        ]
    }

    func testLocationAcceptsDirectDatabaseAndLegacySiblingPaths() throws {
        let dir = try tempDirectory("location")
        let database = dir.appendingPathComponent("listening.duckdb")
        try Data("placeholder".utf8).write(to: database)
        let legacy = dir.appendingPathComponent("dashboard.json")
        try Data("{}".utf8).write(to: legacy)

        XCTAssertEqual(
            ListeningDatabaseLocation.url(beside: database.path)?.standardizedFileURL.path,
            database.standardizedFileURL.path
        )
        XCTAssertEqual(
            ListeningDatabaseLocation.url(beside: legacy.path)?.standardizedFileURL.path,
            database.standardizedFileURL.path
        )
        XCTAssertNil(ListeningDatabaseLocation.url(
            beside: dir.appendingPathComponent("other.json").path))
        XCTAssertNil(ListeningDatabaseLocation.url(
            beside: dir.appendingPathComponent("missing.duckdb").path))
        XCTAssertTrue(ListeningDatabaseLocation.acceptsSourcePath(database.path))
        XCTAssertTrue(ListeningDatabaseLocation.acceptsSourcePath(legacy.path))
        XCTAssertFalse(ListeningDatabaseLocation.acceptsSourcePath(
            dir.appendingPathComponent("other.json").path))
    }

    func testDashboardStoreLoadsDatabaseWithArchiveBoundariesFiltersAndCacheReuse() throws {
        let dir = try tempDirectory("store")
        let database = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(
            to: database,
            metadata: standardMetadata(),
            rows: [
                ("2024-01-01", "Artist A", "Genre X", 1_000),
                ("2024-03-14", "Artist A", nil, 500),
                ("2024-03-15", "Artist A", "Genre X", 2_000),
                ("2024-03-15", "Artist B", "Genre Y", 3_000),
                ("2024-03-16", "Artist C", "Genre Z", 9_999)
            ]
        )
        ListeningDatabase.invalidateReadOnlyCache()
        let baselineOpens = ListeningDatabase.readOnlyCacheOpenCount()

        let store = DashboardStore.load(path: database.path)
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.sourcePath, database.path)
        XCTAssertEqual(store.endDate.isoString, "2024-03-15")
        XCTAssertEqual(
            store.allTimeStartDayNumber,
            try XCTUnwrap(CivilDate.parseISO("2024-01-01")).dayNumber
        )
        XCTAssertEqual(store.allTimeDayCount, 75)
        XCTAssertEqual(store.entries.count, 4)
        XCTAssertEqual(store.computeTotalMilliseconds(for: .allTime), 6_500)
        XCTAssertEqual(store.snapshot.totalMilliseconds, 5_500)

        store.setRange(.allTime)
        let allTime = store.snapshot
        XCTAssertEqual(allTime.dayCount, 75)
        XCTAssertEqual(allTime.dailySeries.count, 75)
        XCTAssertEqual(allTime.dailySeries.first?.isoDay, "2024-01-01")
        XCTAssertEqual(allTime.dailySeries.last?.isoDay, "2024-03-15")
        XCTAssertEqual(allTime.totalMilliseconds, 6_500)

        XCTAssertTrue(store.toggleArtist(named: "Artist A"))
        XCTAssertEqual(store.snapshot.totalMilliseconds, 3_500)
        XCTAssertTrue(store.clearArtistFilter())
        XCTAssertEqual(store.snapshot.totalMilliseconds, 6_500)

        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 1)
        let summary = try ListeningDatabase.load(
            at: database,
            query: ListeningQuery(startDate: "2024-03-14", endDate: "2024-03-15")
        )
        XCTAssertEqual(summary.durationMilliseconds, 5_500)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 1)
    }

    func testDashboardStoreDatabaseLoadToleratesMissingGenreColumnAndTrailingSparseDays() throws {
        let dir = try tempDirectory("sparse")
        let database = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(
            to: database,
            metadata: standardMetadata(),
            rows: [("2024-03-12", "Artist A", nil, 120_000)],
            includeGenreColumn: false
        )
        let store = DashboardStore.load(path: database.path)
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.sourcePath, database.path)
        XCTAssertEqual(store.endDate.isoString, "2024-03-15")
        XCTAssertEqual(store.allTimeStartDayNumber,
                       try XCTUnwrap(CivilDate.parseISO("2024-01-01")).dayNumber)
        XCTAssertEqual(store.allTimeDayCount, 75)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.computeTotalMilliseconds(for: .allTime), 120_000)
    }

    func testSettingsInspectorAcceptsDatabaseSourcePath() throws {
        let dir = try tempDirectory("settings")
        let database = dir.appendingPathComponent("listening.duckdb")
        try Data("placeholder".utf8).write(to: database)

        XCTAssertEqual(
            SettingsDataInspector.snapshotURL(for: database.path)?.standardizedFileURL.path,
            database.standardizedFileURL.path
        )
        XCTAssertEqual(
            SettingsDataInspector.dataDirectoryURL(for: database.path)?.standardizedFileURL.path,
            dir.standardizedFileURL.path
        )
        XCTAssertTrue(SettingsDataInspector.snapshotExists(for: database.path))
        let statuses = SettingsDataInspector.siblingStatuses(for: database.path)
        XCTAssertEqual(statuses.first?.fileName, "listening.duckdb")
        XCTAssertEqual(statuses.first?.isAvailable, true)
    }

    func testArtworkCatalogIndexLoadsSongsFromDatabaseDirectPath() async throws {
        let dir = try tempDirectory("artwork")
        let database = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(
            to: database,
            metadata: standardMetadata(),
            rows: [],
            includeSongs: true
        )
        let loaded = await ArtworkCatalogIndex.load(beside: database.path)
        let index = try XCTUnwrap(loaded)
        XCTAssertEqual(index.resolve(title: nil, artist: "Artist A")?.id, "s1")
        XCTAssertEqual(index.resolve(title: "Song Two", artist: "Artist A")?.id, "s2")
        XCTAssertEqual(index.resolveCatalogID(title: "Song One", artist: "Artist A"), "s1")
    }
}
