import AppKit
import XCTest
@testable import ListeningHistory

enum DiscoveryTestSupport {
    static func archive() -> DiscoveryArchive {
        DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "a", title: "Neon Harbor", artist: "Aurora Lane", neighbors: [
                DiscoveryNeighbor(id: "b", score: 0.72),
                DiscoveryNeighbor(id: "c", score: 0.91),
                DiscoveryNeighbor(id: "d", score: 0.45)
            ]),
            DiscoveryTrack(id: "b", title: "Paper Moons", artist: nil, neighbors: [
                DiscoveryNeighbor(id: "a", score: 0.72),
                DiscoveryNeighbor(id: "c", score: 0.30)
            ]),
            DiscoveryTrack(id: "c", title: "Velvet Static", artist: "Aurora Lane", neighbors: [
                DiscoveryNeighbor(id: "a", score: 0.91),
                DiscoveryNeighbor(id: "b", score: 0.30)
            ]),
            DiscoveryTrack(id: "d", title: "Quiet Tides", artist: "Moss & Co", neighbors: [])
        ])
    }

    static func makeDirectory(archive: DiscoveryArchive? = DiscoveryTestSupport.archive(),
                              rawDiscovery: Data? = nil) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("discovery-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: InsightTestSupport.dashboardFixtureURL,
            to: dir.appendingPathComponent("dashboard.json")
        )
        if let rawDiscovery {
            try rawDiscovery.write(to: dir.appendingPathComponent("discovery.json"))
        } else if let archive {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(archive).write(to: dir.appendingPathComponent("discovery.json"))
        }
        return dir
    }

    static func writeRaw(_ string: String, to dir: URL) throws {
        try Data(string.utf8).write(to: dir.appendingPathComponent("discovery.json"))
    }
}

