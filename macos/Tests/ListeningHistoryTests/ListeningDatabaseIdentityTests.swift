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

    private static let sharedV2URL: URL = {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("listening-db-identity-shared-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("listening.duckdb")
        try! DuckDBTestFixture.writeV2Database(
            to: url,
            activityRows: [
                V2ActivityRow(date: "2024-02-01", hour: 10, artist: "Artist A", title: "Alpha Song", milliseconds: 60_000, trackID: 1),
                V2ActivityRow(date: "2024-02-01", hour: 11, artist: "ARTIST   A", title: "Beta Song", milliseconds: 30_000, trackID: 2),
                V2ActivityRow(date: "2024-02-01", hour: 12, artist: "Artist-A", title: "Gamma Song", milliseconds: 50_000, trackID: 3),
                V2ActivityRow(date: "2024-02-01", hour: 13, artist: "Café", title: "Cafe Song", milliseconds: 20_000, trackID: 4),
                V2ActivityRow(date: "2024-02-01", hour: 14, artist: "Cafe", title: "Plain Song", milliseconds: 10_000, trackID: 5)
            ],
            countRows: [
                V2DailyCountRow(sourceDay: "2024-02-01", localDay: "2024-02-01", artist: "Artist A", title: "Alpha Song", plays: 4, skips: 0, trackID: 1),
                V2DailyCountRow(sourceDay: "2024-02-01", localDay: "2024-02-01", artist: "ARTIST   A", title: "Beta Song", plays: 3, skips: 0, trackID: 2),
                V2DailyCountRow(sourceDay: "2024-02-01", localDay: "2024-02-01", artist: "Artist-A", title: "Gamma Song", plays: 5, skips: 0, trackID: 3),
                V2DailyCountRow(sourceDay: "2024-02-01", localDay: "2024-02-01", artist: "Café", title: "Cafe Song", plays: 2, skips: 0, trackID: 4),
                V2DailyCountRow(sourceDay: "2024-02-01", localDay: "2024-02-01", artist: "Cafe", title: "Plain Song", plays: 1, skips: 0, trackID: 5)
            ]
        )
        return url
    }()

    private func writeDatabase(to url: URL, schemaVersion: Int = 2) throws {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.sharedV2URL, to: url)
        if schemaVersion != 2 {
            try DuckDBTestFixture.executeSQL("UPDATE metadata SET value = '\(schemaVersion)' WHERE key = 'schema_version'", on: url)
        }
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
        // v2 keeps source_day plays and local_day duration separate in ListeningRankItem.
        XCTAssertEqual(variant.topSongs.map(\.title), ["Alpha Song", "Beta Song"])
        XCTAssertEqual(variant.topSongs.map(\.plays), [4, 3])
        XCTAssertEqual(variant.topSongs.map(\.milliseconds), [nil, nil])
        XCTAssertEqual(variant.topArtists.map(\.milliseconds), [90_000])
        XCTAssertEqual(variant.topArtists.map(\.plays), [nil])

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

        let schema1 = dir.appendingPathComponent("schema1.duckdb")
        try writeDatabase(to: schema1, schemaVersion: 1)
        var bodyRan = false
        assertDatabaseError(.unsupportedSchema(1)) {
            try ListeningDatabase.withReadOnlySession(at: schema1) { _ in bodyRan = true }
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
