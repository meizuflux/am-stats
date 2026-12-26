import DuckDB
import XCTest
@testable import ListeningHistory

final class SongsDatabaseReaderTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        let dashboard = DashboardDocument(schemaVersion: 1, endDate: "2025-03-31", rows: [
            DashboardRow(date: "2025-03-01", artist: nil, genre: nil, milliseconds: 1000)
        ])
        try JSONEncoder().encode(dashboard).write(to: url.appendingPathComponent("dashboard.json"))
        return url
    }

    private func write(_ url: URL, legacy: Bool = false, extra: String = "") throws {
        let database = try Database(store: .file(at: url))
        let con = try database.connect()
        try con.execute("CREATE TABLE metadata AS SELECT 'schema_version' AS key, '1' AS value")
        guard !legacy else { return }
        try con.execute("""
            CREATE TABLE songs_metadata(id INTEGER PRIMARY KEY, schema_version INTEGER, through DATE);
            INSERT INTO songs_metadata VALUES (1,1,'2025-03-02');
            CREATE TABLE songs_catalog(id VARCHAR PRIMARY KEY, position INTEGER, title VARCHAR, artist VARCHAR);
            INSERT INTO songs_catalog VALUES ('other',1,'Same','Alias'),('001',0,'Same','Alias'),
                ('uncredited',2,'Bare',NULL),('empty',3,'No months',NULL);
            CREATE TABLE songs_monthly(song_id VARCHAR, position INTEGER, month VARCHAR,
                plays BIGINT, skips BIGINT, milliseconds BIGINT);
            INSERT INTO songs_monthly VALUES ('001',1,'2025-03',0,0,0),('other',0,'2025-02',8,2,4000),
                ('uncredited',0,'2025-02',1,0,300),('001',0,'2025-01',2,1,1000);
            \(extra)
            """)
    }

    private func prepared(_ path: String) async throws -> SongsArchive {
        guard case let .loaded(data) = await SongsArchive.loadPrepared(beside: path) else {
            throw ListeningDatabaseError.invalidDatabase
        }
        return data.archive
    }

    private func detail(_ store: DashboardStore, cache: MusicDetailIndexCache) async throws -> SongRecord {
        guard case let .loaded(index) = await cache.load(store: store),
              case let .song(page) = index.page(for: .song(id: "001", title: nil, artist: nil)),
              let record = page.record else { throw ListeningDatabaseError.invalidDatabase }
        return record
    }

    func testCatalogAndDetailUseExactIDsAndInvalidateOnReplacement() async throws {
        let dir = try directory()
        let path = dir.appendingPathComponent("dashboard.json").path
        let db = dir.appendingPathComponent("listening.duckdb")
        try write(db)
        let archive = try await prepared(path)
        XCTAssertEqual(archive, SongsArchive.load(beside: path))
        XCTAssertEqual(archive.through, "2025-03-02")
        XCTAssertEqual(archive.songs.map(\.id), ["001", "other", "uncredited", "empty"])
        XCTAssertEqual(archive.songs[0].months.map(\.month), ["2025-01", "2025-03"])
        XCTAssertEqual(archive.songs[0].months.map(\.plays), [2, 0])
        XCTAssertEqual(archive.songs[1].totalPlays, 8)
        XCTAssertNil(archive.songs[2].artist)
        XCTAssertTrue(archive.songs[3].months.isEmpty)
        let store = DashboardStore.load(path: path)
        let cache = MusicDetailIndexCache()
        let first = try await detail(store, cache: cache)
        XCTAssertEqual(first, archive.songs[0])

        let next = dir.appendingPathComponent("next.duckdb")
        try write(next, extra: "UPDATE songs_monthly SET plays=9 WHERE song_id='001' AND position=0")
        _ = try FileManager.default.replaceItemAt(db, withItemAt: next)
        let updated = try await prepared(path)
        let refreshed = try await detail(store, cache: cache)
        XCTAssertEqual(updated.songs[0].totalPlays, 9)
        XCTAssertEqual(refreshed, updated.songs[0])
    }

    func testLegacyFallbackAndRejectedIncompatibleDatabase() async throws {
        let dir = try directory()
        let path = dir.appendingPathComponent("dashboard.json").path
        let db = dir.appendingPathComponent("listening.duckdb")
        try write(db, legacy: true)
        let original = SongsArchive(schemaVersion: 1, through: "2025-01-01", songs: [
            SongRecord(id: "old", title: "Legacy", artist: nil, months: [])
        ])
        try JSONEncoder().encode(original).write(to: dir.appendingPathComponent("songs.json"))
        let loaded = try await prepared(path)
        XCTAssertEqual(loaded, original)
        XCTAssertEqual(SongsArchive.load(beside: path), original)
        let next = dir.appendingPathComponent("next.duckdb")
        try write(next, extra: "UPDATE songs_metadata SET through='2025-04-01'")
        _ = try FileManager.default.replaceItemAt(db, withItemAt: next)
        XCTAssertNil(SongsArchive.load(beside: path))
        guard case .invalid = await SongsArchive.loadPrepared(beside: path) else {
            return XCTFail("An incompatible Songs report must not reuse stale JSON")
        }
    }
}