final class DiscoveryModelTests: XCTestCase {
    func testLoadsSiblingV1SortsNeighborsAndKeepsNullableArtist() throws {
        let dir = try DiscoveryTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path

        let archive = try XCTUnwrap(DiscoveryArchive.load(beside: dashboard))
        XCTAssertEqual(archive.schemaVersion, 1)
        XCTAssertEqual(archive.tracks.map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(archive.tracks[0].neighbors.map(\.id), ["c", "b", "d"])
        XCTAssertEqual(archive.tracks[0].neighbors.map(\.score), [0.91, 0.72, 0.45])
        XCTAssertNil(archive.tracks[1].artist)
        XCTAssertEqual(archive.tracks[2].artist, "Aurora Lane")
        XCTAssertTrue(archive.tracks[3].neighbors.isEmpty)

        XCTAssertNil(DiscoveryArchive.load(beside: nil))
        XCTAssertNil(DiscoveryArchive.load(beside: ""))
        XCTAssertNil(DiscoveryArchive.load(beside: dir.appendingPathComponent("other.json").path))
    }

    func testRejectsInvalidContractsAndDanglingNeighborReferences() throws {
        let base = DiscoveryTestSupport.archive()

        XCTAssertNil(DiscoveryArchive.normalized(DiscoveryArchive(schemaVersion: 2, tracks: base.tracks)))
        XCTAssertNil(DiscoveryArchive.normalized(DiscoveryArchive(schemaVersion: 1, tracks: [])))

        func single(_ track: DiscoveryTrack) -> DiscoveryArchive {
            DiscoveryArchive(schemaVersion: 1, tracks: [track])
        }
        let valid = DiscoveryTrack(id: "x", title: "Song", artist: nil, neighbors: [])
        XCTAssertNil(DiscoveryArchive.normalized(single(DiscoveryTrack(id: " ", title: "Song", artist: nil, neighbors: []))))
        XCTAssertNil(DiscoveryArchive.normalized(single(DiscoveryTrack(id: "x", title: "  ", artist: nil, neighbors: []))))
        XCTAssertNil(DiscoveryArchive.normalized(single(DiscoveryTrack(
            id: "x", title: "Song", artist: nil,
            neighbors: [DiscoveryNeighbor(id: "missing", score: 0.5)]
        ))))
        XCTAssertNil(DiscoveryArchive.normalized(single(DiscoveryTrack(
            id: "x", title: "Song", artist: nil,
            neighbors: [DiscoveryNeighbor(id: "x", score: 0.5)]
        ))))
        XCTAssertNil(DiscoveryArchive.normalized(single(DiscoveryTrack(
            id: "x", title: "Song", artist: nil,
            neighbors: [DiscoveryNeighbor(id: "x", score: 0.5), DiscoveryNeighbor(id: "x", score: 0.2)]
        ))))
        XCTAssertNil(DiscoveryArchive.normalized(DiscoveryArchive(schemaVersion: 1, tracks: [
            valid, DiscoveryTrack(id: "x", title: "Duplicate", artist: nil, neighbors: [])
        ])))

        let archiveWithScores = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "x", title: "Song", artist: "Artist", neighbors: [
                DiscoveryNeighbor(id: "y", score: 1.2)
            ]),
            DiscoveryTrack(id: "y", title: "Other", artist: nil, neighbors: [])
        ])
        XCTAssertNil(DiscoveryArchive.normalized(archiveWithScores))
        let negativeOutOfRange = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "x", title: "Song", artist: "Artist", neighbors: [
                DiscoveryNeighbor(id: "y", score: -1.01)
            ]),
            DiscoveryTrack(id: "y", title: "Other", artist: nil, neighbors: [])
        ])
        XCTAssertNil(DiscoveryArchive.normalized(negativeOutOfRange))
        let duplicateNeighbors = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "x", title: "Song", artist: "Artist", neighbors: [
                DiscoveryNeighbor(id: "y", score: 0.8),
                DiscoveryNeighbor(id: "y", score: 0.4)
            ]),
            DiscoveryTrack(id: "y", title: "Other", artist: nil, neighbors: [])
        ])
        XCTAssertNil(DiscoveryArchive.normalized(duplicateNeighbors))

        let dir = try DiscoveryTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        try DiscoveryTestSupport.writeRaw("{not json", to: dir)
        XCTAssertNil(DiscoveryArchive.load(beside: dashboard))
        try DiscoveryTestSupport.writeRaw(#"{"schemaVersion":2,"tracks":[]}"#, to: dir)
        XCTAssertNil(DiscoveryArchive.load(beside: dashboard))
        try DiscoveryTestSupport.writeRaw(#"{"schemaVersion":1,"tracks":[{"id":"x","title":"Song","artist":null,"neighbors":[{"id":"ghost","score":0.5}]}]}"#, to: dir)
        XCTAssertNil(DiscoveryArchive.load(beside: dashboard))
    }

    func testNormalizationTrimsTextSortsTiesAndLeavesOpaqueIDsAlone() {
        let archive = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "Track A", title: "  Alpha  ", artist: "  Artist  ", neighbors: [
                DiscoveryNeighbor(id: "Track C", score: 0.5),
                DiscoveryNeighbor(id: "Track B", score: 0.5)
            ]),
            DiscoveryTrack(id: "Track B", title: "Beta", artist: "   ", neighbors: []),
            DiscoveryTrack(id: "Track C", title: "Gamma", artist: nil, neighbors: [
                DiscoveryNeighbor(id: "Track A", score: -1)
            ])
        ])
        let normalized = DiscoveryArchive.normalized(archive)
        XCTAssertNotNil(normalized)
        XCTAssertEqual(normalized?.tracks[0].id, "Track A")
        XCTAssertEqual(normalized?.tracks[0].title, "Alpha")
        XCTAssertEqual(normalized?.tracks[0].artist, "Artist")
        XCTAssertNil(normalized?.tracks[1].artist)
        // Equal scores sort by title, so Beta precedes Gamma.
        XCTAssertEqual(normalized?.tracks[0].neighbors.map(\.id), ["Track B", "Track C"])
        XCTAssertEqual(normalized?.tracks[2].neighbors.first?.score, -1)
    }

    func testPresentationSearchAndRankingHelpers() {
        let archive = try! XCTUnwrap(DiscoveryArchive.normalized(DiscoveryTestSupport.archive()))
        let seed = archive.tracks[0]
        let results = DiscoveryPresentation.rankedNeighbors(for: seed, in: archive)
        XCTAssertEqual(results.map(\.track.id), ["c", "b", "d"])
        XCTAssertEqual(results.map(\.score), [0.91, 0.72, 0.45])
        XCTAssertEqual(DiscoveryPresentation.artistText(nil), "Unknown artist")
        XCTAssertEqual(DiscoveryPresentation.artistText("Aurora Lane"), "Aurora Lane")
        XCTAssertEqual(DiscoveryPresentation.scoreText(0.82), "0.82")
        XCTAssertEqual(DiscoveryPresentation.scoreText(1), "1.00")
        XCTAssertTrue(DiscoveryPresentation.matches(seed, query: "AURORA"))
        XCTAssertTrue(DiscoveryPresentation.matches(seed, query: "harbor"))
        XCTAssertFalse(DiscoveryPresentation.matches(seed, query: "   "))
        XCTAssertEqual(DiscoveryPresentation.searchResults(archive.tracks, query: "aurora").map(\.id), ["a", "c"])
        XCTAssertEqual(DiscoveryPresentation.searchResults(archive.tracks, query: "paper").map(\.id), ["b"])
        XCTAssertTrue(DiscoveryPresentation.searchResults(archive.tracks, query: "absent").isEmpty)
        XCTAssertTrue(DiscoveryPresentation.similarityExplanation.localizedCaseInsensitiveContains("cosine"))
        XCTAssertTrue(DiscoveryPresentation.similarityExplanation.localizedCaseInsensitiveContains("not audio"))
        XCTAssertEqual(DiscoveryPresentation.missingCommand, "just discovery")
        XCTAssertTrue(DiscoveryPresentation.sourceSummary(trackCount: 4, neighborCount: 7).contains("discovery.json"))
        XCTAssertTrue(DiscoveryPresentation.sourceSummary(trackCount: 1, neighborCount: 1).contains("1 song"))
        XCTAssertTrue(DiscoveryPresentation.sourceSummary(trackCount: 1, neighborCount: 1).contains("1 ranked link"))
    }
}

