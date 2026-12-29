import AppKit
import DuckDB
import XCTest
@testable import ListeningHistory

private enum RankingArtworkFixture {
    static let through = "2024-03-15"
    static let longArtist = "Aurora Cascade and the Extraordinarily Long Ensemble Featuring Guest Soloists & Chamber Players"
    static let longGenre = "Contemporary Post-Minimalist Ambient Chamber Electronica & Experimental Soundscapes"

    static func directory(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ranking-artwork-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func song(
        _ id: String,
        _ title: String,
        _ artist: String?,
        plays: Int,
        milliseconds: Int64? = nil,
        month: String = "2024-03"
    ) -> SongRecord {
        SongRecord(
            id: id,
            title: title,
            artist: artist,
            months: [SongMonth(
                month: month,
                plays: plays,
                skips: 0,
                milliseconds: milliseconds ?? Int64(plays) * 60_000
            )]
        )
    }

    static func writeSongs(_ songs: [SongRecord], to dir: URL) throws {
        let archive = SongsArchive(schemaVersion: 2, through: through, songs: songs)
        let data = try JSONEncoder().encode(archive)
        try data.write(to: dir.appendingPathComponent("songs.json"))
    }

    static func writeInflatedDashboard(to dir: URL) throws {
        let data = try Data(contentsOf: InsightTestSupport.dashboardJSONFixtureURL)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var rows = try XCTUnwrap(object["rows"] as? [[String: Any]])
        for index in rows.indices {
            if rows[index]["artist"] is String {
                rows[index]["artist"] = longArtist
            }
            if rows[index]["genre"] is String {
                rows[index]["genre"] = longGenre
            }
        }
        var inflated = object
        inflated["rows"] = rows
        let encoded = try JSONSerialization.data(withJSONObject: inflated, options: [.sortedKeys])
        try encoded.write(to: dir.appendingPathComponent("dashboard.json"))
    }
}

final class ArtworkCatalogIndexTests: XCTestCase {
    private func writeV2ArtworkDatabase(to url: URL, appleMusicID: String, purchasedID: String, title: String) throws {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let db = try Database(store: .file(at: url))
        let con = try db.connect()
        try DuckDBTestFixture.executeV2Schema(on: con)
        try con.execute("""
            INSERT INTO metadata VALUES
                ('schema_version', '2'),
                ('snapshot_id', '00000000-0000-0000-0000-000000000002'),
                ('resolver_version', '1'),
                ('normalization_version', '1');
            INSERT INTO sources VALUES
                (1, 'tracks', 0, 'available', 'utc', NULL, NULL, 1),
                (2, 'artists', 0, 'available', 'utc', NULL, NULL, 1),
                (3, 'albums', 0, 'available', 'utc', NULL, NULL, 1);
            INSERT INTO source_rows VALUES
                (1, 1, 1, 0, 'included', NULL),
                (2, 2, 1, 0, 'included', NULL),
                (3, 3, 1, 0, 'included', NULL);
            INSERT INTO observations VALUES
                (1, NULL, '\(title)', 'Aurora Lane', 'First LP', NULL, 'Indie', NULL, NULL, 180000, NULL, NULL, NULL, NULL, '\(title.lowercased())', 'aurora lane', 'first lp'),
                (2, NULL, NULL, 'Aurora Lane', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'aurora lane', NULL),
                (3, NULL, NULL, 'Aurora Lane', 'First LP', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'aurora lane', 'first lp');
            INSERT INTO artists VALUES (2, 2, 'art-1', 'Aurora Lane', 'aurora lane');
            INSERT INTO albums VALUES (3, 3, 'alb-1', 'First LP', 'first lp', NULL, 2024, NULL, NULL);
            INSERT INTO tracks VALUES (1, 1, 3, NULL, '\(title)', '\(title.lowercased())', NULL, 'Indie', NULL, NULL, 180000, NULL, 'unresolved', 'insufficient_evidence');
            INSERT INTO track_artists VALUES (1, 1, 2, 'Aurora Lane', 'primary');
            INSERT INTO track_identifiers VALUES
                (1, 'apple_music', '\(appleMusicID)', 1, 'confirmed', 'placement'),
                (1, 'purchased', '\(purchasedID)', 1, 'confirmed', 'placement'),
                (1, 'library', 'LIB-IGNORED', 1, 'confirmed', 'placement'),
                (1, 'service_matched', 'UNCONFIRMED-SVC', 1, 'source_only', 'pending');
            """)
        try DuckDBTestFixture.executeV2Views(on: con)
        try con.execute("CHECKPOINT;")
        withExtendedLifetime(con) {}
        withExtendedLifetime(db) {}
    }

