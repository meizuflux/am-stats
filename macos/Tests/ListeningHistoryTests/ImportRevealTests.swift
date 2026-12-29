import AppKit
import Metal
import XCTest
@testable import ListeningHistory

final class ImportRevealTests: XCTestCase {
    @MainActor
    func testReadyWindowGrowsToDashboardWithoutResizingCharts() async throws {
        _ = NSApplication.shared
        let suite = "ImportRevealTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DashboardStore.load(path: InsightTestSupport.dashboardFixtureURL.path)
        let sessions = SessionStateStore(defaults: defaults)
        sessions.save(SessionState(windowFrame: .init(x: 60, y: 60, width: 980, height: 720)))
        let controller = DashboardWindowController(store: store, sessionStore: sessions, afterImport: true)
        let dashboard = try XCTUnwrap(controller.window)
        let frame = dashboard.frame
        let screen = try XCTUnwrap(dashboard.screen)
        XCTAssertEqual(frame.size, SessionFrameClamp.resolve(saved: nil, visibleFrames: [screen.visibleFrame]).size)
        let ready = NSWindow(contentRect: frame.insetBy(dx: 80, dy: 60),
                             styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        ready.isReleasedWhenClosed = false
        ready.backgroundColor = Theme.canvas
        let view = ImportView(frame: .zero)
        view.apply(.succeeded(dataDir: "fixture"))
        ready.contentView = view
        defer { ready.close(); dashboard.close() }
        controller.reduceMotionOverride = false
        ready.orderFront(nil)
        controller.showDashboard(replacing: ready)
        XCTAssertTrue(dashboard.isVisible)
        XCTAssertEqual(dashboard.frame, frame)
        XCTAssertTrue(ready.ignoresMouseEvents)
        let initialWidth = ready.frame.width
        var sawExpansion = false
        for _ in 0..<60 where ready.isVisible {
            try await Task.sleep(for: .milliseconds(40))
            if ready.frame.width > initialWidth, ready.frame.width < frame.width {
                sawExpansion = true
                XCTAssertEqual(dashboard.alphaValue, 0)
            }
            XCTAssertEqual(dashboard.frame, frame)
        }
        XCTAssertTrue(sawExpansion)
        XCTAssertFalse(ready.isVisible)
        XCTAssertEqual(ready.frame, frame)
        XCTAssertEqual(dashboard.alphaValue, 1)
        XCTAssertFalse(dashboard.ignoresMouseEvents)
        XCTAssertEqual(dashboard.frame, frame)
    }

    @MainActor
    func testFreshImportStartsInLatestYearAndSwitchesScopes() throws {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DashboardStore.load(path: dir.appendingPathComponent(ListeningDatabaseLocation.fileName).path)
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
