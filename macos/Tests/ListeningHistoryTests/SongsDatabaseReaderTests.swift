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

    private func writeEnriched(_ url: URL) throws {
        let database = try Database(store: .file(at: url))
        let con = try database.connect()
        try con.execute("""
            CREATE TABLE metadata AS SELECT 'schema_version' AS key, '1' AS value;
            CREATE TABLE songs_metadata(id INTEGER PRIMARY KEY, schema_version INTEGER, through DATE);
            INSERT INTO songs_metadata VALUES (1,1,'2025-03-02');
            CREATE TABLE songs_catalog(id VARCHAR PRIMARY KEY, position INTEGER, title VARCHAR, artist VARCHAR,
                recording_key VARCHAR, isrc VARCHAR, album_title VARCHAR, genre VARCHAR,
                duration_ms BIGINT, catalog_id VARCHAR, identity_status VARCHAR, metadata_source VARCHAR);
            INSERT INTO songs_catalog VALUES
                ('meta-a',0,'Grouped','Artist','isrc:us-s1z-24-00001','US-S1Z-24-00001',
                 'Synthetic Album','Pop',180000,'123456','confirmed','metadata'),
                ('meta-b',1,'Bare',NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL);
            CREATE TABLE songs_monthly(song_id VARCHAR, position INTEGER, month VARCHAR,
                plays BIGINT, skips BIGINT, milliseconds BIGINT);
            INSERT INTO songs_monthly VALUES
                ('meta-a',0,'2025-03',2,1,300),
                ('meta-b',0,'2025-03',0,0,0);
            """)
    }

    private func writePartial(_ url: URL) throws {
        let database = try Database(store: .file(at: url))
        let con = try database.connect()
        try con.execute("""
            CREATE TABLE metadata AS SELECT 'schema_version' AS key, '1' AS value;
            CREATE TABLE songs_metadata(id INTEGER PRIMARY KEY, schema_version INTEGER, through DATE);
            INSERT INTO songs_metadata VALUES (1,1,'2025-03-02');
            CREATE TABLE songs_catalog(id VARCHAR PRIMARY KEY, position INTEGER, title VARCHAR, artist VARCHAR,
                album_title VARCHAR);
            INSERT INTO songs_catalog VALUES ('partial',0,'Partial','Artist','Partial Album');
            CREATE TABLE songs_monthly(song_id VARCHAR, position INTEGER, month VARCHAR,
                plays BIGINT, skips BIGINT, milliseconds BIGINT);
            INSERT INTO songs_monthly VALUES ('partial',0,'2025-03',1,0,100);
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


    func testReadsEnrichedMetadataAndKeepsOlderCatalogColumnsNilWithoutJSONFill() throws {
        let dir = try directory()
        let enrichedURL = dir.appendingPathComponent("enriched.duckdb")
        try writeEnriched(enrichedURL)
        let enriched = try XCTUnwrap(SongsDatabaseReader.read(enrichedURL))
        XCTAssertEqual(enriched.songs.map(\.id), ["meta-a", "meta-b"])
        let first = enriched.songs[0]
        XCTAssertEqual(first.recordingKey, "isrc:us-s1z-24-00001")
        XCTAssertEqual(first.isrc, "US-S1Z-24-00001")
        XCTAssertEqual(first.albumTitle, "Synthetic Album")
        XCTAssertEqual(first.genre, "Pop")
        XCTAssertEqual(first.durationMS, 180_000)
        XCTAssertEqual(first.catalogID, "123456")
        XCTAssertEqual(first.identityStatus, "confirmed")
        XCTAssertEqual(first.metadataSource, "metadata")
        XCTAssertEqual(first.memberIDs, ["meta-a"])
        let second = enriched.songs[1]
        XCTAssertNil(second.artist)
        XCTAssertNil(second.recordingKey)
        XCTAssertNil(second.isrc)
        XCTAssertNil(second.albumTitle)
        XCTAssertNil(second.genre)
        XCTAssertNil(second.durationMS)
        XCTAssertNil(second.catalogID)
        XCTAssertNil(second.identityStatus)
        XCTAssertNil(second.metadataSource)
        XCTAssertEqual(second.memberIDs, ["meta-b"])

        // Older schema 1 catalogs keep working with nil metadata. A sibling
        // songs.json must never fill metadata missing from listening.duckdb.
        let oldDir = try directory()
        let oldPath = oldDir.appendingPathComponent("dashboard.json").path
        let oldDB = oldDir.appendingPathComponent("listening.duckdb")
        try write(oldDB)
        let jsonArchive = SongsArchive(schemaVersion: 1, through: "2025-03-02", songs: [
            SongTestSupport.song(
                "001", "Same", artist: "Alias",
                months: [SongTestSupport.month("2025-03", plays: 1, ms: 100)],
                recordingKey: "isrc:json", isrc: "US-S1Z-24-00009",
                albumTitle: "JSON Album", genre: "Jazz", durationMS: 123_000,
                catalogID: "999999", identityStatus: "confirmed", metadataSource: "json"
            )
        ])
        try JSONEncoder().encode(jsonArchive).write(to: oldDir.appendingPathComponent("songs.json"))
        let old = try XCTUnwrap(SongsArchive.load(beside: oldPath))
        XCTAssertEqual(old.songs.map(\.id), ["001", "other", "uncredited", "empty"])
        XCTAssertNil(old.songs[0].recordingKey)
        XCTAssertNil(old.songs[0].isrc)
        XCTAssertNil(old.songs[0].albumTitle)
        XCTAssertNil(old.songs[0].genre)
        XCTAssertNil(old.songs[0].durationMS)
        XCTAssertNil(old.songs[0].catalogID)
        XCTAssertNil(old.songs[0].identityStatus)
        XCTAssertNil(old.songs[0].metadataSource)
        XCTAssertEqual(old.songs[0].memberIDs, ["001"])

        let partialURL = dir.appendingPathComponent("partial.duckdb")
        try writePartial(partialURL)
        let partial = try XCTUnwrap(SongsDatabaseReader.read(partialURL))
        XCTAssertEqual(partial.songs.count, 1)
        XCTAssertEqual(partial.songs[0].albumTitle, "Partial Album")
        XCTAssertNil(partial.songs[0].recordingKey)
        XCTAssertNil(partial.songs[0].isrc)
        XCTAssertNil(partial.songs[0].genre)
        XCTAssertNil(partial.songs[0].durationMS)
        XCTAssertNil(partial.songs[0].catalogID)
        XCTAssertNil(partial.songs[0].identityStatus)
        XCTAssertNil(partial.songs[0].metadataSource)
    }

}
