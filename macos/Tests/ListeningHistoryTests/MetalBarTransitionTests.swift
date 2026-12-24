import AppKit
import XCTest
@testable import ListeningHistory

final class MetalBarTransitionTests: XCTestCase {
    private func bucket(_ key: String, _ milliseconds: Int64) -> ChartBucket {
        ChartBucket(
            key: key,
            isoStart: key,
            isoEnd: key,
            shortLabel: key,
            weekdayLabel: key,
            tooltipLabel: key,
            milliseconds: milliseconds,
            minutes: Int(milliseconds / 60_000),
            topArtist: "Synthetic",
            topArtistMilliseconds: milliseconds,
            topArtistMinutes: Int(milliseconds / 60_000),
            artistCount: milliseconds > 0 ? 1 : 0,
            hasUnknownArtist: false
        )
    }

    func testSampleEndpointsAndMonotonicMidpoint() {
        let transition = MetalBarTransition(
            keys: ["a", "b"],
            fromMilliseconds: [100, 0],
            toMilliseconds: [300, 200],
            fromAverageMilliseconds: 50,
            toAverageMilliseconds: 150,
            startTime: 10,
            duration: 1,
            staggerFraction: 0.2
        )
        let start = transition.sample(at: 10)
        XCTAssertEqual(start.milliseconds, [100, 0])
        XCTAssertEqual(start.averageMilliseconds, 50)
        XCTAssertFalse(start.isFinished)

        let mid = transition.sample(at: 10.5)
        XCTAssertGreaterThan(mid.milliseconds[0], 100)
        XCTAssertLessThan(mid.milliseconds[0], 300)
        XCTAssertGreaterThan(mid.milliseconds[1], 0)
        XCTAssertLessThan(mid.milliseconds[1], 200)
        XCTAssertGreaterThan(mid.averageMilliseconds, 50)
        XCTAssertLessThan(mid.averageMilliseconds, 150)
        XCTAssertFalse(mid.isFinished)

        let end = transition.sample(at: 11.2)
        XCTAssertEqual(end.milliseconds, [300, 200])
        XCTAssertEqual(end.averageMilliseconds, 150)
        XCTAssertTrue(end.isFinished)
        XCTAssertTrue(transition.isFinished(at: 11))
    }

    func testNewKeysEnterFromZeroAndRemovedKeysDisappear() {
        let transition = MetalBarTransition(
            keys: ["b", "c"],
            fromMilliseconds: [40, 0],
            toMilliseconds: [120, 0],
            fromAverageMilliseconds: 0,
            toAverageMilliseconds: 0,
            startTime: 0,
            duration: 1,
            staggerFraction: 0
        )
        let mid = transition.sample(at: 0.5)
        XCTAssertEqual(mid.milliseconds[0], 110, accuracy: 0.0001)
        XCTAssertEqual(mid.milliseconds[1], 0)
        let end = transition.sample(at: 1)
        XCTAssertEqual(end.milliseconds, [120, 0])
        XCTAssertEqual(end.milliseconds[1], 0)
    }

    func testInterruptedTransitionStartsAtPresentedStateWithoutJump() {
        let first = MetalBarTransition(
            keys: ["a", "b"],
            fromMilliseconds: [100, 400],
            toMilliseconds: [300, 100],
            fromAverageMilliseconds: 40,
            toAverageMilliseconds: 80,
            startTime: 0
        )
        let interruptionTime = 0.12
        let presented = first.sample(at: interruptionTime)
        let second = MetalBarTransition(
            keys: ["a", "b"],
            fromMilliseconds: presented.milliseconds,
            toMilliseconds: [50, 500],
            fromAverageMilliseconds: presented.averageMilliseconds,
            toAverageMilliseconds: 120,
            startTime: interruptionTime
        )
        let resumed = second.sample(at: interruptionTime)
        XCTAssertEqual(resumed.milliseconds, presented.milliseconds)
        XCTAssertEqual(resumed.averageMilliseconds, presented.averageMilliseconds)
        let end = second.sample(at: interruptionTime + second.duration)
        XCTAssertEqual(end.milliseconds, [50, 500])
        XCTAssertEqual(end.averageMilliseconds, 120)
    }

    @MainActor
    private func makeChart() -> MetalBarChartView {
        _ = NSApplication.shared
        let chart = MetalBarChartView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        chart.animationsEnabledForTesting = true
        return chart
    }

    @MainActor
    private func apply(_ chart: MetalBarChartView, _ series: [ChartBucket], average: Double, bound: Double = 100) {
        chart.update(
            series: series,
            range: .days30,
            granularity: .day,
            selectedArtist: nil,
            dailyAverage: average,
            yAxisUpperBound: bound
        )
    }

