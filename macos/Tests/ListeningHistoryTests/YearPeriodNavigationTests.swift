import AppKit
import XCTest
@testable import ListeningHistory

final class YearPeriodNavigationTests: XCTestCase {
    @MainActor
    private func makeController(
        sessionStore: SessionStateStore = .shared,
        settings: AppSettings = .shared
    ) throws -> (DashboardWindowController, NSWindow, NSView, URL) {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("year-period-nav-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var rows: [[String: Any]] = []
        for year in 2020...2024 {
            for month in 1...12 {
                let date = CivilDate(year: year, month: month, day: 15)
                if date.isoString > "2024-03-15" { continue }
                rows.append([
                    "date": date.isoString, "artist": "Artist A", "genre": "Pop",
                    "milliseconds": 600_000
                ])
            }
        }
        rows.append([
            "date": "2024-02-15", "artist": "Artist B", "genre": "Rock",
            "milliseconds": 300_000
        ])
        let json: [String: Any] = ["schemaVersion": 1, "endDate": "2024-03-15", "rows": rows]
        try JSONSerialization.data(withJSONObject: json).write(to: dir.appendingPathComponent("dashboard.json"))
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store, sessionStore: sessionStore, settings: settings)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        return (controller, window, content, dir)
    }

    @MainActor
    private func descendants<T: NSView>(of view: NSView, as type: T.Type) -> [T] {
        var result: [T] = []
        if let match = view as? T { result.append(match) }
        for sub in view.subviews { result.append(contentsOf: descendants(of: sub, as: type)) }
        return result
    }

    @MainActor
    private func periodBackButton(in content: NSView) throws -> AccentButton {
        try XCTUnwrap(descendants(of: content, as: AccentButton.self).first { $0.title.hasPrefix("←") })
    }

