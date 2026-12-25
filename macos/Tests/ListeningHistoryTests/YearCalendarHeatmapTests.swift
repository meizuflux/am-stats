import AppKit
import XCTest
@testable import ListeningHistory

final class YearCalendarHeatmapTests: XCTestCase {
    @MainActor
    func testLeapYearAndPartialMonthBoundsAndKeyboardNavigation() throws {
        let view = YearCalendarHeatmapView(frame: NSRect(x: 0, y: 0, width: 820, height: 300))
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 820, height: 300))
        defer { window.close() }

        XCTAssertEqual(view.gridView.daysInMonth(year: 2024, month: 2), 29)
        XCTAssertEqual(view.gridView.daysInMonth(year: 2025, month: 2), 28)

        let start = CivilDate(year: 2024, month: 1, day: 31).dayNumber
        let end = CivilDate(year: 2024, month: 3, day: 15).dayNumber
        let totals: [Int: Int64] = [
            CivilDate(year: 2024, month: 2, day: 29).dayNumber: 3_600_000
        ]
        var selectedDay: (String, Int, Int)?
        var escaped = false
        view.onSelectDay = { iso, year, month in selectedDay = (iso, year, month) }
        view.onEscape = { escaped = true }

        view.configure(
            year: 2024,
            dailyTotals: totals,
            validRange: start...end,
            selectedMonth: 2,
            selectedDayISO: nil,
            artistName: nil
        )
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.accessibilityLabel()?.contains("1 active day") == true)

        // Start at Jan 31 -> move down to Feb clamps to Feb 29 in leap year 2024.
        view.gridView.moveFocus(dayDelta: 0)
        XCTAssertEqual(view.gridView.focusedDayNumber, start)
        view.gridView.moveFocus(monthDelta: 1)
        let feb29 = CivilDate(year: 2024, month: 2, day: 29).dayNumber
        XCTAssertEqual(view.gridView.focusedDayNumber, feb29)

        // Pressing Right moves to Mar 1; Return selects it.
        view.gridView.moveFocus(dayDelta: 1)
        let mar1 = CivilDate(year: 2024, month: 3, day: 1).dayNumber
        XCTAssertEqual(view.gridView.focusedDayNumber, mar1)

        if let enter = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ) {
            view.gridView.keyDown(with: enter)
        }
        XCTAssertEqual(selectedDay?.0, "2024-03-01")

        // Moving left past start clamps to start.
        view.gridView.moveFocus(dayDelta: -100)
        XCTAssertEqual(view.gridView.focusedDayNumber, start)

        if let esc = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
        ) {
            view.gridView.keyDown(with: esc)
        }
        XCTAssertTrue(escaped)
    }

    @MainActor
    func testCompactLayoutRendersWithoutZeroBounds() {
        let view = YearCalendarHeatmapView(frame: NSRect(x: 0, y: 0, width: 520, height: 300))
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 520, height: 300))
        defer { window.close() }
        let range = CivilDate(year: 2025, month: 1, day: 1).dayNumber...CivilDate(year: 2025, month: 12, day: 31).dayNumber
        view.configure(year: 2025, dailyTotals: [:], validRange: range, selectedMonth: nil, selectedDayISO: nil, artistName: "Test")
        view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(view.gridView.bounds.width, 400)
        XCTAssertGreaterThanOrEqual(view.gridView.bounds.height, 240)
    }
}
