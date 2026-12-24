import AppKit
import XCTest
@testable import ListeningHistory

@MainActor
final class ReplayAlbumContextTests: XCTestCase {
    private func archiveJSON(albums: String) -> Data {
        let text = """
        {
          "schemaVersion": 1,
          "through": "2024-12-31",
          "periods": [{
            "key": "2024",
            "firstDay": "2024-01-01",
            "lastDay": "2024-12-31",
            "partial": false,
            "milliseconds": 10000000,
            "plays": 100,
            "skips": 1,
            "activeDays": 200,
            "artistCount": 2,
            "songCount": 2,
            "streakDays": 3,
            "streakStart": "2024-01-01",
            "streakEnd": "2024-01-03",
            "artists": [{"name": "Artist", "milliseconds": 10000000, "plays": 100}],
            "songs": [{"name": "Song", "milliseconds": 10000000, "plays": 100}],
            "albums": \(albums),
            "genres": [{"name": "Indie", "milliseconds": 10000000}],
            "daily": [{"date": "2024-01-01", "milliseconds": 10000000, "plays": 100}],
            "genreMilliseconds": 10000000
          }]
        }
        """
        return Data(text.utf8)
    }

    private func decodedPeriod(_ albums: String) throws -> ReplayPeriod {
        let archive = try JSONDecoder().decode(ReplayArchive.self, from: archiveJSON(albums: albums))
        let validated = try XCTUnwrap(ReplayArchive.validated(archive))
        return try XCTUnwrap(validated.periods.first)
    }

    func testDecodesLegacyMissingAndNullAsUnavailable() throws {
        let period = try decodedPeriod("""
        [
          {"name": "Legacy Album", "milliseconds": 2000000},
          {"name": "Null Album", "milliseconds": 1500000, "albumContextMilliseconds": null, "unknownContextMilliseconds": null}
        ]
        """)
        XCTAssertEqual(period.albums.count, 2)
        XCTAssertNil(period.albums[0].albumContextMilliseconds)
        XCTAssertNil(period.albums[0].unknownContextMilliseconds)
        XCTAssertNil(period.albums[1].albumContextMilliseconds)
        XCTAssertNil(period.albums[1].unknownContextMilliseconds)
        XCTAssertEqual(period.albums[0].milliseconds, 2_000_000)
    }

    func testDecodesNewContextFieldsIncludingObservedZero() throws {
        let period = try decodedPeriod("""
        [
          {"name": "Observed", "milliseconds": 1800000, "albumContextMilliseconds": 1200000, "unknownContextMilliseconds": 300000},
          {"name": "Zero Context", "milliseconds": 900000, "albumContextMilliseconds": 0, "unknownContextMilliseconds": 0}
        ]
        """)
        XCTAssertEqual(period.albums[0].albumContextMilliseconds, 1_200_000)
        XCTAssertEqual(period.albums[0].unknownContextMilliseconds, 300_000)
        XCTAssertEqual(period.albums[1].albumContextMilliseconds, 0)
        XCTAssertEqual(period.albums[1].unknownContextMilliseconds, 0)
    }

    func testMalformedContextValuesFallBackToUnavailable() throws {
        let period = try decodedPeriod("""
        [
          {"name": "Negative", "milliseconds": 1000000, "albumContextMilliseconds": -1, "unknownContextMilliseconds": -5},
          {"name": "Over Total", "milliseconds": 1000000, "albumContextMilliseconds": 1000001, "unknownContextMilliseconds": 2000000},
          {"name": "Sum Over", "milliseconds": 1000000, "albumContextMilliseconds": 700000, "unknownContextMilliseconds": 400000},
          {"name": "Wrong Type", "milliseconds": 1000000, "albumContextMilliseconds": "600000", "unknownContextMilliseconds": true}
        ]
        """)
        XCTAssertEqual(period.albums.count, 4)
        for album in period.albums {
            XCTAssertNil(album.albumContextMilliseconds, album.name)
            XCTAssertNil(album.unknownContextMilliseconds, album.name)
        }
        // A bad sibling value still keeps the valid context field.
        let partial = try decodedPeriod("""
        [{"name": "Partial", "milliseconds": 1000000, "albumContextMilliseconds": -1, "unknownContextMilliseconds": 250000}]
        """)
        XCTAssertNil(partial.albums[0].albumContextMilliseconds)
        XCTAssertEqual(partial.albums[0].unknownContextMilliseconds, 250_000)
    }

