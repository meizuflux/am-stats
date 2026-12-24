import AppKit
import XCTest
@testable import ListeningHistory

final class MetalDonutTransitionTests: XCTestCase {
    private func genre(_ key: String, _ name: String, _ milliseconds: Int64) -> GenreStat {
        GenreStat(
            index: 0,
            key: key,
            name: name,
            milliseconds: milliseconds,
            minutes: Int(milliseconds / 60_000),
            share: 0,
            windowMilliseconds: milliseconds,
            windowMinutes: Int(milliseconds / 60_000),
            shareOfWindowGenre: 0,
            isOther: false,
            isUnknown: false,
            memberCount: 1
        )
    }

    private func range(_ key: String, _ start: Float, _ end: Float) -> MetalDonutSegmentRange {
        MetalDonutSegmentRange(key: key, name: key, start: start, end: end)
    }

    func testSampleEndpointsAndMonotonicMidpoint() {
        let transition = MetalDonutTransition(
            fromSegments: [range("a", 0, 1), range("b", 1, 2)],
            toSegments: [range("a", 0, 1.5), range("b", 1.5, 2)],
            startTime: 10,
            duration: 1
        )
        let start = transition.sample(at: 10)
        XCTAssertEqual(start.segments, [range("a", 0, 1), range("b", 1, 2)])
        XCTAssertFalse(start.isFinished)

        let mid = transition.sample(at: 10.5)
        XCTAssertGreaterThan(mid.segments[0].end, 1)
        XCTAssertLessThan(mid.segments[0].end, 1.5)
        XCTAssertEqual(mid.segments[0].key, "a")
        XCTAssertEqual(mid.segments[1].key, "b")
        XCTAssertFalse(mid.isFinished)

        let end = transition.sample(at: 11.2)
        XCTAssertEqual(end.segments, [range("a", 0, 1.5), range("b", 1.5, 2)])
        XCTAssertTrue(end.isFinished)
        XCTAssertTrue(transition.isFinished(at: 11))
    }

    func testNewGenresGrowFromZeroAndRemovedGenresCollapse() {
        let transition = MetalDonutTransition(
            fromSegments: [range("old", 0, 1), range("keep", 1, 2)],
            toSegments: [range("keep", 0, 1.5), range("new", 1.5, 2)],
            startTime: 0,
            duration: 1
        )
        XCTAssertEqual(transition.keys, ["keep", "new", "old"])
        let start = transition.sample(at: 0)
        let newStart = try! XCTUnwrap(start.segments.first { $0.key == "new" })
        XCTAssertEqual(newStart.start, newStart.end)
        XCTAssertEqual(newStart.start, 1.5, accuracy: 0.0001)

        let mid = transition.sample(at: 0.5)
        let newMid = try! XCTUnwrap(mid.segments.first { $0.key == "new" })
        XCTAssertGreaterThan(newMid.end - newMid.start, 0)
        XCTAssertLessThan(newMid.end - newMid.start, 0.5)
        let oldMid = try! XCTUnwrap(mid.segments.first { $0.key == "old" })
        XCTAssertGreaterThan(oldMid.end - oldMid.start, 0)
        XCTAssertLessThan(oldMid.end - oldMid.start, 1)

        let end = transition.sample(at: 1)
        let oldEnd = try! XCTUnwrap(end.segments.first { $0.key == "old" })
        XCTAssertEqual(oldEnd.start, oldEnd.end, accuracy: 0.0001)
        XCTAssertEqual(end.segments.filter { $0.end - $0.start > 0.0001 }, [range("keep", 0, 1.5), range("new", 1.5, 2)])
    }

