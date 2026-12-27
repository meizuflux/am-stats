import AppKit
import Metal
import XCTest
@testable import ListeningHistory

final class ImportRevealTests: XCTestCase {
    @MainActor
    func testReadyWindowRetiresAfterDashboardOpensAtRestoredSize() async throws {
        _ = NSApplication.shared
        let ready = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 720),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        ready.isReleasedWhenClosed = false
        let store = DashboardStore.load(path: InsightTestSupport.dashboardFixtureURL.path)
        let controller = DashboardWindowController(store: store, afterImport: true)
        let dashboard = try XCTUnwrap(controller.window)
        defer { ready.close(); dashboard.close() }
        controller.reduceMotionOverride = false
        ready.orderFront(nil)
        let frame = dashboard.frame
        controller.showDashboard(replacing: ready)
        XCTAssertTrue(dashboard.isVisible)
        XCTAssertEqual(dashboard.frame, frame)
        XCTAssertTrue(ready.ignoresMouseEvents)
        for _ in 0..<60 where ready.isVisible {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertFalse(ready.isVisible)
        XCTAssertEqual(dashboard.alphaValue, 1)
        XCTAssertEqual(dashboard.frame, frame)
    }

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
        let dateButton = controller.homeHeaderView.dateButton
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
    }

}