    func testRoundTripPreservesAdditiveFieldsAndOldSnapshot() throws {
        let new = try decodedPeriod("""
        [{"name": "Album", "milliseconds": 1000000, "plays": null, "albumContextMilliseconds": 600000, "unknownContextMilliseconds": 100000}]
        """)
        let data = try JSONEncoder().encode(ReplayArchive(schemaVersion: 1, through: "2024-12-31", periods: [new]))
        let decoded = try JSONDecoder().decode(ReplayArchive.self, from: data)
        XCTAssertEqual(decoded.periods[0].albums[0].albumContextMilliseconds, 600_000)
        XCTAssertEqual(decoded.periods[0].albums[0].unknownContextMilliseconds, 100_000)

        let oldData = Data("""
        {"name": "Old", "milliseconds": 1000000, "plays": null}
        """.utf8)
        let old = try JSONDecoder().decode(ReplayRank.self, from: oldData)
        XCTAssertNil(old.albumContextMilliseconds)
        XCTAssertNil(old.unknownContextMilliseconds)
    }

    func testStoryKeepsAllContextRankingAndPropagatesDisplayText() throws {
        let period = try decodedPeriod("""
        [
          {"name": "Higher Context Lower Total", "milliseconds": 900000, "albumContextMilliseconds": 900000},
          {"name": "Rank Leader", "milliseconds": 3000000, "albumContextMilliseconds": 1200000, "unknownContextMilliseconds": 300000},
          {"name": "Zero Album", "milliseconds": 2000000, "albumContextMilliseconds": 0, "unknownContextMilliseconds": 0},
          {"name": "Legacy", "milliseconds": 1000000}
        ]
        """)
        let story = ReplayStoryBuilder.build(period: period, insights: [])
        let albums = try XCTUnwrap(story.chapters[4].body.ranking)
        XCTAssertEqual(albums.items.map(\.name), ["Rank Leader", "Zero Album", "Legacy", "Higher Context Lower Total"])
        XCTAssertEqual(albums.items.map(\.milliseconds), [3_000_000, 2_000_000, 1_000_000, 900_000])

        let leader = albums.items[0]
        XCTAssertEqual(leader.albumContextDisplayText, "Album \(ReplayStoryFormat.duration(milliseconds: 1_200_000))")
        XCTAssertEqual(leader.unknownContextDisplayText, "Unknown \(ReplayStoryFormat.duration(milliseconds: 300_000))")
        XCTAssertEqual(leader.albumContextRowAccessibilityText,
                       "all contexts \(ReplayStoryFormat.duration(milliseconds: 3_000_000)), album context \(ReplayStoryFormat.duration(milliseconds: 1_200_000)), unknown context \(ReplayStoryFormat.duration(milliseconds: 300_000))")

        let zero = albums.items[1]
        XCTAssertEqual(zero.albumContextDisplayText, "Album \(ReplayStoryFormat.duration(milliseconds: 0))")
        XCTAssertNil(zero.unknownContextDisplayText)

        let legacy = albums.items[2]
        XCTAssertEqual(legacy.albumContextDisplayText, "Album unavailable")
        XCTAssertNil(legacy.albumContextText)
        XCTAssertEqual(legacy.albumContextRowAccessibilityText,
                       "all contexts \(ReplayStoryFormat.duration(milliseconds: 1_000_000)), album context unavailable")
        XCTAssertFalse(legacy.albumContextDisplayText.contains("0m"))

        // Non-album chapters do not gain album context fields.
        let artists = try XCTUnwrap(story.chapters[2].body.ranking)
        XCTAssertTrue(artists.items.allSatisfy { $0.albumContextMilliseconds == nil && $0.unknownContextMilliseconds == nil })
    }

