import AppKit
import XCTest
@testable import ListeningHistory

final class ScrollingTests: XCTestCase {
    @MainActor
    func testDashboardScrollPositionSurvivesLayout() throws {
        _ = NSApplication.shared
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/synthetic_snapshot.json").path
        let controller = DashboardWindowController(store: DashboardStore.load(path: path))
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 920, height: 660))
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(content.subviews.compactMap { $0 as? NSScrollView }.first)
        let document = try XCTUnwrap(scroll.documentView)
        let clip = scroll.contentView
        XCTAssertEqual(scroll.horizontalScrollElasticity, .none)
        let chart = controller.barChartView
        chart.updateTrackingAreas()
        let areas = chart.trackingAreas
        XCTAssertFalse(areas.isEmpty)
        chart.updateTrackingAreas()
        XCTAssertEqual(chart.trackingAreas, areas)
        XCTAssertEqual(scroll.documentVisibleRect.minY, 0, accuracy: 1)
        XCTAssertGreaterThan(document.frame.height - clip.bounds.height, 60)
        for y in [30, 60, 10, 0] {
            document.scroll(NSPoint(x: 0, y: y))
            content.needsLayout = true
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(scroll.documentVisibleRect.minY, CGFloat(y), accuracy: 1)
            XCTAssertEqual(scroll.documentVisibleRect.minX, 0, accuracy: 1)
        }
    }
}
