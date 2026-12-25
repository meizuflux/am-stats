import XCTest
@testable import ListeningHistory

final class PeriodComparisonTests: XCTestCase {
    private func date(_ iso: String) -> CivilDate { CivilDate.parseISO(iso)! }
    private func row(_ iso: String, _ ms: Int64) -> DashboardRow {
        DashboardRow(date: iso, artist: "A", genre: "Pop", milliseconds: ms)
    }
    private func iso(_ window: PeriodComparison.Window) -> [String] {
        window.days.map { $0.date.isoString }
    }

    func testPresetAndCustomAdjacentWindows() {
        let start = date("2023-01-01")
        let rows = (0..<500).map { offset in
            row(CivilDate.fromDayNumber(start.dayNumber + offset).isoString, 1000)
        }
        let end = CivilDate.fromDayNumber(start.dayNumber + 499)
        for (range, count) in [(TimeRange.days7, 7), (.days30, 30), (.days90, 90)] {
            let result = PeriodComparison(rows: rows, range: range, endDate: end)
            XCTAssertEqual(result.current.length, count)
            XCTAssertEqual(result.prior?.length, count)
            XCTAssertEqual(result.prior?.endDayNumber, result.current.startDayNumber - 1)
            XCTAssertEqual(result.comparison?.percentChange, 0)
            XCTAssertEqual(result.comparison?.ratio, 1)
        }
        let custom = PeriodComparison(rows: rows, range: .custom, endDate: end, customDayCount: 3)
        XCTAssertEqual(custom.current.length, 3)
        XCTAssertEqual(custom.prior?.length, 3)
        XCTAssertEqual(iso(custom.current), [
            CivilDate.fromDayNumber(end.dayNumber - 2).isoString,
            CivilDate.fromDayNumber(end.dayNumber - 1).isoString,
            end.isoString
        ])
        XCTAssertEqual(custom.comparison?.deltaMilliseconds, 0)
    }

    func testRowsAggregateByLocalDayAndComparisonMath() {
        let rows = [
            row("2024-01-01", 1000),
            row("2024-01-02", 1000),
            row("2024-01-03", 1000),
            row("2024-01-04", 1000), row("2024-01-04", 500),
            row("2024-01-05", 2000), row("2024-01-05", 500)
        ]
        let result = PeriodComparison(rows: rows, range: .custom, endDate: date("2024-01-05"), customDayCount: 2)
        XCTAssertEqual(result.current.totalMilliseconds, 4000)
        XCTAssertEqual(result.prior?.totalMilliseconds, 2000)
        XCTAssertEqual(result.comparison?.deltaMilliseconds, 2000)
        XCTAssertEqual(result.comparison?.percentChange ?? 0, 100, accuracy: 0.0001)
        XCTAssertEqual(result.comparison?.ratio ?? 0, 2, accuracy: 0.0001)
        XCTAssertEqual(result.comparison?.currentIsPartial, false)
        XCTAssertNil(result.suppressionReason)
    }

    func testUnobservedGapIsNilNotZero() {
        let rows = [
            row("2024-01-01", 1000), row("2024-01-02", 1000), row("2024-01-03", 1000),
            row("2024-01-04", 1000), row("2024-01-06", 2000)
        ]
        let result = PeriodComparison(rows: rows, range: .custom, endDate: date("2024-01-06"), customDayCount: 3)
        XCTAssertEqual(iso(result.current), ["2024-01-04", "2024-01-05", "2024-01-06"])
        XCTAssertNil(result.current.days[1].milliseconds)
        XCTAssertEqual(result.current.unobservedDayCount, 1)
        XCTAssertEqual(result.current.observedMilliseconds, 3000)
        XCTAssertNil(result.current.totalMilliseconds)
        XCTAssertEqual(result.prior?.totalMilliseconds, 3000)
        XCTAssertNil(result.comparison)
        XCTAssertEqual(result.suppressionReason, .unobservedCurrent)
    }

    func testPartialCutoffAllowsComparison() {
        let rows = [
            row("2024-03-01", 1000), row("2024-03-02", 1000),
            row("2024-03-03", 1000), row("2024-03-04", 500)
        ]
        let result = PeriodComparison(
            rows: rows, range: .custom, endDate: date("2024-03-04"),
            customDayCount: 2, cutoffIsPartial: true
        )
        XCTAssertEqual(result.current.totalMilliseconds, 1500)
        XCTAssertEqual(result.current.containsPartialObservation, true)
        XCTAssertEqual(result.current.isComplete, false)
        XCTAssertEqual(result.prior?.isComplete, true)
        XCTAssertEqual(result.comparison?.deltaMilliseconds, -500)
        XCTAssertEqual(result.comparison?.percentChange ?? 0, -25, accuracy: 0.0001)
        XCTAssertEqual(result.comparison?.currentIsPartial, true)
        XCTAssertNil(result.suppressionReason)
    }

