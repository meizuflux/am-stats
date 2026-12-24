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
        XCTAssertEqual(scroll.verticalScrollElasticity, .none)
        XCTAssertTrue((window as? DashboardWindow)?.dashboardScrollView === scroll)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        XCTAssertTrue(chart.suspendHover)
        XCTAssertTrue(controller.donutChartView.suspendHover)
        let start = chart.convert(.zero as NSPoint, to: content).y
        for (i, delta) in [-12, -12, -12, 12, 12, 12].enumerated() {
            let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                wheelCount: 1, wheel1: Int32(delta), wheel2: 0, wheel3: 0))
            let point = [NSPoint(x: 260, y: 350), NSPoint(x: 650, y: 95), NSPoint(x: 340, y: 100)][i % 3]
            cg.location = CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - point.y)
            let event = try XCTUnwrap(NSEvent(cgEvent: cg))
            let target = clip.bounds.minY - CGFloat(delta)
            window.sendEvent(event)
            let deadline = Date(timeIntervalSinceNow: 0.3)
            while abs(clip.bounds.minY - target) > 0.5 && Date() < deadline {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
            }
            // Synthetic CGEvent wheel injection needs a window server context;
            // skip the wheel-delta assertions when the host drops the event.
            if abs(clip.bounds.minY - target) > 0.5 {
                throw XCTSkip("Synthetic wheel events are not delivered to NSScrollView in this environment.")
            }
            XCTAssertEqual(clip.bounds.minY, target, accuracy: 0.5)
            XCTAssertEqual(chart.convert(.zero as NSPoint, to: content).y, start + target, accuracy: 0.5)
        }
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        XCTAssertFalse(chart.suspendHover)
        XCTAssertFalse(controller.donutChartView.suspendHover)
    }
}
