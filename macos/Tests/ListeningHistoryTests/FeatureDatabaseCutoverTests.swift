import Foundation
import XCTest
@testable import ListeningHistory

final class FeatureDatabaseCutoverTests: XCTestCase {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("feature-db-cutover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func songsArchive() -> SongsArchive {
        SongsArchive(schemaVersion: 2, through: "2024-03-15", songs: [
            SongRecord(id: "s1", title: "Track One", artist: "Artist A", months: [
                SongMonth(month: "2024-02", plays: 2, skips: 0, milliseconds: 1_000),
                SongMonth(month: "2024-03", plays: 5, skips: 1, milliseconds: 2_500)
            ]),
            SongRecord(id: "s2", title: "Track Two", artist: "Artist A", months: [
                SongMonth(month: "2024-03", plays: 1, skips: 0, milliseconds: 800)
            ])
        ])
    }

    private func daysArchive() -> DayDetailArchive {
        DayDetailArchive(
            days: [
                "2024-03-15": [
                    DayDetailRow(title: "Track One", album: "Greatest Hits", artist: "Artist A", genre: "Pop", reason: nil, milliseconds: 1_500, plays: 3, skips: 1, playSource: "daily_tracks_exact"),
                    DayDetailRow(title: "Track Two", album: "Greatest Hits", artist: "Artist A", genre: "Pop", reason: nil, milliseconds: 800),
                    DayDetailRow(title: "Orphan", album: nil, artist: "Artist A", genre: "Pop", reason: "not_in_library", milliseconds: 200)
                ],
                "2024-03-14": [
                    DayDetailRow(title: "Track One", album: "Greatest Hits", artist: "Artist A", genre: "Pop", reason: nil, milliseconds: 1_000, plays: 2, skips: 0, playSource: "daily_tracks_exact")
                ]
            ],
            playCoverage: DayPlayCoverage(
                available: true,
                through: "2024-03-15",
                matchedDayRows: 2,
                unmatchedDayRows: 2,
                ambiguousKeys: 0,
                unavailableReason: nil
            )
        )
    }

    private func store() -> DashboardStore {
        DashboardStore(
            rawRows: [
                DashboardRow(date: "2024-03-15", artist: "Artist A", genre: "Pop", milliseconds: 2_500),
                DashboardRow(date: "2024-03-14", artist: "Artist A", genre: "Pop", milliseconds: 1_000)
            ],
            endDate: CivilDate(year: 2024, month: 3, day: 15)
        )
    }

    func testMusicDetailReadsArtistsAlbumsAndSongsFromDatabaseOnly() async throws {
        let dir = try tempDir()
        let dbURL = dir.appendingPathComponent("listening.duckdb")
        try FeatureDatabaseTestSupport.makeDatabase(
            at: dbURL,
            dashboard: DashboardDocument(schemaVersion: 1, endDate: "2024-03-15", rows: []),
            songs: songsArchive(),
            days: daysArchive()
        )
        let cache = MusicDetailIndexCache()
        let result = await cache.load(store: store(), beside: dbURL.path)
        guard case let .loaded(index) = result else {
            return XCTFail("Expected database-backed detail index, got \(result)")
        }
        XCTAssertEqual(index.songsStatus, .available)
        XCTAssertEqual(index.daysStatus, .available)
        XCTAssertEqual(index.songsThroughISO, "2024-03-01")
        XCTAssertEqual(index.daysThroughISO, "2024-03-15")
        XCTAssertEqual(index.scopeLabel.contains("listening.duckdb"), false)
        XCTAssertEqual(index.scopeLabel.contains("Day detail through 2024-03-15"), true)

        guard case let .artist(artist) = index.page(for: .artist(id: nil, name: "Artist A")) else {
            return XCTFail("Expected artist page")
        }
        XCTAssertEqual(Set(artist.songs.map(\.id)).intersection(["track:1", "track:2"]), ["track:1", "track:2"])
        XCTAssertEqual(artist.albums.map(\.title), ["Greatest Hits"])
        XCTAssertEqual(artist.playActivity?.creditedMilliseconds, 3_500)
        XCTAssertEqual(artist.playActivity?.topGenres.map(\.name), ["Pop"])

        guard case let .album(album) = index.page(for: .album(id: nil, title: "Greatest Hits", artist: "Artist A", artistIsKnown: true)) else {
            return XCTFail("Expected album page")
        }
        XCTAssertEqual(album.observedMilliseconds, 3_300)
        XCTAssertEqual(album.rowCount, 3)
        XCTAssertEqual(album.untitledRowCount, 0)
        // v2 events carry no lossy row-level play replication.
        XCTAssertEqual(album.plays, MusicCounterCoverage(value: nil, matchedRows: 0, totalRows: 3))
        XCTAssertEqual(album.skips, MusicCounterCoverage(value: nil, matchedRows: 0, totalRows: 3))
        XCTAssertEqual(album.tracks.map(\.title), ["Track One", "Track Two"])
        XCTAssertEqual(album.tracks.first?.songResolution, .resolved(
            id: "track:1", title: "Track One", artist: "Artist A",
            route: .song(recordingID: nil, trackID: 1, id: "track:1", title: "Track One", artist: "Artist A")))

        guard case let .song(song) = index.page(for: .song(recordingID: nil, trackID: 1, id: "track:1", title: nil, artist: nil)),
              let observed = song.observed else {
            return XCTFail("Expected observed song page")
        }
        XCTAssertEqual(song.record?.totalPlays, 7)
        XCTAssertEqual(observed.observedMilliseconds, 2_500)
        XCTAssertEqual(observed.observationDates, ["2024-03-15", "2024-03-14"])
        XCTAssertEqual(observed.plays, MusicCounterCoverage(value: nil, matchedRows: 0, totalRows: 2))
        XCTAssertEqual(observed.albums.map(\.title), ["Greatest Hits"])

        // Atomic database replacement invalidates the cached index.
        let replacementURL = dir.appendingPathComponent("replacement.duckdb")
        var days = daysArchive()
        var rows = try XCTUnwrap(days.days["2024-03-15"])
        rows[0] = DayDetailRow(title: "Track One", album: "Replacement Album", artist: "Artist A", genre: "Pop", reason: nil, milliseconds: 1_500, plays: 3, skips: 1, playSource: "daily_tracks_exact")
        days = DayDetailArchive(
            days: ["2024-03-15": rows, "2024-03-14": days.days["2024-03-14"] ?? []],
            playCoverage: days.playCoverage
        )
        try FeatureDatabaseTestSupport.makeDatabase(
            at: replacementURL,
            dashboard: DashboardDocument(schemaVersion: 1, endDate: "2024-03-15", rows: []),
            songs: songsArchive(),
            days: days
        )
        _ = try FileManager.default.replaceItemAt(dbURL, withItemAt: replacementURL)
        let refreshed = await cache.load(store: store(), beside: dbURL.path)
        guard case let .loaded(refreshedIndex) = refreshed,
              case let .artist(refreshedArtist) = refreshedIndex.page(for: .artist(id: nil, name: "Artist A")) else {
            return XCTFail("Expected refreshed index")
        }
        // Only one observation moved. The other two still credit the original album.
        XCTAssertEqual(refreshedArtist.albums.map(\.title), ["Greatest Hits", "Replacement Album"])
        XCTAssertEqual(refreshedArtist.albums.map(\.observedMilliseconds), [1_800, 1_500])
        let builds = await cache.decodeStartCount()
        XCTAssertEqual(builds, 2)
    }