    func testAlbumCopyAndSourcesDoNotPresentMixedShare() throws {
        let period = try decodedPeriod("""
        [
          {"name": "Album A", "milliseconds": 3000000, "albumContextMilliseconds": 2700000, "unknownContextMilliseconds": 300000},
          {"name": "Album B", "milliseconds": 2000000, "albumContextMilliseconds": 2000000, "unknownContextMilliseconds": 0},
          {"name": "Album C", "milliseconds": 1000000}
        ]
        """)
        let story = ReplayStoryBuilder.build(period: period, insights: [])
        let chapter = story.chapters[4]
        let albums = try XCTUnwrap(chapter.body.ranking)
        XCTAssertTrue(chapter.lede.contains("All-context Play Activity album time"))
        XCTAssertTrue(chapter.lede.contains("title"))
        XCTAssertTrue(albums.facts.contains { $0.label == "Album measure" && $0.value == "All-context Play Activity time" })
        XCTAssertTrue(albums.facts.contains { $0.label == "Album identity" && $0.value == "Title-based" })
        XCTAssertFalse(albums.facts.contains { $0.label.contains("share") })
        XCTAssertEqual(albums.metric?.caption, "All-context Play Activity album time")
        XCTAssertFalse(albums.metric?.caption.contains("%") ?? true)
        XCTAssertTrue(albums.items.allSatisfy { $0.share == 0 })

        // Header distinguishes Daily Tracks overall totals from Play Activity album ranking.
        let header = ReplayHeaderView(index: ReplayPeriodIndex(periods: [period]), initialTitle: "2024")
        header.update(story: story, selectedYear: 2024)
        let metaLabel = try XCTUnwrap(header.subviews.compactMap { $0 as? ReplayTextView }
            .first { $0.accessibilityLabel()?.contains("Daily Tracks") ?? false })
        let ax = try XCTUnwrap(metaLabel.accessibilityLabel())
        XCTAssertTrue(ax.contains("Daily Tracks"))
        XCTAssertTrue(ax.contains("Album rankings use Play Activity album time"))
        XCTAssertTrue(metaLabel.toolTip?.contains("Album rankings use Play Activity album time") ?? false)
    }

    func testCompactAlbumContextLinesFitWithoutHidingValues() throws {
        let items: [ReplayRankItem] = [
            ReplayRankItem(rank: 1, name: "Long Album", milliseconds: 5_400_000,
                           plays: nil, share: 0, albumContextMilliseconds: 4_320_000,
                           unknownContextMilliseconds: 1_080_000),
            ReplayRankItem(rank: 2, name: "Zero Context", milliseconds: 2_000_000,
                           plays: nil, share: 0, albumContextMilliseconds: 0,
                           unknownContextMilliseconds: 0),
            ReplayRankItem(rank: 3, name: "Legacy Album", milliseconds: 1_000_000,
                           plays: nil, share: 0)
        ]
        let leading = try XCTUnwrap(ReplayRankPanel.albumContextLine(for: items[0], stacked: false))
        XCTAssertTrue(leading.contains("Album"))
        XCTAssertTrue(leading.contains("Unknown"))
        XCTAssertTrue(leading.contains(ReplayStoryFormat.duration(milliseconds: 4_320_000)))
        XCTAssertTrue(leading.contains(ReplayStoryFormat.duration(milliseconds: 1_080_000)))
        XCTAssertTrue(ReplayRankPanel.albumContextLine(for: items[0], stacked: true) == nil)

        let zero = try XCTUnwrap(ReplayRankPanel.albumContextLine(for: items[1], stacked: false))
        XCTAssertEqual(zero, "Album \(ReplayStoryFormat.duration(milliseconds: 0))")
        let legacy = try XCTUnwrap(ReplayRankPanel.albumContextLine(for: items[2], stacked: false))
        XCTAssertEqual(legacy, "Album unavailable")
        XCTAssertFalse(legacy.contains("0m"))

        for width in [CGFloat(280), 320, 374, 520] {
            let trailingW = ReplayRankPanel.albumTrailingWidth(panelWidth: width)
            for text in [leading, legacy] {
                let font = ReplayRankPanel.fittedAlbumFont(text, maxWidth: trailingW, maximum: 10.5, weight: .medium)
                XCTAssertGreaterThanOrEqual(font.pointSize, 8)
                XCTAssertLessThanOrEqual(ReplayDraw.textSize(text, font: font, maxWidth: trailingW).width, trailingW,
                                         "text hidden at width \(width): \(text)")
            }
        }

        // The compact panel still exposes both values to accessibility and renders.
        let ranking = ReplayRanking(spotlightLabel: "Top album", spotlightName: "Long Album",
                                    metric: nil, facts: [], items: items, showsPlays: false,
                                    emptyMessage: "No album detail.")
        let panel = ReplayRankPanel(ranking: ranking, kind: .albums)
        panel.frame = NSRect(x: 0, y: 0, width: 300, height: 360)
        let label = try XCTUnwrap(panel.accessibilityLabel())
        XCTAssertTrue(label.contains("all contexts"))
        XCTAssertTrue(label.contains("unknown context"))
        XCTAssertTrue(label.contains("album context unavailable"))
        panel.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(panel.bitmapImageRepForCachingDisplay(in: panel.bounds))
        panel.cacheDisplay(in: panel.bounds, to: rep)
        XCTAssertNotNil(rep.representation(using: .png, properties: [:]))
    }

