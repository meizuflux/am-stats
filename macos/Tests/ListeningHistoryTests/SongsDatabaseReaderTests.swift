import DuckDB
import XCTest
@testable import ListeningHistory

final class SongsDatabaseReaderTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func write(_ url: URL, firstPlays: Int = 2) throws {
        try DuckDBTestFixture.writeV2Database(
            to: url,
            activityRows: [
                V2ActivityRow(date: "2025-03-02", artist: "Alias", title: "Same", milliseconds: 1_000, trackID: 1)
            ],
            countRows: [
                V2DailyCountRow(sourceDay: "2025-03-02", localDay: nil, artist: "Alias", title: "Same", plays: 0, skips: 0, trackID: 1)
            ],
            songs: (
                through: "2025-03-02",
                records: [
                    SongRecord(id: "track:1", title: "Same", artist: "Alias", months: [
                        SongMonth(month: "2025-01", plays: firstPlays, skips: 1, milliseconds: 1_000)
                    ]),
                    SongRecord(id: "track:2", title: "Same", artist: "Alias", months: [
                        SongMonth(month: "2025-02", plays: 8, skips: 2, milliseconds: 4_000)
                    ]),
                    SongRecord(id: "track:3", title: "Bare", artist: nil, months: [
                        SongMonth(month: "2025-02", plays: 1, skips: 0, milliseconds: 300)
                    ]),
                    SongRecord(id: "track:4", title: "No months", artist: nil, months: [])
                ]
            )
        )
    }

    private func writeEnriched(_ url: URL) throws {
        try DuckDBTestFixture.writeV2Database(
            to: url,
            songs: (
                through: "2025-03-02",
                records: [
                    SongRecord(
                        id: "recording:10",
                        title: "Grouped",
                        artist: "Artist",
                        months: [SongMonth(month: "2025-03", plays: 2, skips: 1, milliseconds: 300)],
                        recordingKey: "recording:10",
                        isrc: "US-S1Z-24-00001",
                        albumTitle: "Synthetic Album",
                        genre: "Pop",
                        durationMS: 180_000,
                        catalogID: "123456",
                        identityStatus: "confirmed",
                        metadataSource: "v2"
                    ),
                    SongRecord(
                        id: "track:20",
                        title: "Bare",
                        artist: nil,
                        months: []
                    )
                ]
            )
        )
    }

    private func prepared(_ path: String) async throws -> SongsArchive {
        guard case let .loaded(data) = await SongsArchive.loadPrepared(beside: path) else {
            throw ListeningDatabaseError.invalidDatabase
        }
        return data.archive
    }

    private func detail(_ store: DashboardStore, cache: MusicDetailIndexCache) async throws -> SongRecord {
        guard case let .loaded(index) = await cache.load(store: store),
              case let .song(page) = index.page(for: .song(recordingID: nil, trackID: 1, id: "track:1", title: nil, artist: nil)),
              let record = page.record else { throw ListeningDatabaseError.invalidDatabase }
        return record
    }

    func testCatalogAndDetailUseExactIDsAndInvalidateOnReplacement() async throws {
        let dir = try directory()
        let db = dir.appendingPathComponent("listening.duckdb")
        let path = db.path
        try write(db)
        let archive = try await prepared(path)
        XCTAssertEqual(archive, SongsArchive.load(beside: path))
        XCTAssertEqual(archive.through, "2025-03-02")
        XCTAssertEqual(Set(archive.songs.map(\.id)), Set(["track:1", "track:2", "track:3", "track:4"]))
        let song1 = try XCTUnwrap(archive.songs.first { $0.id == "track:1" })
        let song2 = try XCTUnwrap(archive.songs.first { $0.id == "track:2" })
        let song3 = try XCTUnwrap(archive.songs.first { $0.id == "track:3" })
        let song4 = try XCTUnwrap(archive.songs.first { $0.id == "track:4" })
        XCTAssertEqual(song1.totalPlays, 2)
        XCTAssertEqual(song2.totalPlays, 8)
        XCTAssertNil(song3.artist)
        XCTAssertTrue(song4.months.isEmpty)
        let store = DashboardStore.load(path: path)
        let cache = MusicDetailIndexCache()
        let first = try await detail(store, cache: cache)
        XCTAssertEqual(first, song1)

        let next = dir.appendingPathComponent("next.duckdb")
        try write(next, firstPlays: 9)
        _ = try FileManager.default.replaceItemAt(db, withItemAt: next)
        let updated = try await prepared(path)
        let refreshed = try await detail(store, cache: cache)
        let updated1 = try XCTUnwrap(updated.songs.first { $0.id == "track:1" })
        XCTAssertEqual(updated1.totalPlays, 9)
        XCTAssertEqual(refreshed, updated1)
    }

    func testReadsEnrichedMetadataAndKeepsMissingColumnsNil() throws {
        let dir = try directory()
        let enrichedURL = dir.appendingPathComponent("enriched.duckdb")
        try writeEnriched(enrichedURL)
        let enriched = try XCTUnwrap(SongsDatabaseReader.read(enrichedURL))
        XCTAssertEqual(enriched.songs.map(\.id), ["recording:10", "track:20"])
        let first = enriched.songs[0]
        XCTAssertEqual(first.recordingID, 10)
        XCTAssertEqual(first.recordingKey, "recording:10")
        XCTAssertEqual(first.isrc, "US-S1Z-24-00001")
        XCTAssertEqual(first.albumTitle, "Synthetic Album")
        XCTAssertEqual(first.genre, "Pop")
        XCTAssertEqual(first.durationMS, 180_000)
        XCTAssertEqual(first.catalogID, "123456")
        XCTAssertEqual(first.identityStatus, "confirmed")
        XCTAssertEqual(first.metadataSource, "v2")
        XCTAssertEqual(first.memberIDs, ["recording:10"])
        let second = enriched.songs[1]
        XCTAssertEqual(second.standaloneTrackID, 20)
        XCTAssertNil(second.artist)
        XCTAssertNil(second.recordingKey)
        XCTAssertNil(second.isrc)
        XCTAssertNil(second.albumTitle)
        XCTAssertNil(second.genre)
        XCTAssertNil(second.durationMS)
        XCTAssertNil(second.catalogID)
        XCTAssertEqual(second.identityStatus, "standalone")
        XCTAssertEqual(second.memberIDs, ["track:20"])
    }
}
