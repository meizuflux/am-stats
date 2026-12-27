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
