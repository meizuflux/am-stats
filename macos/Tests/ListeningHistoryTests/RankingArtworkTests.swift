import AppKit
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
        let archive = SongsArchive(schemaVersion: 1, through: through, songs: songs)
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
    func testLoadsCachedSiblingIndexAndResolvesArtistTitleAndPairQueries() async throws {
        let dir = try RankingArtworkFixture.directory("catalog")
        defer { try? FileManager.default.removeItem(at: dir) }
        try RankingArtworkFixture.writeInflatedDashboard(to: dir)
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let songs = [
            RankingArtworkFixture.song("a-low", "Quiet Opening", "Aurora Lane", plays: 2),
            RankingArtworkFixture.song("a-top", "Brighter Signal", "Aurora Lane", plays: 14, milliseconds: 900_000),
            RankingArtworkFixture.song("a-tie-ms", "Second Signal", "Aurora Lane", plays: 14, milliseconds: 1_200_000),
            RankingArtworkFixture.song("unique", "Only Once Here", "Solo Artist", plays: 3),
            RankingArtworkFixture.song("dup-1", "Shared Title", "First Artist", plays: 5),
            RankingArtworkFixture.song("dup-2", "Shared Title", "Second Artist", plays: 7),
            RankingArtworkFixture.song("pair-low", "Same Pair", "Pair Artist", plays: 4),
            RankingArtworkFixture.song("pair-high", "Same Pair", "Pair Artist", plays: 9),
            RankingArtworkFixture.song("nil-artist", "Unattributed Song", nil, plays: 2)
        ]
        let dbURL = dir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        try DuckDBTestFixture.writeDashboardDatabase(
            to: dbURL,
            endDate: RankingArtworkFixture.through,
            rows: [],
            songs: (through: RankingArtworkFixture.through, records: songs)
        )
        _ = dashboard

        let loaded = await ArtworkCatalogIndex.load(beside: dbURL.path)
        let index = try XCTUnwrap(loaded)
        // Artist-only picks the most played song, preferring time on a plays tie.
        XCTAssertEqual(index.resolve(title: nil, artist: "  aurora   lane ")?.id, "a-tie-ms")
        XCTAssertEqual(index.resolve(title: "  ", artist: "AURORA LANE")?.id, "a-tie-ms")
        // Unique title-only resolution works; ambiguous titles do not.
        XCTAssertEqual(index.resolve(title: "only once   here", artist: nil)?.id, "unique")
        XCTAssertNil(index.resolve(title: "Shared Title", artist: nil))
        XCTAssertEqual(index.resolve(title: "shared title", artist: "first artist")?.id, "dup-1")
        XCTAssertEqual(index.resolve(title: "Shared Title", artist: "Second Artist")?.id, "dup-2")
        // Exact pair requires both fields and chooses the most played duplicate pair.
        XCTAssertEqual(index.resolve(title: "same pair", artist: "pair artist")?.id, "pair-high")
        XCTAssertNil(index.resolve(title: "Same Pair", artist: "Other Artist"))
        XCTAssertEqual(index.resolve(title: "Unattributed Song", artist: nil)?.id, "nil-artist")
        XCTAssertNil(index.resolve(title: nil, artist: "Missing Artist"))
        XCTAssertNil(index.resolve(title: nil, artist: nil))
        XCTAssertNil(index.resolve(title: "", artist: " "))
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
        try DuckDBTestFixture.writeDashboardDatabase(
            to: dbURL,
            endDate: RankingArtworkFixture.through,
            rows: [],
            songs: (
                through: RankingArtworkFixture.through,
                records: [RankingArtworkFixture.song("replacement", "Replacement Song", "Aurora Lane", plays: 21)]
            )
        )
        let reloaded = await ArtworkCatalogIndex.load(beside: dbURL.path)
        let updated = try XCTUnwrap(reloaded)
        XCTAssertEqual(updated.resolve(title: nil, artist: "Aurora Lane")?.id, "replacement")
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

