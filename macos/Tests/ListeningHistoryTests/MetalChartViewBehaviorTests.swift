import AppKit
import Metal
import XCTest
@testable import ListeningHistory

@MainActor
final class MetalChartViewBehaviorTests: XCTestCase {
    private func bucket(_ key: String, _ milliseconds: Int64) -> ChartBucket {
        ChartBucket(
            key: key,
            isoStart: key,
            isoEnd: key,
            shortLabel: key,
            weekdayLabel: key,
            tooltipLabel: "Synthetic \(key)",
            milliseconds: milliseconds,
            minutes: Int(milliseconds / 60_000),
            topArtist: "Synthetic",
            topArtistMilliseconds: milliseconds,
            topArtistMinutes: Int(milliseconds / 60_000),
            artistCount: milliseconds > 0 ? 1 : 0,
            hasUnknownArtist: false
        )
    }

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

    private func host(_ view: NSView, size: NSSize) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let container = FlippedView(frame: NSRect(origin: .zero, size: size))
        view.frame = NSRect(origin: .zero, size: size)
        container.addSubview(view)
        window.contentView = container
        window.orderFrontRegardless()
        return window
    }

    private func applyBar(_ chart: MetalBarChartView, _ series: [ChartBucket]) {
        chart.update(
            series: series,
            range: .days30,
            granularity: .day,
            selectedArtist: nil,
            dailyAverage: 2,
            yAxisUpperBound: 100
        )
    }

    private func applyDonut(_ chart: MetalDonutChartView, _ genres: [GenreStat]) {
        chart.update(
            genres: genres,
            totalMilliseconds: genres.reduce(Int64(0)) { $0 + $1.milliseconds }
        )
    }

    func testBarHiddenChartDefersRedrawUntilUnhidden() {
        let chart = MetalBarChartView(frame: .zero)
        let window = host(chart, size: NSSize(width: 400, height: 200))
        chart.isHidden = true
        chart.mtkView.needsDisplay = false
        let requests = chart.redrawRequestCount
        applyBar(chart, [bucket("a", 60_000), bucket("b", 120_000)])
        XCTAssertEqual(chart.redrawRequestCount, requests)
        XCTAssertFalse(chart.mtkView.needsDisplay)
        XCTAssertTrue(chart.hasPendingRedraw)
        chart.isHidden = false
        chart.viewDidUnhide()
        XCTAssertEqual(chart.redrawRequestCount, requests + 1)
        XCTAssertFalse(chart.hasPendingRedraw)
        window.close()
    }

    func testDonutHiddenChartDefersRedrawUntilUnhidden() {
        let chart = MetalDonutChartView(frame: .zero)
        let window = host(chart, size: NSSize(width: 300, height: 300))
        chart.isHidden = true
        chart.mtkView.needsDisplay = false
        let requests = chart.redrawRequestCount
        applyDonut(chart, [genre("metal", "Metal", 60_000), genre("rock", "Rock", 120_000)])
        XCTAssertEqual(chart.redrawRequestCount, requests)
        XCTAssertFalse(chart.mtkView.needsDisplay)
        XCTAssertTrue(chart.hasPendingRedraw)
        chart.isHidden = false
        chart.viewDidUnhide()
        XCTAssertEqual(chart.redrawRequestCount, requests + 1)
        XCTAssertFalse(chart.hasPendingRedraw)
        window.close()
    }

    func testSameSizeLayoutAndUnchangedUpdateDoNotRequestExtraDraws() {
        let chart = MetalBarChartView(frame: .zero)
        let window = host(chart, size: NSSize(width: 400, height: 200))
        let series = [bucket("a", 60_000), bucket("b", 120_000)]
        chart.layout()
        applyBar(chart, series)
        chart.layout()
        chart.redrawNow()
        let requests = chart.redrawRequestCount
        chart.layout()
        XCTAssertEqual(chart.redrawRequestCount, requests)

        applyBar(chart, series)
        XCTAssertEqual(chart.redrawRequestCount, requests)

        chart.frame = NSRect(x: 0, y: 0, width: 480, height: 200)
        chart.layout()
        XCTAssertEqual(chart.redrawRequestCount, requests + 1)
        window.close()
    }

    func testDonutSameSizeLayoutAndUnchangedUpdateDoNotRequestExtraDraws() {
        let chart = MetalDonutChartView(frame: .zero)
        let window = host(chart, size: NSSize(width: 300, height: 300))
        let genres = [genre("metal", "Metal", 60_000), genre("rock", "Rock", 120_000)]
        chart.layout()
        applyDonut(chart, genres)
        chart.layout()
        chart.redrawNow()
        let requests = chart.redrawRequestCount
        chart.layout()
        XCTAssertEqual(chart.redrawRequestCount, requests)

        applyDonut(chart, genres)
        XCTAssertEqual(chart.redrawRequestCount, requests)

        chart.frame = NSRect(x: 0, y: 0, width: 360, height: 360)
        chart.layout()
        XCTAssertEqual(chart.redrawRequestCount, requests + 1)
        window.close()
    }

    func testHidingDuringTransitionSettlesToExactDestinationWithoutLink() {
        let chart = MetalBarChartView(frame: .zero)
        let window = host(chart, size: NSSize(width: 400, height: 200))
        chart.animationsEnabledForTesting = true
        applyBar(chart, [bucket("a", 60_000), bucket("b", 120_000)])
        let final = [bucket("a", 300_000), bucket("b", 0)]
        applyBar(chart, final)
        XCTAssertTrue(chart.isTransitionLinkActive)

        chart.isHidden = true
        XCTAssertNil(chart.activeTransition)
        XCTAssertFalse(chart.isTransitionLinkActive)
        XCTAssertEqual(chart.displayedBarMilliseconds(at: 0), final.map { Double($0.milliseconds) })
        window.close()
    }

    func testHidingDonutDuringTransitionSettlesToExactDestinationWithoutLink() {
        let chart = MetalDonutChartView(frame: .zero)
        let window = host(chart, size: NSSize(width: 300, height: 300))
        chart.animationsEnabledForTesting = true
        applyDonut(chart, [genre("metal", "Metal", 60_000), genre("rock", "Rock", 120_000)])
        applyDonut(chart, [genre("metal", "Metal", 240_000), genre("rock", "Rock", 60_000)])
        XCTAssertTrue(chart.isTransitionLinkActive)

        chart.isHidden = true
        XCTAssertNil(chart.activeTransition)
        XCTAssertFalse(chart.isTransitionLinkActive)
        let settled = chart.displayedSegmentRanges(at: 0).filter { $0.end - $0.start > 0.0001 }
        XCTAssertEqual(settled.map(\.key), ["metal", "rock"])
        XCTAssertEqual(settled[0].end, Float.pi * 2 * 0.8, accuracy: 0.0001)
        window.close()
    }

    func testReduceMotionMidTransitionSettlesAndNeverRequestsIdleAdvance() {
        let chart = MetalBarChartView(frame: .zero)
        let window = host(chart, size: NSSize(width: 400, height: 200))
        chart.animationsEnabledForTesting = true
        applyBar(chart, [bucket("a", 60_000), bucket("b", 120_000)])
        applyBar(chart, [bucket("a", 240_000), bucket("b", 60_000)])
        XCTAssertNotNil(chart.activeTransition)
        chart.reduceMotionProvider = { true }
        chart.advanceTransition(to: CACurrentMediaTime())
        XCTAssertNil(chart.activeTransition)
        XCTAssertFalse(chart.isTransitionLinkActive)
        XCTAssertEqual(chart.displayedBarMilliseconds(at: 0), [240_000, 60_000])

        chart.mtkView.needsDisplay = false
        chart.advanceTransition(to: CACurrentMediaTime() + 1)
        XCTAssertFalse(chart.mtkView.needsDisplay)
        window.close()
    }

    func testReducedMotionProviderHonoredMidDonutTransition() {
        let chart = MetalDonutChartView(frame: .zero)
        let window = host(chart, size: NSSize(width: 300, height: 300))
        chart.animationsEnabledForTesting = true
        applyDonut(chart, [genre("metal", "Metal", 60_000), genre("rock", "Rock", 60_000)])
        applyDonut(chart, [genre("metal", "Metal", 180_000), genre("rock", "Rock", 30_000)])
        XCTAssertNotNil(chart.activeTransition)
        chart.reduceMotionProvider = { true }
        chart.advanceTransition(to: CACurrentMediaTime())
        XCTAssertNil(chart.activeTransition)
        XCTAssertFalse(chart.isTransitionLinkActive)
        XCTAssertEqual(chart.displayedSegmentRanges(at: 0)[0].end, Float.pi * 2 * 0.8571428, accuracy: 0.001)
        window.close()
    }

    func testBarHoverHitTestingMatchesBucketGeometryAfterResize() {
        XCTAssertEqual(MetalBarChartView.bucketIndex(atX: 142, minX: 42, width: 346, count: 90), 26)
        XCTAssertNil(MetalBarChartView.bucketIndex(atX: 41.9, minX: 42, width: 346, count: 90))
        XCTAssertNil(MetalBarChartView.bucketIndex(atX: 388.1, minX: 42, width: 346, count: 90))
    }

    func testDonutTransitionHitTestMatchesSampledDrawOrderAndEndpoints() {
        let range: (String, Float, Float) -> MetalDonutSegmentRange = { key, start, end in
            MetalDonutSegmentRange(key: key, name: key, start: start, end: end)
        }
        let transition = MetalDonutTransition(
            fromSegments: [range("a", 0, 1), range("b", 1, 2), range("old", 2, 3)],
            toSegments: [range("b", 0, 0.7), range("a", 0.7, 2.2), range("new", 2.2, 3)],
            startTime: 0,
            duration: 1
        )
        let times: [TimeInterval] = [-0.1, 0, 0.1, 0.35, 0.7, 1, 2]
        for time in times {
            let segments = transition.sample(at: time).segments
            for step in 0...360 {
                let angle = Float(step) / 360 * Float.pi * 2
                let expected = segments.first {
                    $0.end - $0.start > 0.0001 && angle >= $0.start && angle <= $0.end
                }?.key
                XCTAssertEqual(
                    transition.segmentKey(atAngle: angle, at: time),
                    expected,
                    "time \(time) angle \(angle)"
                )
            }
        }
        XCTAssertEqual(transition.segmentKey(atAngle: 0, at: 1), "b")
        XCTAssertEqual(transition.segmentKey(atAngle: 0.7, at: 1), "b")
        XCTAssertEqual(transition.segmentKey(atAngle: 2.2, at: 1), "a")
        XCTAssertEqual(transition.segmentKey(atAngle: 3, at: 1), "new")
        XCTAssertNil(transition.segmentKey(atAngle: 3.2, at: 1))
    }

    func testBarTransitionEqualArraysSampleWithoutChangingMidpointSemantics() {
        let transition = MetalBarTransition(
            keys: ["a", "b"],
            fromMilliseconds: [120, 0],
            toMilliseconds: [120, 0],
            fromAverageMilliseconds: 40,
            toAverageMilliseconds: 80,
            startTime: 10,
            duration: 1
        )
        let mid = transition.sample(at: 10.5)
        XCTAssertEqual(mid.milliseconds, [120, 0])
        XCTAssertFalse(mid.isFinished)
        XCTAssertGreaterThan(mid.averageMilliseconds, 40)
        XCTAssertLessThan(mid.averageMilliseconds, 80)
        let end = transition.sample(at: 11)
        XCTAssertEqual(end.milliseconds, [120, 0])
        XCTAssertEqual(end.averageMilliseconds, 80)
        XCTAssertTrue(end.isFinished)
    }

    func testBufferRingReusesRetainedSlotsOnlyAfterRelease() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let ring = ChartBufferRing(maxRetained: 3)
        var slots: [Int] = []
        var buffers: [MTLBuffer] = []
        for _ in 0..<3 {
            let acquired = ring.acquire(count: 4, stride: 16, minCapacity: 16, device: device)
            let slot = try XCTUnwrap(acquired.buffer == nil ? nil : acquired.slot)
            slots.append(slot)
            buffers.append(try XCTUnwrap(acquired.buffer))
        }
        XCTAssertEqual(Set(slots).count, 3)

        let overflow = ring.acquire(count: 4, stride: 16, minCapacity: 16, device: device)
        XCTAssertEqual(overflow.slot, -2)
        XCTAssertNotNil(overflow.buffer)

        ring.release(slot: slots[0])
        let reused = ring.acquire(count: 4, stride: 16, minCapacity: 16, device: device)
        XCTAssertEqual(reused.slot, slots[0])
        XCTAssertTrue(reused.buffer === buffers[0])

        ring.release(slot: slots[1])
        ring.release(slot: slots[2])
        ring.release(slot: reused.slot)
        ring.release(slot: -2)

        let larger = ring.acquire(count: 64, stride: 16, minCapacity: 16, device: device)
        XCTAssertGreaterThanOrEqual(larger.slot, 0)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(larger.buffer).length, 64 * 16)
        ring.release(slot: larger.slot)
    }
}
