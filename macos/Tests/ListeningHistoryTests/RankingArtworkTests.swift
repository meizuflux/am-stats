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

    static func writeStatistics(to dir: URL) throws {
        let archive = StatisticsArchive(
            schemaVersion: 1,
            through: through,
            periods: [
                StatisticsPeriod(
                    key: "all",
                    firstDay: "2023-12-16",
                    lastDay: through,
                    plays: 80,
                    skips: 2,
                    milliseconds: 4_800_000,
                    activeDays: 20,
                    artists: [
                        StatisticsRank(name: longArtist, plays: 30, skips: 1, milliseconds: 2_000_000),
                        StatisticsRank(name: "Unmatched Ranked Artist", plays: 12, skips: 0, milliseconds: 800_000)
                    ],
                    songs: [
                        StatisticsRank(name: "Unique Ranked Song", plays: 18, skips: 1, milliseconds: 1_200_000),
                        StatisticsRank(name: "Ambiguous Ranked Song", plays: 10, skips: 0, milliseconds: 600_000)
                    ]
                )
            ]
        )
        let data = try JSONEncoder().encode(archive)
        try data.write(to: dir.appendingPathComponent("statistics.json"))
    }

    @MainActor
    static func waitUntil(
        timeoutNanoseconds: UInt64 = 3_000_000_000,
        _ condition: @escaping @MainActor () -> Bool
    ) async -> Bool {
        let start = DispatchTime.now().uptimeNanoseconds
        while DispatchTime.now().uptimeNanoseconds - start < timeoutNanoseconds {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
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
        window.setContentSize(NSSize(width: 764, height: 660))
        content.layoutSubtreeIfNeeded()
        let nav = controller.navigation
        nav.setSidebarCollapsed(true, animated: false)

        let detailLoaded = await RankingArtworkFixture.waitUntil {
            InsightTestSupport.allViews(content)
                .compactMap { $0 as? ArtistRowControl }
                .contains { $0.cover.toolTip?.contains("Representative Long Cover Song") == true }
        }
        XCTAssertTrue(detailLoaded, "representative cover tooltip should populate from songs.json")

        for section in [HistorySection.overview, .years] {
            nav.select(section)
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(nav.frame.width, HistoryNavigation.collapsedWidth, accuracy: 1)
            XCTAssertLessThanOrEqual(content.frame.width, 764.5, "Content overflowed on \(section)")
            XCTAssertLessThanOrEqual(content.fittingSize.width, 764.5, "Minimum width grew on \(section): \(content.fittingSize.width)")
            XCTAssertLessThanOrEqual(window.frame.width, 765, "Window widened on \(section)")
        }

        let rows = InsightTestSupport.allViews(content).compactMap { $0 as? ArtistRowControl }.filter { !$0.isHidden }
        let firstArtist = try XCTUnwrap(rows.first)
        XCTAssertTrue(firstArtist.cover.toolTip?.contains("Representative song cover") == true)
        XCTAssertTrue(firstArtist.cover.toolTip?.contains(RankingArtworkFixture.longArtist) == true)
        XCTAssertEqual(firstArtist.cover.monogram, "AC", "Artist covers use artist-name initials")
        XCTAssertTrue((firstArtist.cover.accessibilityLabel() ?? "").contains("Representative song cover"))

        let nameLabels = InsightTestSupport.allViews(firstArtist).compactMap { $0 as? NSTextField }
            .filter { $0.stringValue == RankingArtworkFixture.longArtist || $0.stringValue.hasPrefix(RankingArtworkFixture.longGenre) }
        XCTAssertEqual(nameLabels.count, 2)
        for label in nameLabels {
            XCTAssertLessThanOrEqual(label.contentCompressionResistancePriority(for: .horizontal).rawValue, 49)
            XCTAssertEqual(label.lineBreakMode, .byTruncatingTail)
        }

        let unassignedRow = try XCTUnwrap(
            InsightTestSupport.allViews(content).compactMap { $0 as? UnassignedArtistRowControl }.first
        )
        let unassignedLabels = InsightTestSupport.allViews(unassignedRow).compactMap { $0 as? NSTextField }
        let unassignedName = try XCTUnwrap(unassignedLabels.first { $0.stringValue == UnassignedArtistStat.displayName })
        let unassignedTag = try XCTUnwrap(unassignedLabels.first { $0.stringValue.contains("No artist attribution") })
        XCTAssertLessThanOrEqual(unassignedName.contentCompressionResistancePriority(for: .horizontal).rawValue, 49)
        XCTAssertLessThanOrEqual(unassignedTag.contentCompressionResistancePriority(for: .horizontal).rawValue, 49)
        XCTAssertLessThanOrEqual(unassignedName.frame.maxX, unassignedRow.bounds.width + 0.5)
        XCTAssertLessThanOrEqual(unassignedTag.frame.maxX, unassignedRow.bounds.width + 0.5)

        let note = try XCTUnwrap(
            InsightTestSupport.allViews(content).compactMap { $0 as? NSTextField }
                .first { $0.stringValue.contains(UnassignedArtistStat.explanation) }
        )
        XCTAssertLessThanOrEqual(note.contentCompressionResistancePriority(for: .horizontal).rawValue, 49)
    }

    @MainActor
    func testStatisticsArtistAndSongRowsShowCoversWithRepresentativeTooltips() async throws {
        _ = NSApplication.shared
        let dir = try RankingArtworkFixture.directory("statistics")
        defer { try? FileManager.default.removeItem(at: dir) }
        try RankingArtworkFixture.writeInflatedDashboard(to: dir)
        try RankingArtworkFixture.writeSongs([
            RankingArtworkFixture.song("rep", "Representative Long Cover Song", RankingArtworkFixture.longArtist, plays: 18),
            RankingArtworkFixture.song("unique", "Unique Ranked Song", "Ranked Song Artist", plays: 9),
            RankingArtworkFixture.song("dup-1", "Ambiguous Ranked Song", "Artist One", plays: 5),
            RankingArtworkFixture.song("dup-2", "Ambiguous Ranked Song", "Artist Two", plays: 8)
        ], to: dir)
        try RankingArtworkFixture.writeStatistics(to: dir)
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let archive = try XCTUnwrap(StatisticsArchive.load(beside: dashboard))
        let view = StatisticsView(archive: archive, sourcePath: dashboard)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()

        let loaded = await RankingArtworkFixture.waitUntil {
            view.artistsCard.rows.first?.cover.toolTip?.contains("Representative Long Cover Song") == true
                && view.songsCard.rows.first?.cover.toolTip?.contains("Unique Ranked Song") == true
        }
        XCTAssertTrue(loaded, "ranked cover tooltips should populate from songs.json")

        let artistRow = try XCTUnwrap(view.artistsCard.rows.first)
        XCTAssertTrue(artistRow.cover.toolTip?.contains("Representative song cover") == true)
        XCTAssertTrue(artistRow.cover.toolTip?.contains(RankingArtworkFixture.longArtist) == true)
        XCTAssertEqual(artistRow.cover.monogram, "AC", "Ranked artist covers use artist-name initials")

        let unmatchedArtist = try XCTUnwrap(view.artistsCard.rows.dropFirst().first)
        XCTAssertEqual(unmatchedArtist.cover.toolTip, "Cover for Unmatched Ranked Artist")
        XCTAssertEqual(unmatchedArtist.cover.monogram, "UR")

        let uniqueSong = try XCTUnwrap(view.songsCard.rows.first)
        XCTAssertEqual(uniqueSong.cover.monogram, "UR", "Ranked song covers use title-only initials")
        XCTAssertTrue(uniqueSong.cover.toolTip?.contains("Unique Ranked Song") == true)
        XCTAssertTrue(uniqueSong.cover.toolTip?.contains("Ranked Song Artist") == true)

        let ambiguousSong = try XCTUnwrap(view.songsCard.rows.dropFirst().first)
        XCTAssertEqual(ambiguousSong.cover.monogram, "AR")
        XCTAssertEqual(ambiguousSong.cover.toolTip, "Cover for Ambiguous Ranked Song")
    }
}