final class DiscoveryViewTests: XCTestCase {
    @MainActor
    func testMissingAndInvalidDiscoveryShowJustDiscoveryState() throws {
        let missing = DiscoveryView(snapshotPath: "/tmp/discovery-none-\(UUID().uuidString)/dashboard.json")
        let (w1, _) = InsightTestSupport.host(missing, size: NSSize(width: 900, height: 660))
        defer { w1.close() }
        let state = try XCTUnwrap(missing.missingStateView)
        XCTAssertEqual(state.commandLabel.stringValue, "just discovery")
        XCTAssertEqual(DiscoveryMissingStateView.discoveryCommand, "just discovery")
        XCTAssertTrue(state.commandLabel.isSelectable)
        XCTAssertTrue(state.titleText.contains("Discovery"))
        XCTAssertTrue(state.messageText.contains("discovery.json"))
        XCTAssertTrue(state.messageText.contains("included track IDs"))
        XCTAssertTrue(missing.scrollView.superview == nil)

        let dir = try DiscoveryTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try DiscoveryTestSupport.writeRaw(#"{"schemaVersion":1,"tracks":[{"id":"a","title":"Song","artist":null,"neighbors":[{"id":"missing","score":0.5}]}]}"#, to: dir)
        let invalid = DiscoveryView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        let (w2, _) = InsightTestSupport.host(invalid, size: NSSize(width: 900, height: 660))
        defer { w2.close() }
        XCTAssertNotNil(invalid.missingStateView)
        XCTAssertNil(invalid.archive)
    }

    @MainActor
    func testSeedSearchRanksNeighborsWithArtistAndHonestExplanation() throws {
        let dir = try DiscoveryTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let view = DiscoveryView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertNil(view.missingStateView)
        XCTAssertNotNil(view.archive)
        XCTAssertNil(view.selectedSeed)
        XCTAssertTrue(view.seedResultsStack.isHidden)
        XCTAssertTrue(view.neighborsStack.isHidden)
        XCTAssertFalse(view.neighborsEmptyLabel.isHidden)
        XCTAssertTrue(view.neighborsEmptyLabel.stringValue.contains("Choose a seed song"))
        XCTAssertEqual(view.seedTitleLabel.stringValue, "No seed selected")
        XCTAssertTrue(view.seedBadge.isHidden)
        XCTAssertEqual(view.explanationLabel.stringValue, DiscoveryPresentation.similarityExplanation)
        XCTAssertTrue(view.explanationLabel.stringValue.contains("cosine similarity"))
        XCTAssertTrue(view.explanationLabel.stringValue.contains("not audio"))

        view.setSearchQuery("aurora")
        XCTAssertEqual(view.searchQuery, "aurora")
        XCTAssertEqual(view.searchField.stringValue, "aurora")
        XCTAssertEqual(view.seedResults.map(\.id), ["a", "c"])
        XCTAssertEqual(view.seedMatchCount, 2)
        XCTAssertFalse(view.seedResultsStack.isHidden)
        XCTAssertEqual(view.seedButtons.count, 2)
        XCTAssertEqual(view.seedButtons[0].track.id, "a")
        XCTAssertTrue(view.seedResultsLabel.stringValue.contains("2 matches"))
        XCTAssertTrue(view.seedButtons[0].accessibilityLabel()?.contains("Neon Harbor") ?? false)
        XCTAssertTrue(view.seedButtons[0].accessibilityLabel()?.contains("Aurora Lane") ?? false)

        // Search field action path selects the first result.
        view.seedButtons[0].performClick(nil)
        XCTAssertEqual(view.selectedSeedID, "a")
        XCTAssertEqual(view.selectedSeed?.title, "Neon Harbor")
        XCTAssertEqual(view.seedTitleLabel.stringValue, "Neon Harbor")
        XCTAssertEqual(view.seedArtistLabel.stringValue, "Aurora Lane")
        XCTAssertFalse(view.seedBadge.isHidden)
        XCTAssertTrue(view.seedBadge.text == "SEED")
        XCTAssertEqual(view.neighbors.map(\.track.id), ["c", "b", "d"])
        XCTAssertEqual(view.neighbors.map(\.score), [0.91, 0.72, 0.45])
        XCTAssertEqual(view.neighborRows.map(\.rankLabel.stringValue), ["1", "2", "3"])
        XCTAssertEqual(view.neighborRows.map(\.titleLabel.stringValue), ["Velvet Static", "Paper Moons", "Quiet Tides"])
        XCTAssertEqual(view.neighborRows.map(\.artistLabel.stringValue), ["Aurora Lane", "Unknown artist", "Moss & Co"])
        XCTAssertEqual(view.neighborRows.map(\.scoreLabel.stringValue), ["0.91", "0.72", "0.45"])
        XCTAssertTrue(view.neighborRows.allSatisfy { $0.similarityLabel.stringValue == "cosine similarity" })
        XCTAssertFalse(view.neighborsStack.isHidden)
        XCTAssertTrue(view.neighborsEmptyLabel.isHidden)
        XCTAssertEqual(view.neighborsCountLabel.stringValue, "3 neighbors")
        XCTAssertTrue(view.neighborRows[1].accessibilityLabel()?.contains("Unknown artist") ?? false)
        XCTAssertTrue(view.neighborRows[0].accessibilityLabel()?.contains("cosine similarity 0.91") ?? false)
        XCTAssertTrue(view.neighborRows[0].accessibilityLabel()?.contains("not audio") ?? false)
        XCTAssertEqual(view.seedSummaryLabel.stringValue, "3 ranked neighbors")

        // Native search-clearing and action wiring.
        view.searchField.stringValue = "paper"
        view.searchField.sendAction(view.searchField.action, to: view.searchField.target)
        XCTAssertEqual(view.searchQuery, "paper")
        XCTAssertEqual(view.seedResults.map(\.id), ["b"])
        view.seedButtons[0].performClick(nil)
        XCTAssertEqual(view.selectedSeedID, "b")
        XCTAssertEqual(view.seedArtistLabel.stringValue, "Unknown artist")
        XCTAssertEqual(view.neighbors.map(\.track.id), ["a", "c"])
        XCTAssertEqual(view.neighborRows[1].artistLabel.stringValue, "Aurora Lane")
        XCTAssertTrue(view.neighborRows.allSatisfy { $0.artistLabel.stringValue.isEmpty == false })

        // A seed with no neighbors explains that state and keeps the seed visible.
        view.setSearchQuery("quiet")
        XCTAssertEqual(view.seedResults.map(\.id), ["d"])
        view.seedButtons[0].performClick(nil)
        XCTAssertEqual(view.selectedSeedID, "d")
        XCTAssertTrue(view.neighbors.isEmpty)
        XCTAssertTrue(view.neighborRows.isEmpty)
        XCTAssertTrue(view.neighborsStack.isHidden)
        XCTAssertFalse(view.neighborsEmptyLabel.isHidden)
        XCTAssertTrue(view.neighborsEmptyLabel.stringValue.contains("Quiet Tides"))
        XCTAssertEqual(view.neighborsCountLabel.stringValue, "0 neighbors")
        XCTAssertEqual(view.seedSummaryLabel.stringValue, "0 ranked neighbors")

        // Clearing the query collapses results without losing the active seed.
        view.setSearchQuery("  ")
        XCTAssertEqual(view.searchQuery, "")
        XCTAssertTrue(view.seedResults.isEmpty)
        XCTAssertTrue(view.seedResultsStack.isHidden)
        XCTAssertTrue(view.seedResultsLabel.stringValue.contains("Type a song title or artist"))
        XCTAssertEqual(view.selectedSeedID, "d")

        // No match state is distinct from no seed selected.
        view.setSearchQuery("zzzz")
        XCTAssertTrue(view.seedResults.isEmpty)
        XCTAssertTrue(view.seedResultsStack.isHidden)
        XCTAssertTrue(view.seedResultsLabel.stringValue.contains("No songs in discovery.json match"))
        view.selectSeed(id: "not-a-track")
        XCTAssertEqual(view.selectedSeedID, "d")
    }

    @MainActor
    func testSeedSearchCapsLargeResultSetsWhileReportingTotal() throws {
        var tracks: [DiscoveryTrack] = []
        for index in 0..<20 {
            tracks.append(DiscoveryTrack(id: "t\(index)", title: "Common Song \(index)", artist: "Artist", neighbors: []))
        }
        let archive = DiscoveryArchive(schemaVersion: 1, tracks: tracks)
        let dir = try DiscoveryTestSupport.makeDirectory(archive: archive)
        defer { try? FileManager.default.removeItem(at: dir) }
        let view = DiscoveryView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        view.setSearchQuery("common")
        XCTAssertEqual(view.seedMatchCount, 20)
        XCTAssertEqual(view.seedResults.count, DiscoveryPresentation.maxSeedResults)
        XCTAssertEqual(view.seedButtons.count, DiscoveryPresentation.maxSeedResults)
        XCTAssertTrue(view.seedResultsLabel.stringValue.contains("Showing 12 of 20 matches"))
    }

    @MainActor
    func testAdaptiveLayoutAtDefaultAndCompactSizes() throws {
        let dir = try DiscoveryTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let view = DiscoveryView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        view.setSearchQuery("aurora")
        view.selectSeed(id: "a")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }

        for size in [NSSize(width: 1140, height: 854), NSSize(width: 900, height: 660), NSSize(width: 640, height: 600)] {
            window.setContentSize(size)
            window.contentView?.layoutSubtreeIfNeeded()
            view.layoutSubtreeIfNeeded()
            view.document.layoutSubtreeIfNeeded()

            XCTAssertGreaterThan(view.searchField.frame.width, 200)
            XCTAssertGreaterThan(view.searchField.frame.height, 0)
            XCTAssertGreaterThan(view.seedButtons.count, 0)
            XCTAssertGreaterThan(view.neighborRows.count, 0)
            XCTAssertGreaterThan(view.neighborsCard.frame.width, 0)
            XCTAssertGreaterThan(view.explanationLabel.frame.height, 0)
            XCTAssertLessThan(view.neighborsCard.frame.maxY, view.seedCard.frame.minY + 0.5)
            XCTAssertLessThanOrEqual(view.neighborsCard.frame.maxX, view.document.bounds.maxX + 0.5)
            XCTAssertLessThanOrEqual(view.seedCard.frame.maxX, view.document.bounds.maxX + 0.5)
            for row in view.neighborRows {
                XCTAssertGreaterThan(row.frame.width, 0)
                XCTAssertLessThanOrEqual(row.frame.maxX, view.neighborsStack.bounds.maxX + 0.5)
                XCTAssertLessThanOrEqual(row.titleLabel.frame.maxX, row.bounds.maxX + 0.5)
                XCTAssertLessThanOrEqual(row.artistLabel.frame.maxX, row.bounds.maxX + 0.5)
                XCTAssertGreaterThanOrEqual(row.titleLabel.frame.minX, row.rankLabel.frame.maxX)
            }
            XCTAssertGreaterThanOrEqual(view.explanationLabel.frame.minX, view.neighborsCard.bounds.minX)
            XCTAssertLessThanOrEqual(view.explanationLabel.frame.maxX, view.neighborsCard.bounds.maxX + 0.5)
            XCTAssertEqual(view.accessibilityLabel(), "Similar songs")
            XCTAssertEqual(view.searchField.accessibilityLabel(), "Search songs or artists for a seed")
        }

        // Second neighbor seed has a nullable artist; ensure its row still displays a fallback.
        view.selectSeed(id: "b")
        window.setContentSize(NSSize(width: 640, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.neighborRows[1].artistLabel.stringValue, "Aurora Lane")
        XCTAssertGreaterThan(view.neighborRows[1].artistLabel.frame.width, 0)
    }
}
