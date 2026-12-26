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
        let data = try Data(contentsOf: InsightTestSupport.dashboardFixtureURL)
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
        try RankingArtworkFixture.writeSongs(songs, to: dir)

        let loaded = await ArtworkCatalogIndex.load(beside: dashboard)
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
        try RankingArtworkFixture.writeSongs(
            [RankingArtworkFixture.song("replacement", "Replacement Song", "Aurora Lane", plays: 21)],
            to: dir
        )
        let reloaded = await ArtworkCatalogIndex.load(beside: dashboard)
        let updated = try XCTUnwrap(reloaded)
        XCTAssertEqual(updated.resolve(title: nil, artist: "Aurora Lane")?.id, "replacement")
        XCTAssertEqual(updated.resolve(title: nil, artist: "Aurora Lane")?.title, "Replacement Song")
    }
}

final class RankingArtworkUIIntegrationTests: XCTestCase {
    @MainActor
    func testOverviewAndYearsCompactWidthWithLongNamesAndUnassigned() async throws {
        _ = NSApplication.shared
        let dir = try RankingArtworkFixture.directory("overview")
        defer { try? FileManager.default.removeItem(at: dir) }
        try RankingArtworkFixture.writeInflatedDashboard(to: dir)
        try RankingArtworkFixture.writeSongs([
            RankingArtworkFixture.song("rep", "Representative Long Cover Song", RankingArtworkFixture.longArtist, plays: 15),
            RankingArtworkFixture.song("less", "Less Played Song", RankingArtworkFixture.longArtist, plays: 2)
        ], to: dir)

        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        window.setContentSize(NSSize(width: 900, height: 660))
        content.layoutSubtreeIfNeeded()
        let nav = controller.navigation
        nav.setSidebarCollapsed(true, animated: false)

        for section in [HistorySection.overview, .years] {
            nav.select(section)
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(nav.frame.width, HistoryNavigation.collapsedWidth, accuracy: 1)
            XCTAssertLessThanOrEqual(content.frame.width, 900.5, "Content overflowed on \(section)")
            XCTAssertLessThanOrEqual(content.fittingSize.width, 900.5, "Minimum width grew on \(section): \(content.fittingSize.width)")
            XCTAssertLessThanOrEqual(window.frame.width, 901, "Window widened on \(section)")

            guard section == .overview else { continue }
            // Home now renders ranking buttons and accounts for unattributed time
            // separately. Inspect the visible column before switching to Years.
            let columns = InsightTestSupport.allViews(controller.homeRankings)
                .compactMap { $0 as? HomeRankingColumn }
            let artists = try XCTUnwrap(columns.first { column in
                InsightTestSupport.allViews(column).contains {
                    ($0 as? NSTextField)?.stringValue == "Top artists"
                }
            })
            XCTAssertFalse(artists.isHiddenOrHasHiddenAncestor)
            let rows = artists.arrangedSubviews.compactMap { $0 as? NSButton }
                .filter { !$0.isHidden && !$0.subviews.compactMap { $0 as? AlbumArtView }.isEmpty }
            let artist = try XCTUnwrap(rows.first {
                $0.accessibilityLabel()?.hasPrefix("1, \(RankingArtworkFixture.longArtist), ") == true
            })
            XCTAssertGreaterThan(artist.frame.width, 0)
            XCTAssertLessThanOrEqual(artist.frame.maxX, artists.bounds.width + 0.5)

            // Before the async catalog arrives the placeholder belongs to the
            // artist (AC), even when a representative song (RL) is available.
            let portrait = try XCTUnwrap(artist.subviews.compactMap { $0 as? AlbumArtView }.first)
            XCTAssertFalse(portrait.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(portrait.cornerStyle, .circular)
            XCTAssertEqual(portrait.accessibilityLabel(), "Portrait for \(RankingArtworkFixture.longArtist)")
            XCTAssertNil(portrait.artwork)
            XCTAssertEqual(portrait.monogram, "AC")

            let unassigned = try XCTUnwrap(store.snapshot.unassignedArtist)
            XCTAssertGreaterThan(unassigned.milliseconds, 0)
            let known = try XCTUnwrap(store.snapshot.rankedArtists.first)
            XCTAssertEqual(known.milliseconds + unassigned.milliseconds, store.snapshot.windowTotalMilliseconds)
            XCTAssertEqual(rows.count, 1, "Unassigned time must not create a second ranked artist")
            XCTAssertEqual(artist.accessibilityLabel(),
                           "1, \(RankingArtworkFixture.longArtist), \(FormatSupport.formatDuration(milliseconds: known.milliseconds))")
        }
    }

}