    func testAlbumPanelExposesVisibleAndAccessibleContext() throws {
        _ = NSApplication.shared
        let period = try decodedPeriod("""
        [
          {"name": "New Album", "milliseconds": 3000000, "albumContextMilliseconds": 1200000, "unknownContextMilliseconds": 300000},
          {"name": "Legacy Album", "milliseconds": 2000000, "albumContextMilliseconds": null, "unknownContextMilliseconds": null}
        ]
        """)
        let story = ReplayStoryBuilder.build(period: period, insights: [])
        let albums = try XCTUnwrap(story.chapters[4].body.ranking)
        let panel = ReplayRankPanel(ranking: albums, kind: .albums)
        panel.frame = NSRect(x: 0, y: 0, width: 520, height: 420)

        let label = try XCTUnwrap(panel.accessibilityLabel())
        XCTAssertTrue(label.contains("New Album"))
        XCTAssertTrue(label.contains("all contexts \(ReplayStoryFormat.duration(milliseconds: 3_000_000))"))
        XCTAssertTrue(label.contains("album context \(ReplayStoryFormat.duration(milliseconds: 1_200_000))"))
        XCTAssertTrue(label.contains("unknown context \(ReplayStoryFormat.duration(milliseconds: 300_000))"))
        XCTAssertTrue(label.contains("album context unavailable"))
        XCTAssertTrue(label.contains(ReplayRanking.albumContextNote))
        XCTAssertTrue(label.contains("Container Type"))
        XCTAssertTrue(label.contains("title-based"))

        let tip = try XCTUnwrap(panel.toolTip)
        XCTAssertTrue(tip.contains("all contexts"))
        XCTAssertTrue(tip.contains("album context unavailable"))
        XCTAssertTrue(tip.contains(ReplayRanking.albumContextNote))

        // A zero observed context is shown as zero, not unavailable.
        let zeroPeriod = try decodedPeriod("""
        [{"name": "Zero Album", "milliseconds": 1000000, "albumContextMilliseconds": 0, "unknownContextMilliseconds": 0}]
        """)
        let zeroAlbums = try XCTUnwrap(ReplayStoryBuilder.build(period: zeroPeriod, insights: []).chapters[4].body.ranking)
        let zeroPanel = ReplayRankPanel(ranking: zeroAlbums, kind: .albums)
        let zeroLabel = try XCTUnwrap(zeroPanel.accessibilityLabel())
        XCTAssertTrue(zeroLabel.contains("album context \(ReplayStoryFormat.duration(milliseconds: 0))"))
        XCTAssertFalse(zeroLabel.contains("unavailable"))
        XCTAssertFalse(zeroLabel.contains("unknown context"))

        // The drawn panel renders observed and legacy data without crashing.
        panel.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(panel.bitmapImageRepForCachingDisplay(in: panel.bounds))
        panel.cacheDisplay(in: panel.bounds, to: rep)
        XCTAssertNotNil(rep.representation(using: .png, properties: [:]))
    }
}
