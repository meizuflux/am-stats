import AppKit
import Metal
import XCTest
@testable import ListeningHistory

final class ImportRevealTests: XCTestCase {
    @MainActor
    func testFreshImportStartsInLatestYearAndSwitchesScopes() throws {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        let latest = try XCTUnwrap(ListeningPeriod.years(in: store).last)
        let controller = DashboardWindowController(store: store, afterImport: true)
        defer { controller.window?.close() }
        XCTAssertEqual(store.period, latest)
        let dateButton = try XCTUnwrap(controller.unifiedTopBar?.dateButton)
        XCTAssertFalse(dateButton.isHidden)
        XCTAssertEqual(dateButton.item(at: 0)?.title, latest.title)
        controller.chooseDateRange(try XCTUnwrap(dateButton.item(at: 1)))
        XCTAssertEqual(dateButton.item(at: 0)?.title, "All Time")
        XCTAssertNil(store.period)
        XCTAssertEqual(store.selectedRange, .allTime)
        controller.chooseHomeYear(try XCTUnwrap(dateButton.menu?.item(withTag: latest.startYear)))
        XCTAssertEqual(store.period, latest)
        controller.navigation.select(.years)
        controller.navigation.select(.overview)
        XCTAssertEqual(store.period, latest)
        let chart = MetalBarChartView(frame: NSRect(x: 0, y: 0, width: 640, height: 220))
        chart.update(
            series: store.snapshot.chartBuckets,
            range: store.snapshot.range,
            granularity: store.snapshot.chartGranularity,
            selectedArtist: nil,
            dailyAverage: store.snapshot.chartAverageMinutes,
            yAxisUpperBound: store.snapshot.yAxisUpperBound
        )
        chart.animationsEnabledForTesting = true
        chart.reduceMotionProvider = { false }
        chart.revealImportedSeries()
        XCTAssertTrue(chart.hasActiveTransition)
        chart.reduceMotionProvider = { true }
        chart.revealImportedSeries()
        XCTAssertFalse(chart.hasActiveTransition)
    }

    @MainActor
    func testImportPipelineAndOffscreenPause() throws {
        let flow = ImportFlowView(frame: NSRect(x: 0, y: 0, width: 720, height: 145))
        flow.setProgress(step: 2, total: 5, running: true)
        XCTAssertFalse(flow.isAnimating)
        flow.setProgress(step: 2, total: 5, running: false)
        XCTAssertFalse(flow.isAnimating)
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        XCTAssertNotNil(MetalChartEngine.shared?.importPipeline)
    }
}