    func testMusicDetailDatabaseWithoutDayDetailReportsDatabaseGap() async throws {
        let dir = try tempDir()
        let dbURL = dir.appendingPathComponent("listening.duckdb")
        try FeatureDatabaseTestSupport.makeDatabase(
            at: dbURL,
            songs: songsArchive(),
            includeDayTables: false
        )
        let cache = MusicDetailIndexCache()
        let result = await cache.load(store: store(), beside: dbURL.path)
        guard case let .loaded(index) = result else {
            return XCTFail("Expected index with missing day detail")
        }
        XCTAssertEqual(index.songsStatus, .available)
        XCTAssertEqual(index.daysStatus, .missing)
        guard case let .unavailable(album) = index.page(for: .album(id: nil, title: "Any", artist: "Artist A", artistIsKnown: true)) else {
            return XCTFail("Expected unavailable album")
        }
        XCTAssertEqual(album.reason, .sourcesUnavailable)
        XCTAssertTrue(album.message.contains("listening.duckdb"))
    }

    func testSongsAndLibraryPathGuardsAcceptDirectDatabaseURL() async throws {
        let dir = try tempDir()
        let dbURL = dir.appendingPathComponent("listening.duckdb")
        try FeatureDatabaseTestSupport.makeDatabase(at: dbURL, songs: songsArchive())

        let loaded = try XCTUnwrap(SongsArchive.load(beside: dbURL.path))
        XCTAssertEqual(loaded.songs.map(\.id), ["track:1", "track:2"])
        XCTAssertEqual(loaded.songs.first?.totalPlays, 7)

        let preparedResult = await SongsArchive.loadPrepared(beside: dbURL.path)
        guard case let .loaded(prepared) = preparedResult else {
            return XCTFail("Expected direct database prepared load, got \(preparedResult)")
        }
        XCTAssertEqual(prepared.archive.songs.map(\.id), ["track:1", "track:2"])
        let summary = SongsPresentation.sourceSummary(
            sourcePath: dbURL.path, through: loaded.through, songCount: loaded.songs.count)
        XCTAssertTrue(summary.contains("listening.duckdb"))

        // A database without songs tables is missing, not an empty archive.
        let emptyDir = dir.appendingPathComponent("no-songs")
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        let noSongsURL = emptyDir.appendingPathComponent("listening.duckdb")
        try FeatureDatabaseTestSupport.makeDatabase(
            at: noSongsURL, includeDayTables: false, includeSongsTables: false)
        XCTAssertNil(SongsArchive.load(beside: noSongsURL.path))
        let missingPrepared = await SongsArchive.loadPrepared(beside: noSongsURL.path)
        if case .missing = missingPrepared {} else {
            XCTFail("Expected missing for database without songs tables, got \(missingPrepared)")
        }

        let behavior = SongBehaviorArchive.decode(Data("""
            {"schemaVersion":2,"through":"2024-03-15","hoursBasis":"utc_end","songs":[]}
            """.utf8))
        XCTAssertNotNil(behavior)
        try Data(#"{"schemaVersion":2,"through":"2024-03-15","hoursBasis":"utc_end","songs":[]}"#.utf8)
            .write(to: dir.appendingPathComponent("song_behavior.json"))
        if case .loaded = SongBehaviorArchive.load(beside: dbURL.path) {} else {
            XCTFail("Expected optional behavior JSON beside listening.duckdb")
        }
    }

    func testLibrarySourceSummaryUsesDatabaseAndDirectDatabasePathGuard() throws {
        let dir = try tempDir()
        let dbURL = dir.appendingPathComponent("listening.duckdb")
        try FeatureDatabaseTestSupport.makeDatabase(at: dbURL)
        XCTAssertNil(LibraryInsights.load(beside: dbURL.path))
        let summary = LibraryInsightsPresentation.sourceSummary(throughDate: "2024-03-15")
        XCTAssertTrue(summary.contains("listening.duckdb"))
    }
}