    @MainActor
    private func escapeEvent(window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        )!
    }

    @MainActor
    func testDayToMonthToYearReturnAndBackButtonShareClearDayOrder() throws {
        let (controller, window, content, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }

        controller.setRange(.allTime)
        XCTAssertEqual(controller.store.snapshot.chartGranularity, .year)
        let yearIdx = try XCTUnwrap(controller.store.snapshot.chartBuckets.firstIndex { $0.key == "2023" })
        controller.barChartView.onSelectBucket?(yearIdx)
        XCTAssertEqual(controller.store.period?.title, "2023")
        let back = try periodBackButton(in: content)
        XCTAssertFalse(back.isHidden)
        XCTAssertEqual(back.title, "← All time")
        XCTAssertEqual(back.accessibilityLabel(), "Back to all time")

        let monthIdx = try XCTUnwrap(controller.store.snapshot.chartBuckets.firstIndex { $0.key == "2023-02" })
        controller.barChartView.onSelectBucket?(monthIdx)
        XCTAssertEqual(controller.store.period?.title, "Feb 2023")
        XCTAssertEqual(back.title, "← 2023")
        XCTAssertEqual(back.accessibilityLabel(), "Back to 2023")
        XCTAssertTrue(controller.selectDay("2023-02-15"))
        XCTAssertFalse(controller.dayDetailView.isHidden)

        let escape = escapeEvent(window: window)
        window.keyDown(with: escape)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertTrue(controller.dayDetailView.isHidden)
        XCTAssertEqual(controller.store.period?.title, "Feb 2023")

        window.keyDown(with: escape)
        XCTAssertEqual(controller.store.period?.title, "2023")
        XCTAssertEqual(back.title, "← All time")
        XCTAssertFalse(back.isHidden)

        window.keyDown(with: escape)
        XCTAssertNil(controller.store.period)
        XCTAssertEqual(controller.store.snapshot.range, .allTime)
        XCTAssertTrue(back.isHidden)

        // The back button follows the same day -> month -> year sequence.
        controller.barChartView.onSelectBucket?(yearIdx)
        let reDrilledMonth = try XCTUnwrap(controller.store.snapshot.chartBuckets.firstIndex { $0.key == "2023-02" })
        controller.barChartView.onSelectBucket?(reDrilledMonth)
        XCTAssertTrue(controller.selectDay("2023-02-15"))
        back.performClick(nil)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertEqual(controller.store.period?.title, "Feb 2023")
        back.performClick(nil)
        XCTAssertEqual(controller.store.period?.title, "2023")
        XCTAssertFalse(back.isHidden)
    }

    @MainActor
    func testCalendarEscapeClearsDayThenReturnsToYearBeforeArtistFilter() throws {
        let (controller, window, content, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }

        controller.navigation.select(.years)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .years)
        let calendar = try XCTUnwrap(descendants(of: content, as: YearCalendarHeatmapView.self).first)
        let back = try periodBackButton(in: content)
        XCTAssertTrue(back.isHidden)

        calendar.onSelectMonth?(2024, 2)
        XCTAssertEqual(controller.store.period?.title, "Feb 2024")
        XCTAssertEqual(back.title, "← 2024")
        XCTAssertEqual(back.accessibilityLabel(), "Back to 2024")
        XCTAssertTrue(controller.selectDay("2024-02-15"))
        controller.toggleArtist("Artist A")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist A")

        let escape = escapeEvent(window: window)
        calendar.gridView.keyDown(with: escape)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertEqual(controller.store.period?.title, "Feb 2024")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist A")

        calendar.gridView.keyDown(with: escape)
        XCTAssertEqual(controller.store.period?.title, "2024")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist A")
        XCTAssertTrue(back.isHidden)

        calendar.gridView.keyDown(with: escape)
        XCTAssertNil(controller.store.snapshot.selectedArtist)
        XCTAssertEqual(controller.currentSection, .years)
        XCTAssertEqual(controller.store.period?.title, "2024")
    }

    @MainActor
    func testEmptyMonthKeepsArtistContextAndBackToYear() throws {
        let (controller, window, content, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }

        controller.navigation.select(.years)
        content.layoutSubtreeIfNeeded()
        let calendar = try XCTUnwrap(descendants(of: content, as: YearCalendarHeatmapView.self).first)
        let back = try periodBackButton(in: content)

        calendar.onSelectMonth?(2024, 2)
        controller.toggleArtist("Artist B")
        XCTAssertEqual(controller.store.period?.title, "Feb 2024")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist B")
        content.layoutSubtreeIfNeeded()

        // Artist B has no listening in January; the filter and calendar context stay.
        calendar.onSelectMonth?(2024, 1)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.store.period?.title, "Jan 2024")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist B")
        XCTAssertEqual(controller.store.snapshot.totalMilliseconds, 0)
        XCTAssertEqual(back.title, "← 2024")
        let title = try XCTUnwrap(descendants(of: calendar, as: NSTextField.self).first { $0.stringValue.contains("calendar") })
        XCTAssertEqual(title.stringValue, "2024 calendar · Artist B")
        XCTAssertEqual(title.toolTip, title.stringValue)

        back.performClick(nil)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.store.period?.title, "2024")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist B")
        XCTAssertGreaterThan(controller.store.snapshot.totalMilliseconds, 0)
        XCTAssertTrue(back.isHidden)
        XCTAssertEqual(title.stringValue, "2024 calendar · Artist B")
        XCTAssertGreaterThan(calendar.gridView.maxMilliseconds, 0)
    }

    @MainActor
    func testEscapePrecedenceStillExitsSectionBeforeClearingDayAndFilter() throws {
        let (controller, window, _, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }

        controller.toggleArtist("Artist A")
        XCTAssertTrue(controller.selectDay("2024-03-15"))
        controller.navigation.select(.replay)
        XCTAssertEqual(controller.currentSection, .replay)

        let escape = escapeEvent(window: window)
        window.keyDown(with: escape)
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertEqual(controller.selectedDayISO, "2024-03-15")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist A")

        window.keyDown(with: escape)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist A")

        window.keyDown(with: escape)
        XCTAssertNil(controller.store.snapshot.selectedArtist)
    }

    @MainActor
    func testOverviewCustomRangeAndArtistRestoreAfterYearDrillBack() throws {
        let (controller, window, content, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }

        controller.setCustomRange(days: 1200)
        controller.toggleArtist("Artist B")
        XCTAssertEqual(controller.store.snapshot.chartGranularity, .year)
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist B")
        let back = try periodBackButton(in: content)
        let yearIdx = try XCTUnwrap(controller.store.snapshot.chartBuckets.firstIndex { $0.key == "2023" })
        controller.barChartView.onSelectBucket?(yearIdx)
        XCTAssertEqual(controller.store.period?.title, "2023")
        XCTAssertNil(controller.store.snapshot.selectedArtist)
        XCTAssertFalse(back.isHidden)

        back.performClick(nil)
        XCTAssertNil(controller.store.period)
        XCTAssertEqual(controller.store.selectedRange, .custom)
        XCTAssertEqual(controller.store.customDayCount, 1200)
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist B")
        XCTAssertEqual(controller.store.snapshot.totalMilliseconds, 300_000)
        XCTAssertTrue(back.isHidden)
    }

    @MainActor
    func testMonthDrillPersistsParentYearAcrossSessionRestore() throws {
        let suite = "YearPeriodNavigationTests.session.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settingsSuite = "YearPeriodNavigationTests.settings.\(UUID().uuidString)"
        let settingsDefaults = UserDefaults(suiteName: settingsSuite)!
        defer { settingsDefaults.removePersistentDomain(forName: settingsSuite) }
        let sessionStore = SessionStateStore(defaults: defaults)
        let settings = AppSettings(defaults: settingsDefaults)

        let (first, window, content, dir) = try makeController(sessionStore: sessionStore, settings: settings)
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        first.navigation.select(.years)
        content.layoutSubtreeIfNeeded()
        let calendar = try XCTUnwrap(descendants(of: content, as: YearCalendarHeatmapView.self).first)
        calendar.onSelectMonth?(2024, 2)
        XCTAssertEqual(first.store.period?.title, "Feb 2024")
        let parent = try XCTUnwrap(ListeningPeriod.year(2024, in: first.store))
        let state = try XCTUnwrap(first.currentSessionState())
        XCTAssertEqual(state.overviewPeriod?.kind, "year")
        XCTAssertEqual(state.overviewPeriod?.lowerDay, parent.days.lowerBound)
        XCTAssertEqual(state.overviewPeriod?.upperDay, parent.days.upperBound)
        first.saveSessionState()

        let (second, secondWindow, _, secondDir) = try makeController(sessionStore: sessionStore, settings: settings)
        defer { secondWindow.close(); try? FileManager.default.removeItem(at: secondDir) }
        XCTAssertEqual(second.currentSection, .years)
        XCTAssertEqual(second.store.period?.title, "2024")
        XCTAssertEqual(second.store.period?.kind, .year)
    }

    @MainActor
    func testRangeAndResetClearDrilledPeriodAndBackButton() throws {
        let (controller, window, content, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }

        controller.setRange(.allTime)
        let back = try periodBackButton(in: content)
        let yearIdx = try XCTUnwrap(controller.store.snapshot.chartBuckets.firstIndex { $0.key == "2023" })
        controller.barChartView.onSelectBucket?(yearIdx)
        XCTAssertEqual(controller.store.period?.title, "2023")

        controller.setRange(.days7)
        XCTAssertNil(controller.store.period)
        XCTAssertEqual(controller.store.selectedRange, .days7)
        XCTAssertTrue(back.isHidden, "Range change leaked drilled-from-overview back state")

        controller.setRange(.allTime)
        controller.barChartView.onSelectBucket?(yearIdx)
        let monthIdx = try XCTUnwrap(controller.store.snapshot.chartBuckets.firstIndex { $0.key == "2023-02" })
        controller.barChartView.onSelectBucket?(monthIdx)
        XCTAssertEqual(controller.store.period?.title, "Feb 2023")
        controller.resetView()
        XCTAssertNil(controller.store.period)
        XCTAssertEqual(controller.store.selectedRange, .days30)
        XCTAssertTrue(back.isHidden)
    }
}
