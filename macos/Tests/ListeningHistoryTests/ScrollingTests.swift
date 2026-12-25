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
        let scroll = try XCTUnwrap((window as? DashboardWindow)?.dashboardScrollView)
        let document = try XCTUnwrap(scroll.documentView)
        let clip = scroll.contentView
        XCTAssertEqual(scroll.horizontalScrollElasticity, .none)
        let chart = controller.homeChartsPair.activityChart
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
        XCTAssertEqual(scroll.verticalScrollElasticity, .none)
        XCTAssertTrue((window as? DashboardWindow)?.dashboardScrollView === scroll)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        XCTAssertTrue(chart.suspendHover)
        XCTAssertTrue(controller.donutChartView.suspendHover)
        let start = chart.convert(.zero as NSPoint, to: content).y
        // Drive the clip view directly instead of injecting host-wheel CGEvent
        // scrolls (which the window server may drop in headless/CI runs).
        for delta in [-12, -12, -12, 12, 12, 12] {
            let target = clip.bounds.minY - CGFloat(delta)
            clip.setBoundsOrigin(NSPoint(x: 0, y: target))
            scroll.reflectScrolledClipView(clip)
            content.needsLayout = true
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(clip.bounds.minY, target, accuracy: 0.5)
            XCTAssertEqual(scroll.documentVisibleRect.minY, target, accuracy: 0.5)
            XCTAssertEqual(scroll.documentVisibleRect.minX, 0, accuracy: 0.5)
            XCTAssertEqual(chart.convert(.zero as NSPoint, to: content).y, start + target, accuracy: 0.5)
        }
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        XCTAssertFalse(chart.suspendHover)
        XCTAssertFalse(controller.donutChartView.suspendHover)
    }
}
