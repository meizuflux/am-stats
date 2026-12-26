import AppKit
import Metal
import XCTest
@testable import ListeningHistory

@MainActor
final class MetalChartViewBehaviorTests: XCTestCase {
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

    func testBarHiddenChartDefersRedrawUntilUnhidden() {
        let chart = MetalBarChartView(frame: .zero)
        let window = InsightTestSupport.borderlessHost(chart, size: NSSize(width: 400, height: 200))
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

    func testSameSizeLayoutAndUnchangedUpdateDoNotRequestExtraDraws() {
        let chart = MetalBarChartView(frame: .zero)
        let window = InsightTestSupport.borderlessHost(chart, size: NSSize(width: 400, height: 200))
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

    func testHidingDuringTransitionSettlesToExactDestinationWithoutLink() {
        let chart = MetalBarChartView(frame: .zero)
        let window = InsightTestSupport.borderlessHost(chart, size: NSSize(width: 400, height: 200))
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

    func testReduceMotionMidTransitionSettlesAndNeverRequestsIdleAdvance() {
        let chart = MetalBarChartView(frame: .zero)
        let window = InsightTestSupport.borderlessHost(chart, size: NSSize(width: 400, height: 200))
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

    func testBarHoverHitTestingMatchesBucketGeometryAfterResize() {
        XCTAssertEqual(MetalBarChartView.bucketIndex(atX: 142, minX: 42, width: 346, count: 90), 26)
        XCTAssertNil(MetalBarChartView.bucketIndex(atX: 41.9, minX: 42, width: 346, count: 90))
        XCTAssertNil(MetalBarChartView.bucketIndex(atX: 388.1, minX: 42, width: 346, count: 90))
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

    func testBarChartExposesSelectedAndTotalSummaryAndTracksKeyboardSelection() throws {
        _ = NSApplication.shared
        let bar = MetalBarChartView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        bar.animationsEnabledForTesting = false
        bar.update(series: [bucket("a", 60_000), bucket("b", 120_000)],
                   range: .days30, granularity: .day, selectedArtist: nil, dailyAverage: 2, yAxisUpperBound: 100)
        XCTAssertTrue(bar.isAccessibilityElement())
        XCTAssertEqual(bar.accessibilityRole(), .group)
        XCTAssertEqual(bar.accessibilityLabel(), "Listening chart")
        let initial = try XCTUnwrap(bar.accessibilityValue() as? String)
        XCTAssertTrue(initial.contains("2 days"))
        XCTAssertTrue(initial.contains("total"))

        bar.setSelectedIndex(1, notify: false)
        let selected = try XCTUnwrap(bar.accessibilityValue() as? String)
        XCTAssertTrue(selected.contains("Selected Synthetic b"))
        XCTAssertTrue(selected.contains("2m"))

        bar.keyDown(with: keyEvent(keyCode: 123)) // Left arrow
        XCTAssertEqual(bar.selectedIndex, 0)
        let afterKey = try XCTUnwrap(bar.accessibilityValue() as? String)
        XCTAssertTrue(afterKey.contains("Selected Synthetic a"))
        XCTAssertTrue(afterKey.contains("1m"))

        bar.keyDown(with: keyEvent(keyCode: 53)) // Escape
        XCTAssertNil(bar.selectedIndex)
        let cleared = try XCTUnwrap(bar.accessibilityValue() as? String)
        XCTAssertFalse(cleared.contains("Selected"))
    }

}