    @MainActor
    func testViewFirstUpdateIsImmediateAndLaterUpdatesAnimateToExactEndpoint() {
        let chart = makeChart()
        let initial = [bucket("a", 60_000), bucket("b", 120_000)]
        apply(chart, initial, average: 1)
        XCTAssertNil(chart.activeTransition)
        XCTAssertFalse(chart.isTransitionLinkActive)
        XCTAssertEqual(chart.displayedBarMilliseconds(at: 0).map(Int64.init), [60_000, 120_000])

        let next = [bucket("a", 300_000), bucket("b", 0)]
        apply(chart, next, average: 2)
        XCTAssertNotNil(chart.activeTransition)
        XCTAssertTrue(chart.isTransitionLinkActive)
        let start = try! XCTUnwrap(chart.activeTransition?.startTime)
        let mid = chart.displayedBarMilliseconds(at: start + 0.1)
        XCTAssertGreaterThan(mid[0], 60_000)
        XCTAssertLessThan(mid[0], 300_000)
        XCTAssertGreaterThan(mid[1], 0)
        XCTAssertLessThan(mid[1], 120_000)

        chart.advanceTransition(to: start + 1)
        XCTAssertNil(chart.activeTransition)
        XCTAssertFalse(chart.isTransitionLinkActive)
        XCTAssertEqual(chart.displayedBarMilliseconds(at: start + 1), [300_000, 0])
        XCTAssertEqual(chart.displayedAverageMilliseconds(at: start + 1), 120_000)
    }

    @MainActor
    func testReduceMotionSettlesImmediatelyAndNeverDrivesFrames() {
        let chart = makeChart()
        apply(chart, [bucket("a", 60_000)], average: 1)
        chart.reduceMotionProvider = { true }
        apply(chart, [bucket("a", 240_000)], average: 4)
        XCTAssertNil(chart.activeTransition)
        XCTAssertFalse(chart.isTransitionLinkActive)
        XCTAssertEqual(chart.displayedBarMilliseconds(at: 0), [240_000])
        XCTAssertEqual(chart.displayedAverageMilliseconds(at: 0), 240_000)
    }

    @MainActor
    func testRapidUpdatesRetargetFromPresentedValuesAndPreserveHover() {
        let chart = makeChart()
        apply(chart, [bucket("a", 60_000), bucket("b", 60_000)], average: 1)
        apply(chart, [bucket("a", 180_000), bucket("b", 180_000)], average: 3)
        let first = try! XCTUnwrap(chart.activeTransition)
        chart.advanceTransition(to: first.startTime + 0.12)
        chart.setHoveredIndex(1)
        XCTAssertEqual(chart.hoveredIndex, 1)

        apply(chart, [bucket("a", 30_000), bucket("b", 240_000)], average: 4)
        let second = try! XCTUnwrap(chart.activeTransition)
        XCTAssertEqual(second.fromMilliseconds.count, 2)
        XCTAssertGreaterThan(second.fromMilliseconds[0], 60_000)
        XCTAssertLessThan(second.fromMilliseconds[0], 180_000)
        XCTAssertEqual(chart.hoveredIndex, nil)

        chart.setHoveredIndex(0)
        XCTAssertEqual(chart.hoveredIndex, 0)
        chart.advanceTransition(to: second.startTime + 1)
        XCTAssertNil(chart.activeTransition)
        XCTAssertFalse(chart.isTransitionLinkActive)
        XCTAssertEqual(chart.displayedBarMilliseconds(at: 0), [30_000, 240_000])
    }

    @MainActor
    func testRapidPeriodSwitchingRetargetsWithoutAccumulatingFramesOrLosingEndpoint() {
        let chart = makeChart()
        let windows: [[ChartBucket]] = [
            (0..<7).map { bucket("d\($0)", Int64(60_000 * ($0 + 1))) },
            (0..<30).map { bucket("d\($0)", Int64(30_000 * ($0 + 1))) },
            (0..<90).map { bucket("d\($0)", Int64(10_000 * ($0 + 1))) }
        ]
        apply(chart, windows[0], average: 1)
        for index in 0..<45 {
            apply(chart, windows[(index + 1) % windows.count], average: Double(index + 2))
            XCTAssertEqual(chart.isTransitionLinkActive, true)
        }
        let final = windows[45 % windows.count]
        apply(chart, final, average: 7)
        let active = try! XCTUnwrap(chart.activeTransition)
        XCTAssertEqual(active.toMilliseconds, final.map { Double($0.milliseconds) })
        chart.advanceTransition(to: active.startTime + 1)
        XCTAssertNil(chart.activeTransition)
        XCTAssertFalse(chart.isTransitionLinkActive)
        XCTAssertEqual(chart.displayedBarMilliseconds(at: 0), final.map { Double($0.milliseconds) })
        XCTAssertEqual(chart.displayedAverageMilliseconds(at: 0), 420_000)
    }
}