    func testLoadsCachedSiblingIndexAndResolvesArtistTitleAndPairQueries() async throws {
        let dir = try RankingArtworkFixture.directory("catalog")
        defer {
            ListeningDatabase.invalidateReadOnlyCache()
            try? FileManager.default.removeItem(at: dir)
        }
        let dbURL = dir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        try writeV2ArtworkDatabase(to: dbURL, appleMusicID: "111000", purchasedID: "222000", title: "Brighter Signal")

        let loaded = await ArtworkCatalogIndex.load(beside: dbURL.path)
        let index = try XCTUnwrap(loaded)
        // Accepted namespaces resolve in priority order; unaccepted/source_only and track:/recording: keys never leak.
        XCTAssertEqual(
            index.resolveCatalogIDs(title: "  brighter   signal ", artist: "AURORA LANE"),
            ["111000", "222000"]
        )
        XCTAssertEqual(index.resolveCatalogID(title: nil, artist: "Aurora Lane"), "111000")
        XCTAssertEqual(index.resolveCatalogID(title: "Brighter Signal", artist: nil), "111000")
        XCTAssertNil(index.resolveCatalogID(title: "Brighter Signal", artist: "Other Artist"))
        XCTAssertNil(index.resolveCatalogID(title: nil, artist: nil))
        XCTAssertNil(index.resolveCatalogID(title: "", artist: " "))
        // Non-dashboard paths and missing files do not resolve.
        let nilPath = await ArtworkCatalogIndex.load(beside: nil)
        let otherPath = await ArtworkCatalogIndex.load(beside: dir.appendingPathComponent("other.json").path)
        XCTAssertNil(nilPath)
        XCTAssertNil(otherPath)
        let missing = try RankingArtworkFixture.directory("missing")
        defer { try? FileManager.default.removeItem(at: missing) }
        let missingIndex = await ArtworkCatalogIndex.load(beside: missing.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(missingIndex)

        // Atomic replacement invalidates the cached index via file identity.
        ListeningDatabase.invalidateReadOnlyCache()
        try writeV2ArtworkDatabase(to: dbURL, appleMusicID: "333000", purchasedID: "444000", title: "Replacement Song")
        let reloaded = await ArtworkCatalogIndex.load(beside: dbURL.path)
        let updated = try XCTUnwrap(reloaded)
        XCTAssertEqual(updated.resolveCatalogIDs(title: nil, artist: "Aurora Lane"), ["333000", "444000"])
        XCTAssertEqual(updated.resolve(title: nil, artist: "Aurora Lane")?.title, "Replacement Song")
    }

    func testCatalogIDCandidatesKeepExactMatchFirstThenArtistFallbacks() throws {
        let songs = [
            RankingArtworkFixture.song("stale-top", "Stale Top", "Fallback Artist", plays: 20),
            RankingArtworkFixture.song("valid-next", "Next Song", "Fallback Artist", plays: 5),
            RankingArtworkFixture.song("pair-low", "Same Pair", "Pair Artist", plays: 4),
            RankingArtworkFixture.song("pair-high", "Same Pair", "Pair Artist", plays: 9)
        ]
        let index = ArtworkCatalogIndex(songs: songs)
        XCTAssertEqual(
            index.resolveCatalogIDs(title: "Stale Top", artist: "Fallback Artist"),
            ["stale-top"]
        )
        XCTAssertEqual(
            index.resolveCatalogIDs(title: nil, artist: "Fallback Artist"),
            ["stale-top", "valid-next"]
        )
        XCTAssertEqual(
            index.resolveCatalogIDs(title: "Same Pair", artist: "Pair Artist"),
            ["pair-high", "pair-low"]
        )
    }
}