    func testSegmentKeyPrefersTopmostOverlappingInterpolatedSegment() {
        // Keys reorder across segments, so their interpolated spans overlap mid-transition.
        let transition = MetalDonutTransition(
            fromSegments: [range("a", 0, 1), range("b", 1, 2)],
            toSegments: [range("b", 0, 1), range("a", 1, 2)],
            startTime: 0,
            duration: 1
        )
        let mid = transition.sample(at: 0.5)
        XCTAssertEqual(mid.segments.map(\.key), ["b", "a"])
        // At elapsed 0.5 the eased progress overlaps b (0.125...1.125) and a (0.875...1.875).
        // The shader composites later indices on top, so the topmost segment wins.
        XCTAssertEqual(transition.segmentKey(atAngle: 1.0, at: 0.5), "a")
        XCTAssertEqual(transition.segmentKey(atAngle: 0.5, at: 0.5), "b")
        XCTAssertEqual(transition.segmentKey(atAngle: 1.5, at: 0.5), "a")
    }

    func testInterruptedTransitionStartsAtPresentedStateWithoutJump() {
        let first = MetalDonutTransition(
            fromSegments: [range("a", 0, 1), range("b", 1, 2)],
            toSegments: [range("a", 0, 0.5), range("b", 0.5, 2)],
            startTime: 0
        )
        let interruptionTime = 0.12
        let presented = first.sample(at: interruptionTime)
        let second = MetalDonutTransition(
            fromSegments: presented.segments,
            toSegments: [range("a", 0, 1.25), range("b", 1.25, 2)],
            startTime: interruptionTime
        )
        XCTAssertEqual(second.sample(at: interruptionTime).segments, presented.segments)
        let end = second.sample(at: interruptionTime + second.duration)
        XCTAssertEqual(end.segments, [range("a", 0, 1.25), range("b", 1.25, 2)])
    }

