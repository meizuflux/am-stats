import AppKit
import XCTest
@testable import ListeningHistory

@MainActor
final class UIQualityCleanupTests: XCTestCase {
    func testDiscoveryIndexBoundedSearchMatchesFullSearch() {
        let archive = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "a1", title: "Neon Harbor", artist: "Aurora Lane", album: "First Light", neighbors: [
                DiscoveryNeighbor(id: "a2", score: 0.4)
            ]),
            DiscoveryTrack(id: "a2", title: "neon harbor", artist: "aurora lane", album: "Night Edition", neighbors: [
                DiscoveryNeighbor(id: "a1", score: 0.9)
            ]),
            DiscoveryTrack(id: "b", title: "Paper Moons", artist: "Other", neighbors: []),
            DiscoveryTrack(id: "c", title: "Neon Static", artist: "Aurora Lane", album: "B-Sides", neighbors: [])
        ])
        let index = DiscoverySearchIndex(archive: archive)
        let full = index.search(query: "  NEON   harbor ")
        let bounded = index.searchLimited(query: "  NEON   harbor ", limit: 10)
        XCTAssertEqual(full.matches.map(\.id), bounded.matches.map(\.id))
        XCTAssertEqual(full.groups, bounded.groups)
        XCTAssertEqual(bounded.matchCount, 2)
        XCTAssertEqual(bounded.groupCount, 1)
        XCTAssertEqual(bounded.groups.first?.tracks.map(\.id), ["a1", "a2"])
    }

    func testMetalDonutHitTestAgreesWithSampledSegmentsMidTransition() {
        let from = [
            MetalDonutSegmentRange(key: "a", name: "A", start: 0, end: 1),
            MetalDonutSegmentRange(key: "b", name: "B", start: 1, end: 2)
        ]
        let to = [
            MetalDonutSegmentRange(key: "a", name: "A", start: 0, end: 2.4),
            MetalDonutSegmentRange(key: "c", name: "C", start: 2.4, end: 3.2)
        ]
        let transition = MetalDonutTransition(fromSegments: from, toSegments: to, startTime: 4, duration: 1)
        let sample = transition.sample(at: 4.35)
        for step in 0..<32 {
            let angle = Float(step) * 3.2 / 32 + 0.01
            let expected = sample.segments.first {
                $0.end - $0.start > 0.0001 && angle >= $0.start && angle <= $0.end
            }?.key
            XCTAssertEqual(transition.segmentKey(atAngle: angle, at: 4.35), expected)
        }
    }

    func testReplayPanelsShareClampedRevealProgress() {
        let panel = ReplayRecapPanel(tiles: [])
        XCTAssertEqual(panel.revealProgress, 1)
        panel.setRevealProgress(0.4)
        XCTAssertEqual(panel.revealProgress, 0.4, accuracy: 0.0001)
        panel.setRevealProgress(-1)
        XCTAssertEqual(panel.revealProgress, 0)
        panel.setRevealProgress(2)
        XCTAssertEqual(panel.revealProgress, 1)
    }
}
