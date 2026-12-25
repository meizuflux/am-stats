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

    @MainActor
    func testYearSwitchResetsFocusAndRangeChangeClampsFocus() {
        let view = YearCalendarHeatmapView(frame: NSRect(x: 0, y: 0, width: 820, height: 300))
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 820, height: 300))
        defer { window.close() }

        let full2024 = CivilDate(year: 2024, month: 1, day: 1).dayNumber...CivilDate(year: 2024, month: 12, day: 31).dayNumber
        view.configure(year: 2024, dailyTotals: [:], validRange: full2024, selectedMonth: nil, selectedDayISO: nil, artistName: nil)
        view.gridView.moveFocus(dayDelta: 0)
        view.gridView.moveFocus(dayDelta: 10_000)
        XCTAssertEqual(view.gridView.focusedDayNumber, full2024.upperBound)

        // Narrowing the range clamps the focused day into the new range.
        let narrowed = CivilDate(year: 2024, month: 3, day: 15).dayNumber...CivilDate(year: 2024, month: 11, day: 20).dayNumber
        view.configure(year: 2024, dailyTotals: [:], validRange: narrowed, selectedMonth: nil, selectedDayISO: nil, artistName: nil)
        XCTAssertEqual(view.gridView.focusedDayNumber, narrowed.upperBound)

        view.gridView.moveFocus(dayDelta: -10_000)
        XCTAssertEqual(view.gridView.focusedDayNumber, narrowed.lowerBound)
        let later = CivilDate(year: 2024, month: 6, day: 1).dayNumber...CivilDate(year: 2024, month: 12, day: 31).dayNumber
        view.configure(year: 2024, dailyTotals: [:], validRange: later, selectedMonth: nil, selectedDayISO: nil, artistName: nil)
        XCTAssertEqual(view.gridView.focusedDayNumber, later.lowerBound)

        // Switching years resets focus so navigation starts in the new year.
        let full2025 = CivilDate(year: 2025, month: 1, day: 1).dayNumber...CivilDate(year: 2025, month: 12, day: 31).dayNumber
        view.configure(year: 2025, dailyTotals: [:], validRange: full2025, selectedMonth: nil, selectedDayISO: nil, artistName: nil)
        XCTAssertNil(view.gridView.focusedDayNumber)
        view.gridView.moveFocus(dayDelta: 0)
        XCTAssertEqual(view.gridView.focusedDayNumber, full2025.lowerBound)
    }

    @MainActor
    func testLeapDayNavigationClampsIn2024And2025() {
        let view = YearCalendarHeatmapView(frame: NSRect(x: 0, y: 0, width: 820, height: 300))
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 820, height: 300))
        defer { window.close() }

        let full2024 = CivilDate(year: 2024, month: 1, day: 1).dayNumber...CivilDate(year: 2024, month: 12, day: 31).dayNumber
        view.configure(year: 2024, dailyTotals: [:], validRange: full2024, selectedMonth: nil, selectedDayISO: nil, artistName: nil)
        view.gridView.moveFocus(dayDelta: 0)
        view.gridView.moveFocus(dayDelta: 30)
        XCTAssertEqual(view.gridView.focusedDayNumber, CivilDate(year: 2024, month: 1, day: 31).dayNumber)
        view.gridView.moveFocus(monthDelta: 1)
        XCTAssertEqual(view.gridView.focusedDayNumber, CivilDate(year: 2024, month: 2, day: 29).dayNumber)
        view.gridView.moveFocus(monthDelta: 1)
        XCTAssertEqual(view.gridView.focusedDayNumber, CivilDate(year: 2024, month: 3, day: 29).dayNumber)

        let full2025 = CivilDate(year: 2025, month: 1, day: 1).dayNumber...CivilDate(year: 2025, month: 12, day: 31).dayNumber
        view.configure(year: 2025, dailyTotals: [:], validRange: full2025, selectedMonth: nil, selectedDayISO: nil, artistName: nil)
        view.gridView.moveFocus(dayDelta: 0)
        view.gridView.moveFocus(dayDelta: 30)
        XCTAssertEqual(view.gridView.focusedDayNumber, CivilDate(year: 2025, month: 1, day: 31).dayNumber)
        view.gridView.moveFocus(monthDelta: 1)
        XCTAssertEqual(view.gridView.focusedDayNumber, CivilDate(year: 2025, month: 2, day: 28).dayNumber)
    }

    @MainActor
    func testPartialCoverageMonthInteractionAndInRangeScaling() throws {
        let view = YearCalendarHeatmapView(frame: NSRect(x: 0, y: 0, width: 820, height: 300))
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 820, height: 300))
        defer { window.close() }

        let start = CivilDate(year: 2024, month: 3, day: 15).dayNumber
        let end = CivilDate(year: 2024, month: 11, day: 20).dayNumber
        let totals: [Int: Int64] = [
            CivilDate(year: 2024, month: 1, day: 1).dayNumber: 9_000_000_000,
            CivilDate(year: 2024, month: 6, day: 1).dayNumber: 5_000_000,
            CivilDate(year: 2024, month: 12, day: 31).dayNumber: 8_000_000_000
        ]
        var selectedMonths: [(Int, Int)] = []
        var hoverText: String?
        var hoverUpdates = 0
        view.onSelectMonth = { year, month in selectedMonths.append((year, month)) }
        view.gridView.onHoverText = { hoverText = $0; hoverUpdates += 1 }

        view.configure(year: 2024, dailyTotals: totals, validRange: start...end, selectedMonth: nil, selectedDayISO: nil, artistName: nil)
        view.layoutSubtreeIfNeeded()
        hoverText = nil
        hoverUpdates = 0

        XCTAssertEqual(view.gridView.maxMilliseconds, 5_000_000)
        XCTAssertFalse(view.gridView.isMonthInRange(1))
        XCTAssertFalse(view.gridView.isMonthInRange(2))
        XCTAssertTrue(view.gridView.isMonthInRange(3))
        XCTAssertTrue(view.gridView.isMonthInRange(11))
        XCTAssertFalse(view.gridView.isMonthInRange(12))

        let grid = view.gridView
        func point(forMonth month: Int) -> NSPoint {
            let rect = grid.monthRect(month: month)
            return NSPoint(x: rect.midX, y: rect.midY)
        }

        // Hover and click on months entirely outside the range do nothing.
        grid.mouseMoved(with: try mouseEvent(.mouseMoved, at: point(forMonth: 1), in: grid, window: window))
        XCTAssertEqual(hoverUpdates, 0)
        grid.mouseDown(with: try mouseEvent(.leftMouseDown, at: point(forMonth: 1), in: grid, window: window))
        XCTAssertTrue(selectedMonths.isEmpty)

        // Partial months at both ends remain interactive.
        grid.mouseMoved(with: try mouseEvent(.mouseMoved, at: point(forMonth: 3), in: grid, window: window))
        XCTAssertEqual(hoverText, "Explore Mar 2024")
        grid.mouseDown(with: try mouseEvent(.leftMouseDown, at: point(forMonth: 3), in: grid, window: window))
        XCTAssertEqual(selectedMonths.map(\.1), [3])

        grid.mouseMoved(with: try mouseEvent(.mouseMoved, at: point(forMonth: 11), in: grid, window: window))
        XCTAssertEqual(hoverText, "Explore Nov 2024")
        grid.mouseDown(with: try mouseEvent(.leftMouseDown, at: point(forMonth: 11), in: grid, window: window))
        XCTAssertEqual(selectedMonths.map(\.1), [3, 11])

        // Moving to an out-of-range month clears hover and clicks are ignored.
        grid.mouseMoved(with: try mouseEvent(.mouseMoved, at: point(forMonth: 12), in: grid, window: window))
        XCTAssertNil(hoverText)
        grid.mouseDown(with: try mouseEvent(.leftMouseDown, at: point(forMonth: 12), in: grid, window: window))
        XCTAssertEqual(selectedMonths.map(\.1), [3, 11])

        // No in-range totals fall back to a unit scale.
        let outOfRangeOnly: [Int: Int64] = [CivilDate(year: 2024, month: 1, day: 1).dayNumber: 9_000_000_000]
        view.configure(year: 2024, dailyTotals: outOfRangeOnly, validRange: start...end, selectedMonth: nil, selectedDayISO: nil, artistName: nil)
        XCTAssertEqual(view.gridView.maxMilliseconds, 1)
    }

    @MainActor
    private func mouseEvent(
        _ type: NSEvent.EventType,
        at point: NSPoint,
        in view: NSView,
        window: NSWindow
    ) throws -> NSEvent {
        let isClick = type == .leftMouseDown
        return try XCTUnwrap(NSEvent.mouseEvent(
            with: type,
            location: view.convert(point, to: nil),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: isClick ? 1 : 0,
            pressure: isClick ? 1 : 0
        ))
    }
}