    @MainActor
    private func makeChart() -> MetalDonutChartView {
        _ = NSApplication.shared
        let chart = MetalDonutChartView(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        chart.animationsEnabledForTesting = true
        return chart
    }

    @MainActor
    private func apply(_ chart: MetalDonutChartView, _ genres: [GenreStat]) {
        chart.update(genres: genres, totalMilliseconds: genres.reduce(Int64(0)) { $0 + $1.milliseconds })
    }

    @MainActor
    func testViewFirstUpdateIsImmediateAndLaterUpdatesAnimateToExactEndpoint() {
        let chart = makeChart()
        apply(chart, [genre("metal", "Metal", 60_000), genre("rock", "Rock", 120_000)])
        XCTAssertNil(chart.activeTransition)
        XCTAssertFalse(chart.isTransitionLinkActive)
        XCTAssertEqual(chart.displayedSegmentRanges(at: 0).map(\.key), ["metal", "rock"])
        XCTAssertEqual(chart.displayedSegmentRanges(at: 0)[0].end, Float.pi * 2 / 3, accuracy: 0.0001)

        apply(chart, [genre("metal", "Metal", 300_000), genre("rock", "Rock", 0)])
        XCTAssertNotNil(chart.activeTransition)
        XCTAssertTrue(chart.isTransitionLinkActive)
        let start = try! XCTUnwrap(chart.activeTransition?.startTime)
        let mid = chart.displayedSegmentRanges(at: start + 0.1)
        XCTAssertEqual(mid.map(\.key), ["metal", "rock"])
        XCTAssertGreaterThan(mid[0].end, Float.pi * 2 / 3)
        XCTAssertLessThan(mid[0].end, Float.pi * 2)
        XCTAssertGreaterThan(mid[1].end - mid[1].start, 0)

        chart.advanceTransition(to: start + 1)
        XCTAssertNil(chart.activeTransition)
        XCTAssertFalse(chart.isTransitionLinkActive)
        let end = chart.displayedSegmentRanges(at: start + 1)
        XCTAssertEqual(end.map(\.key), ["metal", "rock"])
        XCTAssertEqual(end[0].end, Float.pi * 2, accuracy: 0.0001)
        XCTAssertEqual(end[1].end - end[1].start, 0, accuracy: 0.0001)

        chart.advanceTransition(to: start + 2)
        XCTAssertFalse(chart.isTransitionLinkActive)
    }

    @MainActor
    func testReduceMotionSettlesImmediatelyAndNeverDrivesFrames() {
        let chart = makeChart()
        apply(chart, [genre("metal", "Metal", 60_000)])
        chart.reduceMotionProvider = { true }
        apply(chart, [genre("metal", "Metal", 240_000)])
        XCTAssertNil(chart.activeTransition)
        XCTAssertFalse(chart.isTransitionLinkActive)
        XCTAssertEqual(chart.displayedSegmentRanges(at: 0)[0].start, 0)
        XCTAssertEqual(chart.displayedSegmentRanges(at: 0)[0].end, Float.pi * 2, accuracy: 0.0001)
    }

    @MainActor
    func testRapidUpdatesRetargetFromPresentedValuesAndPreserveHover() {
        let chart = makeChart()
        apply(chart, [genre("metal", "Metal", 60_000), genre("rock", "Rock", 60_000)])
        apply(chart, [genre("metal", "Metal", 180_000), genre("rock", "Rock", 90_000)])
        let first = try! XCTUnwrap(chart.activeTransition)
        XCTAssertEqual(first.keys, ["metal", "rock"])
        let firstTarget = first.toSegments
        XCTAssertEqual(firstTarget[0].end, Float.pi * 4 / 3, accuracy: 0.0001)

        chart.setHoveredGenre("rock")
        XCTAssertEqual(chart.hoveredGenreKey, "rock")

        apply(chart, [genre("metal", "Metal", 30_000), genre("rock", "Rock", 240_000)])
        let second = try! XCTUnwrap(chart.activeTransition)
        XCTAssertEqual(second.keys, ["metal", "rock"])
        XCTAssertGreaterThan(second.fromSegments[0].end, Float.pi * 2 / 3)
        XCTAssertLessThanOrEqual(second.fromSegments[0].end, Float.pi * 4 / 3)
        XCTAssertEqual(chart.hoveredGenreKey, "rock")

        let secondStart = second.startTime
        XCTAssertEqual(chart.displayedSegmentRanges(at: secondStart), second.fromSegments)
        let settled = chart.displayedSegmentRanges(at: secondStart + second.duration)
        XCTAssertEqual(settled[0].end, Float.pi * 2 / 9, accuracy: 0.0001)
        XCTAssertEqual(settled[1].end, Float.pi * 2, accuracy: 0.0001)

        chart.advanceTransition(to: secondStart + 1)
        XCTAssertNil(chart.activeTransition)
        XCTAssertFalse(chart.isTransitionLinkActive)
        XCTAssertEqual(chart.hoveredGenreKey, "rock")
    }

    @MainActor
    func testArtistSwitchClearsHoverForRemovedGenreAndUnchangedUpdateIsIdle() {
        let chart = makeChart()
        apply(chart, [genre("metal", "Metal", 60_000), genre("jazz", "Jazz", 60_000)])
        chart.setHoveredGenre("jazz")
        XCTAssertEqual(chart.hoveredGenreKey, "jazz")
        apply(chart, [genre("metal", "Metal", 60_000), genre("jazz", "Jazz", 60_000)])
        XCTAssertNil(chart.activeTransition)
        XCTAssertFalse(chart.isTransitionLinkActive)

        apply(chart, [genre("metal", "Metal", 120_000), genre("rock", "Rock", 60_000)])
        XCTAssertEqual(chart.hoveredGenreKey, nil)
        let active = try! XCTUnwrap(chart.activeTransition)
        XCTAssertEqual(active.keys, ["metal", "rock", "jazz"])
        let removed = try! XCTUnwrap(active.toSegments.first { $0.key == "jazz" })
        XCTAssertEqual(removed.start, removed.end, accuracy: 0.0001)

        chart.advanceTransition(to: active.startTime + 1)
        XCTAssertNil(chart.activeTransition)
        XCTAssertFalse(chart.isTransitionLinkActive)
        let settled = chart.displayedSegmentRanges(at: active.startTime + 1)
            .filter { $0.end - $0.start > 0.0001 }
        XCTAssertEqual(settled.map(\.key), ["metal", "rock"])
    }
}
