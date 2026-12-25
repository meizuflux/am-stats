import AppKit
import XCTest
@testable import ListeningHistory

final class PeriodTests: XCTestCase {
    func testYearOffsetsAndArtistSelection() throws {
        let rows = [
            DashboardRow(date: "2023-01-01", artist: "A", genre: "Pop", milliseconds: 1000),
            DashboardRow(date: "2023-12-31", artist: "B", genre: "Rock", milliseconds: 3000),
            DashboardRow(date: "2025-01-01", artist: "A", genre: "Pop", milliseconds: 7000)
        ]
        let store = DashboardStore(rawRows: rows, endDate: try XCTUnwrap(CivilDate.parseISO("2025-01-01")))
        let years = ListeningPeriod.years(in: store)
        XCTAssertEqual(years.map(\.title), ["2023", "2025"])
        store.selectPeriod(years[0])
        XCTAssertEqual(store.snapshot.totalMilliseconds, 4000)
        XCTAssertEqual(store.snapshot.chartBuckets.first?.isoStart, "2023-01-01")
        XCTAssertEqual(store.snapshot.chartBuckets.last?.isoEnd, "2023-12-31")
        XCTAssertEqual(store.snapshot.dailySeries.last?.milliseconds, 3000)
        XCTAssertTrue(store.toggleArtist(named: "B"))
        XCTAssertEqual(store.snapshot.totalMilliseconds, 3000)
        store.selectPeriod(years[1])
        XCTAssertNil(store.selectedArtistIndex)
        XCTAssertEqual(store.snapshot.totalMilliseconds, 7000)
        XCTAssertTrue(store.setRange(.allTime))
        XCTAssertEqual(store.snapshot.totalMilliseconds, 11000)
        XCTAssertNil(store.period)
    }

    func testEmptyMonthPreservesArtistContextAndBackToYear() throws {
        let rows = [
            DashboardRow(date: "2024-01-10", artist: "A", genre: "Pop", milliseconds: 1000),
            DashboardRow(date: "2024-03-10", artist: "B", genre: "Rock", milliseconds: 2000)
        ]
        let store = DashboardStore(rawRows: rows, endDate: try XCTUnwrap(CivilDate.parseISO("2024-03-15")))
        let year = try XCTUnwrap(ListeningPeriod.year(2024, in: store))
        store.selectPeriod(year)
        XCTAssertTrue(store.toggleArtist(named: "A"))
        XCTAssertEqual(store.snapshot.totalMilliseconds, 1000)

        let feb = try XCTUnwrap(ListeningPeriod.month(year: 2024, month: 2, in: store))
        store.selectPeriod(feb)
        XCTAssertEqual(store.selectedArtistIndex, store.artistNames.firstIndex(of: "A"))
        XCTAssertEqual(store.snapshot.selectedArtist, "A")
        XCTAssertEqual(store.snapshot.totalMilliseconds, 0)

        store.selectPeriod(year)
        XCTAssertEqual(store.snapshot.selectedArtist, "A")
        XCTAssertEqual(store.snapshot.totalMilliseconds, 1000)
    }

    @MainActor
    func testEraNavigation() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/synthetic_snapshot.json")
        let file = dir.appendingPathComponent("dashboard.json")
        try FileManager.default.copyItem(at: fixture, to: file)
        let store = DashboardStore.load(path: file.path)
        XCTAssertTrue(ListeningPeriod.eras(in: store).isEmpty)
        let report = """
        {"validation":{"actual_recorded_ms":7409000},"primary":{"eras_compact":[
        {"block_start_monday":"2023-12-11","start_monday":"2023-12-11","end_sunday":"2024-01-28","confidence":"low","supported_weeks":7},
        {"block_start_monday":"2023-12-11","start_monday":"2024-01-29","end_sunday":"2024-03-17","confidence":"medium","supported_weeks":7}]}}
        """
        try report.write(to: dir.appendingPathComponent("eras.json"), atomically: true, encoding: .utf8)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 900, height: 680))
        let content = try XCTUnwrap(window.contentView)
        let nav = try XCTUnwrap(content.subviews.compactMap { $0 as? HistoryNavigation }.first)
        nav.select(.eras)
        content.layoutSubtreeIfNeeded()
        let erasReady = await InsightTestSupport.waitUntil { controller.erasView != nil }
        XCTAssertTrue(erasReady, "Eras did not become ready before timeout")
        content.layoutSubtreeIfNeeded()
        let erasView = try XCTUnwrap(controller.erasView)
        XCTAssertEqual(erasView.report.eras.count, 2)
        XCTAssertEqual(erasView.selectedIndex, 1)
        XCTAssertEqual(store.period?.title, "Era 2")
        XCTAssertEqual(store.snapshot.endDateISO, "2024-03-15")
        erasView.selectEra(at: 0, animated: false, notify: true)
        XCTAssertEqual(store.snapshot.endDateISO, "2024-01-28")
        nav.select(.years)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(store.period?.title, "2024")
        let artist = try XCTUnwrap(store.snapshot.rankedArtists.first)
        nav.artist.stringValue = artist.name
        XCTAssertTrue(nav.artist.sendAction(nav.artist.action, to: nav.artist.target))
        XCTAssertEqual(store.selectedArtistIndex, artist.index)
        controller.clearArtistFilter()
        controller.setRange(.days7)
        XCTAssertTrue(nav.previews.isHidden)
        XCTAssertEqual(nav.currentSection, .overview)
    }

    @MainActor
    func testEraBackRestoresOverviewContextAndClearsEra() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/synthetic_snapshot.json")
        let file = dir.appendingPathComponent("dashboard.json")
        try FileManager.default.copyItem(at: fixture, to: file)
        let store = DashboardStore.load(path: file.path)
        let total = store.computeTotalMilliseconds(for: .allTime)
        let report = """
        {"validation":{"actual_recorded_ms":\(total)},"primary":{"eras_compact":[
        {"block_start_monday":"2023-12-11","start_monday":"2023-12-11","end_sunday":"2024-01-28","confidence":"low","supported_weeks":7},
        {"block_start_monday":"2023-12-11","start_monday":"2024-01-29","end_sunday":"2024-03-17","confidence":"medium","supported_weeks":7}]}}
        """
        try report.write(to: dir.appendingPathComponent("eras.json"), atomically: true, encoding: .utf8)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 900, height: 680))
        let content = try XCTUnwrap(window.contentView)
        controller.setCustomRange(days: 14)
        let artist = try XCTUnwrap(store.snapshot.rankedArtists.first)
        controller.toggleArtist(index: artist.index)
        controller.navigation.select(.eras)
        content.layoutSubtreeIfNeeded()
        let erasReady = await InsightTestSupport.waitUntil { controller.erasView != nil }
        XCTAssertTrue(erasReady, "Eras did not become ready before timeout")
        content.layoutSubtreeIfNeeded()
        let erasView = try XCTUnwrap(controller.erasView)
        erasView.selectEra(at: 0, animated: false, notify: true)
        XCTAssertEqual(controller.currentSection, .eras)
        XCTAssertEqual(store.period?.title, "Era 1")
        XCTAssertNil(store.selectedArtistIndex)

        let escape = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        )!
        window.keyDown(with: escape)
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertNil(store.period)
        XCTAssertEqual(store.selectedRange, .custom)
        XCTAssertEqual(store.customDayCount, 14)
        XCTAssertEqual(store.selectedArtistIndex, artist.index)
    }
}
