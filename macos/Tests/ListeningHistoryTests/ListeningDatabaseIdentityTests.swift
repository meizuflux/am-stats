import DuckDB
import XCTest
@testable import ListeningHistory

final class ListeningDatabaseIdentityTests: XCTestCase {
    private struct BodyError: Error {}

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("listening-db-identity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func query(_ artist: String? = nil, artistKey: String? = nil) -> ListeningQuery {
        ListeningQuery(startDate: "2024-02-01", endDate: "2024-02-01", artist: artist, artistKey: artistKey)
    }

    private func assertDatabaseError(
        _ expected: ListeningDatabaseError, file: StaticString = #filePath,
        line: UInt = #line, _ body: () throws -> Any
    ) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, expected, file: file, line: line)
        }
    }

    private func writeDatabase(to url: URL, schemaVersion: Int = 1) throws {
        let database = try Database(store: .file(at: url))
        let connection = try database.connect()
        try connection.execute("""
            CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL);
            CREATE TABLE activity_duration (local_date VARCHAR NOT NULL, local_hour TINYINT NOT NULL, artist_key VARCHAR, artist_name VARCHAR, song_key VARCHAR, song_title VARCHAR, duration_ms BIGINT NOT NULL);
            CREATE TABLE daily_song_plays (local_date VARCHAR NOT NULL, artist_key VARCHAR NOT NULL, artist_name VARCHAR NOT NULL, song_key VARCHAR NOT NULL, song_title VARCHAR NOT NULL, plays BIGINT NOT NULL, skips BIGINT NOT NULL, source VARCHAR NOT NULL);
            INSERT INTO metadata VALUES ('schema_version', '\(schemaVersion)'), ('activity_start_date', '2024-02-01'), ('activity_end_date', '2024-02-01'), ('daily_tracks_available', '1'), ('daily_tracks_start_date', '2024-02-01'), ('daily_tracks_through_date', '2024-02-01');
            INSERT INTO activity_duration VALUES
                ('2024-02-01', 10, 'artist a', 'Artist A', 'alpha song', 'Alpha Song', 60000),
                ('2024-02-01', 11, 'artist a', 'ARTIST   A', 'beta song', 'Beta Song', 30000),
                ('2024-02-01', 12, 'artist-a', 'Artist-A', 'gamma song', 'Gamma Song', 50000),
                ('2024-02-01', 13, 'café', 'Café', 'cafe song', 'Cafe Song', 20000),
                ('2024-02-01', 14, 'cafe', 'Cafe', 'plain song', 'Plain Song', 10000);
            INSERT INTO daily_song_plays VALUES
                ('2024-02-01', 'artist a', 'Artist A', 'alpha song', 'Alpha Song', 4, 0, 'daily_tracks_exact'),
                ('2024-02-01', 'artist a', 'ARTIST   A', 'beta song', 'Beta Song', 3, 0, 'daily_tracks_exact'),
                ('2024-02-01', 'artist-a', 'Artist-A', 'gamma song', 'Gamma Song', 5, 0, 'daily_tracks_exact'),
                ('2024-02-01', 'café', 'Café', 'cafe song', 'Cafe Song', 2, 0, 'daily_tracks_exact'),
                ('2024-02-01', 'cafe', 'Cafe', 'plain song', 'Plain Song', 1, 0, 'daily_tracks_exact');
            """)
        _ = connection
        _ = database
    }

    func testArtistNameMapsToCanonicalKeyAcrossActivityAndPlaysWithoutMergingIdentities() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)

        let variant = try ListeningDatabase.load(at: url, query: query("  aRtIsT   A  "))
        XCTAssertEqual(variant.durationMilliseconds, 90_000)
        XCTAssertEqual(variant.plays, 7)
        XCTAssertEqual(variant.distinctArtists, 1)
        XCTAssertEqual(variant.distinctSongs, 2)
        XCTAssertEqual(variant.topSongs.map(\.title), ["Alpha Song", "Beta Song"])
        XCTAssertEqual(variant.topSongs.map(\.milliseconds), [60_000, 30_000])
        XCTAssertEqual(variant.topSongs.map(\.plays), [4, 3])
        XCTAssertEqual(variant.topArtists.map(\.milliseconds), [90_000])
        XCTAssertEqual(variant.topArtists.map(\.plays), [7])

        let byKey = try ListeningDatabase.load(at: url, query: query(artistKey: "ARTIST A"))
        XCTAssertEqual([byKey.durationMilliseconds, Int64(byKey.plays ?? -1)], [90_000, 7])

        let punctuation = try ListeningDatabase.load(at: url, query: query("Artist-A"))
        XCTAssertEqual(punctuation.durationMilliseconds, 50_000)
        XCTAssertEqual(punctuation.plays, 5)
        XCTAssertEqual(punctuation.topSongs.map(\.title), ["Gamma Song"])

        let composed = try ListeningDatabase.load(at: url, query: query("CAFE\u{0301}"))
        XCTAssertEqual(composed.durationMilliseconds, 20_000)
        XCTAssertEqual(composed.plays, 2)
        XCTAssertEqual(composed.topSongs.map(\.title), ["Cafe Song"])
        let ascii = try ListeningDatabase.load(at: url, query: query("Cafe"))
        XCTAssertEqual(ascii.durationMilliseconds, 10_000)
        XCTAssertEqual(ascii.plays, 1)

        XCTAssertEqual(ListeningDatabase.canonicalArtistKey("Straße"), "strasse")
        XCTAssertEqual(ListeningDatabase.canonicalArtistKey("Ａ"), "ａ")
        XCTAssertEqual(ListeningDatabase.canonicalArtistKey(" \tA\n B  "), "a b")
        XCTAssertEqual(ListeningDatabase.canonicalArtistKey("   "), "")
    }

    func testLoadAndDistinctSongsCountUnifySpanAndRangeValidation() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)

        let start = try XCTUnwrap(CivilDate.parseISO("1900-01-01"))
        let maxEnd = CivilDate.fromDayNumber(start.dayNumber + CivilDate.maximumSupportedSpanDays - 1)
        let overEnd = CivilDate.fromDayNumber(start.dayNumber + CivilDate.maximumSupportedSpanDays)
        let over = ListeningQuery(startDate: start.isoString, endDate: overEnd.isoString)
        assertDatabaseError(.invalidRange) { try ListeningDatabase.load(at: url, query: over) }
        assertDatabaseError(.invalidRange) { try ListeningDatabase.distinctSongsCount(at: url, query: over) }

        let reversed = ListeningQuery(startDate: "2024-02-02", endDate: "2024-02-01")
        assertDatabaseError(.invalidRange) { try ListeningDatabase.load(at: url, query: reversed) }
        assertDatabaseError(.invalidRange) { try ListeningDatabase.distinctSongsCount(at: url, query: reversed) }

        let missing = dir.appendingPathComponent("missing.duckdb")
        let boundary = ListeningQuery(startDate: start.isoString, endDate: maxEnd.isoString)
        assertDatabaseError(.missingDatabase) { try ListeningDatabase.load(at: missing, query: boundary) }
        assertDatabaseError(.missingDatabase) { try ListeningDatabase.distinctSongsCount(at: missing, query: boundary) }
    }

    func testScopedSessionReusesConnectionAndClosesSafelyOnFailure() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)

        let reused = try ListeningDatabase.withReadOnlySession(at: url) { session in
            XCTAssertEqual(session.coverage.activityStartDate, "2024-02-01")
            let all = try session.load(query: query())
            let none = try session.load(query: query("Nobody"))
            let count = try session.distinctSongsCount(query: query("artist a"))
            return (all.plays, none.plays, count)
        }
        XCTAssertEqual(reused.0, 15)
        XCTAssertEqual(reused.1, 0)
        XCTAssertEqual(reused.2, 2)

        let over = ListeningQuery(startDate: "1900-01-01", endDate: "1960-01-01")
        assertDatabaseError(.invalidRange) {
            try ListeningDatabase.withReadOnlySession(at: url) { _ = try $0.load(query: over) }
        }
        XCTAssertThrowsError(try ListeningDatabase.withReadOnlySession(at: url) { _ in
            throw BodyError()
        }) { error in
            XCTAssertTrue(error is BodyError)
        }

        let schema2 = dir.appendingPathComponent("schema2.duckdb")
        try writeDatabase(to: schema2, schemaVersion: 2)
        var bodyRan = false
        assertDatabaseError(.unsupportedSchema(2)) {
            try ListeningDatabase.withReadOnlySession(at: schema2) { _ in bodyRan = true }
        }
        XCTAssertFalse(bodyRan)
        let afterFailure = try ListeningDatabase.load(at: url, query: query())
        XCTAssertEqual(afterFailure.plays, 15)

        let allQuery = ListeningQuery(startDate: "2024-02-01", endDate: "2024-02-01")
        let artistQuery = ListeningQuery(startDate: "2024-02-01", endDate: "2024-02-01", artist: "Artist A")
        let all = try await ListeningDatabase.withReadOnlySessionAsync(at: url) { try $0.load(query: allQuery) }
        let count = try await ListeningDatabase.withReadOnlySessionAsync(at: url) {
            try $0.distinctSongsCount(query: artistQuery)
        }
        XCTAssertEqual(all.durationMilliseconds, 170_000)
        XCTAssertEqual(count, 2)
    }
}