    func testPartialLeftSuppressesComparison() {
        let rows = [
            row("2024-01-02", 1000), row("2024-01-03", 1000),
            row("2024-01-04", 1000), row("2024-01-05", 1000), row("2024-01-06", 1000)
        ]
        let result = PeriodComparison(rows: rows, range: .custom, endDate: date("2024-01-06"), customDayCount: 3)
        XCTAssertEqual(iso(result.prior ?? result.current), ["2024-01-01", "2024-01-02", "2024-01-03"])
        XCTAssertEqual(result.prior?.unobservedDayCount, 1)
        XCTAssertNil(result.prior?.totalMilliseconds)
        XCTAssertNil(result.comparison)
        XCTAssertEqual(result.suppressionReason, .partialPrior)
    }

    func testAllTimeHasNoPrior() {
        let start = date("2024-01-01")
        let rows = (0..<10).map {
            row(CivilDate.fromDayNumber(start.dayNumber + $0).isoString, 1000)
        }
        let result = PeriodComparison(
            rows: rows, range: .allTime, endDate: date("2024-01-10"), cutoffIsPartial: true
        )
        XCTAssertNil(result.prior)
        XCTAssertNil(result.comparison)
        XCTAssertEqual(result.suppressionReason, .allTime)
        XCTAssertEqual(result.current.length, 10)
        XCTAssertEqual(result.current.totalMilliseconds, 10_000)
        XCTAssertEqual(result.current.containsPartialObservation, true)
    }

    func testZeroDenominatorReturnsNilRelativeChange() {
        let rows = [
            row("2024-01-01", 0), row("2024-01-02", 0),
            row("2024-01-03", 500), row("2024-01-04", 1000)
        ]
        let result = PeriodComparison(rows: rows, range: .custom, endDate: date("2024-01-04"), customDayCount: 2)
        XCTAssertEqual(result.prior?.totalMilliseconds, 0)
        XCTAssertEqual(result.comparison?.deltaMilliseconds, 1500)
        XCTAssertNil(result.comparison?.percentChange)
        XCTAssertNil(result.comparison?.ratio)
    }

    func testDSTTransitionsKeepLocalCalendarDays() {
        let springRows = [
            row("2024-03-06", 100), row("2024-03-07", 200), row("2024-03-08", 300),
            row("2024-03-09", 400), row("2024-03-10", 500), row("2024-03-11", 600)
        ]
        let spring = PeriodComparison(rows: springRows, range: .custom, endDate: date("2024-03-11"), customDayCount: 3)
        XCTAssertEqual(iso(spring.current), ["2024-03-09", "2024-03-10", "2024-03-11"])
        XCTAssertEqual(spring.prior.map(iso), ["2024-03-06", "2024-03-07", "2024-03-08"])

        let fallRows = [
            row("2024-10-30", 100), row("2024-10-31", 200), row("2024-11-01", 300),
            row("2024-11-02", 400), row("2024-11-03", 500), row("2024-11-04", 600)
        ]
        let fall = PeriodComparison(rows: fallRows, range: .custom, endDate: date("2024-11-04"), customDayCount: 3)
        XCTAssertEqual(iso(fall.current), ["2024-11-02", "2024-11-03", "2024-11-04"])
        XCTAssertEqual(fall.prior.map(iso), ["2024-10-30", "2024-10-31", "2024-11-01"])
    }

    func testLeapDayAndShortSpans() {
        let leapRows = [
            row("2024-02-23", 100), row("2024-02-24", 200), row("2024-02-25", 300),
            row("2024-02-26", 400), row("2024-02-27", 500), row("2024-02-28", 600),
            row("2024-02-29", 700), row("2024-03-01", 800)
        ]
        let leap = PeriodComparison(rows: leapRows, range: .custom, endDate: date("2024-03-01"), customDayCount: 4)
        XCTAssertEqual(iso(leap.current), ["2024-02-27", "2024-02-28", "2024-02-29", "2024-03-01"])
        XCTAssertEqual(leap.prior.map(iso), ["2024-02-23", "2024-02-24", "2024-02-25", "2024-02-26"])

        let oneDay = PeriodComparison(
            rows: [row("2024-01-01", 750), row("2024-01-02", 1500)],
            range: .custom, endDate: date("2024-01-02"), customDayCount: 1
        )
        XCTAssertEqual(oneDay.current.length, 1)
        XCTAssertEqual(oneDay.prior?.length, 1)
        XCTAssertEqual(oneDay.comparison?.percentChange ?? 0, 100, accuracy: 0.0001)

        let shortHistory = PeriodComparison(
            rows: [row("2024-01-01", 1000), row("2024-01-02", 1000), row("2024-01-03", 1000)],
            range: .custom, endDate: date("2024-01-03"), customDayCount: 3
        )
        XCTAssertNil(shortHistory.prior?.totalMilliseconds)
        XCTAssertNil(shortHistory.comparison)
        XCTAssertEqual(shortHistory.suppressionReason, .partialPrior)
    }
}
