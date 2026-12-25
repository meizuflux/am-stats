import XCTest
@testable import ListeningHistory

final class EqualWindowTests: XCTestCase {
    private func date(_ iso: String) -> CivilDate {
        guard let value = CivilDate.parseISO(iso) else {
            fatalError("Invalid synthetic date: \(iso)")
        }
        return value
    }

    private func observed(
        _ iso: String,
        _ milliseconds: Int64,
        partial: Bool = false
    ) -> EqualWindow.Observation {
        EqualWindow.Observation(day: date(iso), milliseconds: milliseconds, isPartial: partial)!
    }

    private func isoDays(_ window: EqualWindow.Window) -> [String] {
        window.days.map(\.isoDay)
    }

    private func row(_ iso: String, _ milliseconds: Int64) -> DashboardRow {
        DashboardRow(date: iso, artist: "A", genre: "Pop", milliseconds: milliseconds)
    }

    func testAdjacentEqualLengthWindowsAndComparisonMath() throws {
        let window = EqualWindow(
            scope: .equalDays(3),
            endingOn: date("2024-01-06"),
            observations: [
                observed("2023-12-31", 100),
                observed("2024-01-01", 1000),
                observed("2024-01-02", 1000),
                observed("2024-01-03", 1000),
                observed("2024-01-04", 1500),
                observed("2024-01-05", 2000),
                observed("2024-01-06", 2500)
            ]
        )!

        XCTAssertEqual(isoDays(window.current), ["2024-01-04", "2024-01-05", "2024-01-06"])
        let prior = try XCTUnwrap(window.prior)
        XCTAssertEqual(isoDays(prior), ["2024-01-01", "2024-01-02", "2024-01-03"])
        XCTAssertEqual(window.current.length, 3)
        XCTAssertEqual(prior.length, 3)
        XCTAssertEqual(prior.endDayNumber, date("2024-01-03").dayNumber)
        XCTAssertEqual(
            prior.endDayNumber + 1,
            window.current.startDayNumber,
            "Windows must be adjacent local calendar days"
        )
        XCTAssertEqual(window.current.totalMilliseconds, 6000)
        XCTAssertEqual(window.prior?.totalMilliseconds, 3000)
        XCTAssertEqual(window.suppressionReason, nil)

        let comparison = try XCTUnwrap(window.comparison)
        XCTAssertEqual(comparison.deltaMilliseconds, 3000)
        XCTAssertEqual(comparison.percentChange ?? 0, 100, accuracy: 0.0001)
        XCTAssertEqual(comparison.fractionalChange ?? 0, 1, accuracy: 0.0001)
        XCTAssertEqual(comparison.ratio ?? 0, 2, accuracy: 0.0001)
        XCTAssertEqual(comparison.currentIsPartial, false)
        XCTAssertEqual(comparison.hasZeroDenominator, false)
    }

    func testUnobservedGapsStayNilAndNeverBecomeZero() {
        let window = EqualWindow(
            scope: .equalDays(3),
            endingOn: date("2024-01-05"),
            observations: [
                observed("2023-12-31", 500),
                observed("2024-01-01", 1000),
                observed("2024-01-02", 1000),
                observed("2024-01-03", 1000),
                // 2024-01-04 is unobserved, not zero.
                observed("2024-01-05", 2000)
            ]
        )!

        XCTAssertFalse(window.current.days[1].isObserved)
        XCTAssertNil(window.current.days[1].milliseconds)
        XCTAssertEqual(window.current.unobservedDayCount, 1)
        XCTAssertEqual(window.current.observedDayCount, 2)
        XCTAssertEqual(window.current.observedMilliseconds, 3000)
        XCTAssertNil(window.current.totalMilliseconds)
        XCTAssertFalse(window.current.isFullyObserved)
        XCTAssertFalse(window.current.isComplete)
        XCTAssertNil(window.comparison)
        XCTAssertEqual(window.suppressionReason, .unobservedCurrent)
        XCTAssertEqual(window.prior?.totalMilliseconds, 2500)
        XCTAssertEqual(window.prior?.isComplete, true)
    }

    func testExplicitObservedZeroIsDifferentFromUnobserved() {
        let window = EqualWindow(
            scope: .equalDays(2),
            endingOn: date("2024-01-04"),
            observations: [
                observed("2024-01-01", 0),
                observed("2024-01-02", 0),
                observed("2024-01-03", 0),
                observed("2024-01-04", 0)
            ]
        )!

        XCTAssertEqual(window.current.days.map(\.milliseconds), [0, 0])
        XCTAssertEqual(window.current.unobservedDayCount, 0)
        XCTAssertEqual(window.current.totalMilliseconds, 0)
        XCTAssertEqual(window.prior?.totalMilliseconds, 0)
        XCTAssertNotNil(window.comparison)
        XCTAssertEqual(window.comparison?.deltaMilliseconds, 0)
        XCTAssertNil(window.comparison?.fractionalChange)
        XCTAssertNil(window.comparison?.percentChange)
        XCTAssertNil(window.comparison?.ratio)
        XCTAssertEqual(window.comparison?.hasZeroDenominator, true)
    }

    func testPartialLeftWindowSuppressesComparison() throws {
        let explicitPartial = EqualWindow(
            scope: .equalDays(2),
            endingOn: date("2024-01-05"),
            observations: [
                observed("2024-01-02", 1000, partial: true),
                observed("2024-01-03", 1000),
                observed("2024-01-04", 1000),
                observed("2024-01-05", 1000)
            ]
        )!

        XCTAssertEqual(explicitPartial.prior?.totalMilliseconds, 2000)
        XCTAssertEqual(explicitPartial.prior?.containsPartialObservation, true)
        XCTAssertEqual(explicitPartial.prior?.isFullyObserved, true)
        XCTAssertEqual(explicitPartial.prior?.isComplete, false)
        XCTAssertNil(explicitPartial.comparison)
        XCTAssertEqual(explicitPartial.suppressionReason, .partialPrior)

        let truncatedHistory = EqualWindow(
            scope: .equalDays(3),
            endingOn: date("2024-01-06"),
            observations: [
                // Earliest available history starts inside the prior window.
                observed("2024-01-02", 1000),
                observed("2024-01-03", 1000),
                observed("2024-01-04", 1000),
                observed("2024-01-05", 1000),
                observed("2024-01-06", 1000)
            ]
        )!

        XCTAssertEqual(isoDays(try XCTUnwrap(truncatedHistory.prior)),
                       ["2024-01-01", "2024-01-02", "2024-01-03"])
        XCTAssertEqual(truncatedHistory.prior?.unobservedDayCount, 1)
        XCTAssertNil(truncatedHistory.prior?.totalMilliseconds)
        XCTAssertNil(truncatedHistory.comparison)
        XCTAssertEqual(truncatedHistory.suppressionReason, .unobservedPrior)
    }

    func testLastObservationMayBePartialWhileComparisonRemainsAvailable() throws {
        let window = EqualWindow(
            scope: .equalDays(2),
            endingOn: date("2024-03-05"),
            observations: [
                observed("2024-03-02", 1000),
                observed("2024-03-03", 1000),
                observed("2024-03-04", 1000),
                observed("2024-03-05", 500, partial: true)
            ]
        )!

        XCTAssertEqual(window.current.days.last?.milliseconds, 500)
        XCTAssertEqual(window.current.days.last?.isPartial, true)
        XCTAssertEqual(window.current.containsPartialObservation, true)
        XCTAssertEqual(window.current.hasInteriorPartialObservation, false)
        XCTAssertEqual(window.current.isComplete, false)
        XCTAssertEqual(window.current.isFullyObserved, true)
        XCTAssertEqual(window.current.totalMilliseconds, 1500)
        XCTAssertEqual(window.prior?.isComplete, true)
        XCTAssertEqual(window.suppressionReason, nil)

        let comparison = try XCTUnwrap(window.comparison)
        XCTAssertEqual(comparison.currentMilliseconds, 1500)
        XCTAssertEqual(comparison.priorMilliseconds, 2000)
        XCTAssertEqual(comparison.deltaMilliseconds, -500)
        XCTAssertEqual(comparison.percentChange ?? 0, -25, accuracy: 0.0001)
        XCTAssertEqual(comparison.currentIsPartial, true)
    }

    func testAllTimeHasNoPriorWindow() {
        let window = EqualWindow(
            scope: .allTime,
            endingOn: date("2024-01-10"),
            observations: [
                observed("2024-01-01", 1000),
                observed("2024-01-05", 2000),
                observed("2024-01-10", 3000, partial: true)
            ]
        )!

        XCTAssertNil(window.prior)
        XCTAssertNil(window.comparison)
        XCTAssertEqual(window.suppressionReason, .allTime)
        XCTAssertEqual(isoDays(window.current), [
            "2024-01-01", "2024-01-02", "2024-01-03", "2024-01-04", "2024-01-05",
            "2024-01-06", "2024-01-07", "2024-01-08", "2024-01-09", "2024-01-10"
        ])
        XCTAssertEqual(window.current.startDayNumber, date("2024-01-01").dayNumber)
        XCTAssertEqual(window.current.endDayNumber, date("2024-01-10").dayNumber)
        XCTAssertEqual(window.current.unobservedDayCount, 7)
        XCTAssertNil(window.current.totalMilliseconds)
        XCTAssertEqual(window.current.containsPartialObservation, true)
    }

    func testShortSpansOneAndTwoDays() {
        let oneDay = EqualWindow(
            scope: .equalDays(1),
            endingOn: date("2024-01-02"),
            observations: [
                observed("2024-01-01", 750),
                observed("2024-01-02", 1500)
            ]
        )!

        XCTAssertEqual(isoDays(oneDay.current), ["2024-01-02"])
        XCTAssertEqual(oneDay.prior.map(isoDays), ["2024-01-01"])
        XCTAssertEqual(oneDay.comparison?.deltaMilliseconds, 750)
        XCTAssertEqual(oneDay.comparison?.percentChange ?? 0, 100, accuracy: 0.0001)

        let twoDays = EqualWindow(
            scope: .equalDays(2),
            endingOn: date("2024-01-05"),
            observations: [
                observed("2024-01-02", 500),
                observed("2024-01-03", 500),
                observed("2024-01-04", 500),
                observed("2024-01-05", 500)
            ]
        )!

        XCTAssertEqual(isoDays(twoDays.current), ["2024-01-04", "2024-01-05"])
        XCTAssertEqual(twoDays.prior.map(isoDays), ["2024-01-02", "2024-01-03"])
        XCTAssertEqual(twoDays.comparison?.percentChange, 0)
        XCTAssertEqual(twoDays.comparison?.ratio, 1)
    }

    func testDSTSpringForwardKeepsLocalCalendarDaySlots() {
        let observations = [
            observed("2024-03-06", 100),
            observed("2024-03-07", 200),
            observed("2024-03-08", 300),
            observed("2024-03-09", 400),
            observed("2024-03-10", 500),
            observed("2024-03-11", 600)
        ]
        let window = EqualWindow(scope: .equalDays(3), endingOn: date("2024-03-11"), observations: observations)!

        XCTAssertEqual(isoDays(window.current), ["2024-03-09", "2024-03-10", "2024-03-11"])
        XCTAssertEqual(window.prior.map(isoDays), ["2024-03-06", "2024-03-07", "2024-03-08"])
        XCTAssertEqual(window.current.length, 3)
        XCTAssertEqual(window.prior?.length, 3)
        XCTAssertEqual(window.current.days[1].isoDay, "2024-03-10")
        XCTAssertEqual(window.current.days[1].dayNumber - window.current.days[0].dayNumber, 1)
        XCTAssertEqual(window.current.days[2].dayNumber - window.current.days[1].dayNumber, 1)
    }

    func testDSTFallBackKeepsLocalCalendarDaySlots() {
        let observations = [
            observed("2024-10-30", 100),
            observed("2024-10-31", 200),
            observed("2024-11-01", 300),
            observed("2024-11-02", 400),
            observed("2024-11-03", 500),
            observed("2024-11-04", 600)
        ]
        let window = EqualWindow(scope: .equalDays(3), endingOn: date("2024-11-04"), observations: observations)!

        XCTAssertEqual(isoDays(window.current), ["2024-11-02", "2024-11-03", "2024-11-04"])
        XCTAssertEqual(window.prior.map(isoDays), ["2024-10-30", "2024-10-31", "2024-11-01"])
        XCTAssertEqual(window.current.length, 3)
        XCTAssertEqual(window.prior?.length, 3)
        XCTAssertEqual(window.current.days[1].isoDay, "2024-11-03")
        XCTAssertEqual(window.current.days[1].dayNumber - window.current.days[0].dayNumber, 1)
        XCTAssertEqual(window.current.days[2].dayNumber - window.current.days[1].dayNumber, 1)
    }

    func testLeapDayBoundaryCountsAsOneLocalDay() {
        let observations = [
            observed("2024-02-23", 100),
            observed("2024-02-24", 200),
            observed("2024-02-25", 300),
            observed("2024-02-26", 400),
            observed("2024-02-27", 500),
            observed("2024-02-28", 600),
            observed("2024-02-29", 700),
            observed("2024-03-01", 800)
        ]
        let window = EqualWindow(scope: .equalDays(4), endingOn: date("2024-03-01"), observations: observations)!

        XCTAssertEqual(isoDays(window.current), ["2024-02-27", "2024-02-28", "2024-02-29", "2024-03-01"])
        XCTAssertEqual(window.prior.map(isoDays), ["2024-02-23", "2024-02-24", "2024-02-25", "2024-02-26"])
        XCTAssertEqual(window.current.length, 4)
        XCTAssertEqual(window.prior?.length, 4)
        XCTAssertEqual(window.current.totalMilliseconds, 2600)
        XCTAssertEqual(window.prior?.totalMilliseconds, 1000)
        XCTAssertEqual(window.comparison?.deltaMilliseconds, 1600)
        XCTAssertEqual(window.comparison?.percentChange ?? 0, 160, accuracy: 0.0001)
    }

    func testShortAvailableHistorySuppressesPartialPriorWindow() {
        let window = EqualWindow(
            scope: .equalDays(3),
            endingOn: date("2024-01-03"),
            observations: [
                observed("2024-01-01", 1000),
                observed("2024-01-02", 1000),
                observed("2024-01-03", 1000)
            ]
        )!

        XCTAssertEqual(window.current.totalMilliseconds, 3000)
        XCTAssertEqual(window.prior?.observedDayCount, 0)
        XCTAssertEqual(window.prior?.unobservedDayCount, 3)
        XCTAssertNil(window.prior?.totalMilliseconds)
        XCTAssertNil(window.comparison)
        XCTAssertEqual(window.suppressionReason, .unobservedPrior)
    }

    func testRejectsInvalidInputsUnsupportedDatesLengthsAndSpans() {
        XCTAssertNil(EqualWindow.Observation(dayNumber: date("2024-01-01").dayNumber, milliseconds: -1))
        XCTAssertNil(EqualWindow.Observation(day: CivilDate(year: 1899, month: 12, day: 31), milliseconds: 1))
        XCTAssertNil(EqualWindow.Observation(
            dayNumber: CivilDate(year: 2101, month: 1, day: 1).dayNumber,
            milliseconds: 1
        ))

        let end = date("2024-01-10")
        XCTAssertNil(EqualWindow(scope: .allTime, endingOn: CivilDate(year: 1899, month: 12, day: 31), observations: []))
        XCTAssertNil(EqualWindow(scope: .equalDays(0), endingOn: end, observations: []))
        XCTAssertNil(EqualWindow(scope: .equalDays(-1), endingOn: end, observations: []))
        XCTAssertNil(EqualWindow(scope: .equalDays(Int.max), endingOn: end, observations: []))
        XCTAssertNil(EqualWindow(
            scope: .equalDays(CivilDate.maximumSupportedSpanDays / 2 + 1),
            endingOn: end,
            observations: []
        ))
        XCTAssertNil(EqualWindow(scope: .equalDays(1), endingOn: date("1900-01-01"), observations: []))
        XCTAssertNil(EqualWindow(
            scope: .allTime,
            endingOn: date("2100-12-31"),
            observations: [observed("1900-01-01", 1)]
        ))
    }

    func testOverflowIsRejectedWithoutClamping() {
        let duplicateOverflow = EqualWindow(
            scope: .equalDays(2),
            endingOn: date("2024-01-04"),
            observations: [
                observed("2024-01-01", 1),
                observed("2024-01-02", 1),
                observed("2024-01-03", Int64.max),
                observed("2024-01-03", 1),
                observed("2024-01-04", 1)
            ]
        )
        XCTAssertNil(duplicateOverflow)

        let windowSumOverflow = EqualWindow(
            scope: .equalDays(2),
            endingOn: date("2024-01-04"),
            observations: [
                observed("2024-01-01", Int64.max),
                observed("2024-01-02", 1),
                observed("2024-01-03", 1),
                observed("2024-01-04", 1)
            ]
        )
        XCTAssertNil(windowSumOverflow)
    }

    func testInteriorPartialCurrentIsSuppressedSeparatelyFromTrailingCutoff() {
        let interior = EqualWindow(
            scope: .equalDays(3),
            endingOn: date("2024-01-06"),
            observations: [
                observed("2024-01-01", 1000),
                observed("2024-01-02", 1000),
                observed("2024-01-03", 1000),
                observed("2024-01-04", 500, partial: true),
                observed("2024-01-05", 1000),
                observed("2024-01-06", 1000)
            ]
        )

        XCTAssertEqual(interior?.current.totalMilliseconds, 2500)
        XCTAssertEqual(interior?.current.hasInteriorPartialObservation, true)
        XCTAssertEqual(interior?.current.containsPartialObservation, true)
        XCTAssertNil(interior?.comparison)
        XCTAssertEqual(interior?.suppressionReason, .partialCurrent)

        let trailing = EqualWindow(
            scope: .equalDays(2),
            endingOn: date("2024-01-05"),
            observations: [
                observed("2024-01-02", 1000),
                observed("2024-01-03", 1000),
                observed("2024-01-04", 1000),
                observed("2024-01-05", 500, partial: true),
                observed("2024-01-06", Int64.max)
            ]
        )

        XCTAssertEqual(trailing?.current.hasInteriorPartialObservation, false)
        XCTAssertEqual(trailing?.comparison?.currentIsPartial, true)
        XCTAssertEqual(trailing?.suppressionReason, nil)
        XCTAssertEqual(trailing?.comparison?.deltaMilliseconds, -500)
    }

    func testDashboardRangeScopePresetsAndCustom() throws {
        XCTAssertEqual(EqualWindow.Scope(range: .days7), .equalDays(7))
        XCTAssertEqual(EqualWindow.Scope(range: .days30), .equalDays(30))
        XCTAssertEqual(EqualWindow.Scope(range: .days90), .equalDays(90))
        XCTAssertEqual(EqualWindow.Scope(range: .allTime), .allTime)
        XCTAssertEqual(EqualWindow.Scope(range: .custom, customDayCount: 3), .equalDays(3))
        XCTAssertEqual(EqualWindow.Scope(range: .custom, customDayCount: 0), .equalDays(1))
        XCTAssertEqual(EqualWindow.Scope(range: .custom), .equalDays(30))
        let start = date("2023-01-01")
        let rows = (0..<500).map { row(CivilDate.fromDayNumber(start.dayNumber + $0).isoString, 1000) }
        let end = CivilDate.fromDayNumber(start.dayNumber + 499)
        let observations = try XCTUnwrap(EqualWindow.observations(rows: rows, endingOn: end))
        for (range, count) in [(TimeRange.days7, 7), (.days30, 30), (.days90, 90)] {
            let scope = try XCTUnwrap(EqualWindow.Scope(range: range))
            let result = try XCTUnwrap(EqualWindow(scope: scope, endingOn: end, observations: observations))
            XCTAssertEqual(result.current.length, count)
            XCTAssertEqual(result.prior?.length, count)
            XCTAssertEqual(result.prior?.endDayNumber, result.current.startDayNumber - 1)
            XCTAssertEqual(result.comparison?.percentChange, 0)
            XCTAssertEqual(result.comparison?.ratio, 1)
        }
        let custom = try XCTUnwrap(EqualWindow(
            scope: EqualWindow.Scope(range: .custom, customDayCount: 3)!,
            endingOn: end, observations: observations
        ))
        XCTAssertEqual(isoDays(custom.current), [
            CivilDate.fromDayNumber(end.dayNumber - 2).isoString,
            CivilDate.fromDayNumber(end.dayNumber - 1).isoString,
            end.isoString
        ])
        XCTAssertEqual(custom.comparison?.deltaMilliseconds, 0)
    }

    func testDashboardRowsAdapterAggregatesMultiRowDaysWithoutInferredZeros() throws {
        let rows = [
            row("2024-01-01", 1000), row("2024-01-02", 1000), row("2024-01-03", 1000),
            row("2024-01-04", 1000), row("2024-01-04", 500),
            row("2024-01-05", 2000), row("2024-01-05", 500)
        ]
        let end = date("2024-01-05")
        let observations = try XCTUnwrap(EqualWindow.observations(rows: rows, endingOn: end))
        let result = try XCTUnwrap(EqualWindow(
            scope: EqualWindow.Scope(range: .custom, customDayCount: 2)!,
            endingOn: end, observations: observations
        ))
        XCTAssertEqual(result.current.totalMilliseconds, 4000)
        XCTAssertEqual(result.prior?.totalMilliseconds, 2000)
        XCTAssertEqual(result.comparison?.deltaMilliseconds, 2000)
        XCTAssertEqual(result.comparison?.percentChange ?? 0, 100, accuracy: 0.0001)
        XCTAssertEqual(result.comparison?.ratio ?? 0, 2, accuracy: 0.0001)
        XCTAssertEqual(result.comparison?.currentIsPartial, false)
        XCTAssertNil(result.suppressionReason)
        let gapEnd = date("2024-01-06")
        let sparse = try XCTUnwrap(EqualWindow.observations(rows: [
            row("2024-01-01", 1000), row("2024-01-02", 1000), row("2024-01-03", 1000),
            row("2024-01-04", 1000), row("2024-01-06", 2000)
        ], endingOn: gapEnd))
        XCTAssertEqual(sparse.count, 5)
        let gap = try XCTUnwrap(EqualWindow(scope: .equalDays(3), endingOn: gapEnd, observations: sparse))
        XCTAssertEqual(gap.current.days.map(\.milliseconds), [1000, nil, 2000])
        XCTAssertEqual(gap.suppressionReason, .unobservedCurrent)
        let mixed = try XCTUnwrap(EqualWindow(scope: .equalDays(1), endingOn: end, observations: [
            observed("2024-01-04", 1000), observed("2024-01-05", 1000),
            observed("2024-01-05", 500, partial: true)
        ]))
        XCTAssertEqual(mixed.current.totalMilliseconds, 1500)
        XCTAssertEqual(mixed.current.containsPartialObservation, true)
        XCTAssertEqual(mixed.comparison?.currentIsPartial, true)
        XCTAssertNil(EqualWindow.observations(rows: [row("2024-01-05", 0)], endingOn: end))
        XCTAssertNil(EqualWindow.observations(rows: [row("not-a-date", 1)], endingOn: end))
    }

    func testPositiveCurrentAgainstObservedZeroPrior() throws {
        let window = try XCTUnwrap(EqualWindow(
            scope: .equalDays(2), endingOn: date("2024-01-04"),
            observations: [
                observed("2024-01-01", 0), observed("2024-01-02", 0),
                observed("2024-01-03", 500), observed("2024-01-04", 1000)
            ]
        ))
        XCTAssertEqual(window.prior?.totalMilliseconds, 0)
        let comparison = try XCTUnwrap(window.comparison)
        XCTAssertEqual(comparison.currentMilliseconds, 1500)
        XCTAssertEqual(comparison.priorMilliseconds, 0)
        XCTAssertEqual(comparison.deltaMilliseconds, 1500)
        XCTAssertNil(comparison.percentChange)
        XCTAssertNil(comparison.fractionalChange)
        XCTAssertNil(comparison.ratio)
        XCTAssertEqual(comparison.hasZeroDenominator, true)
    }
    func testDashboardCutoffPartialOnEqualDaysAndAllTime() throws {
        let rows = [
            row("2024-03-01", 1000), row("2024-03-02", 1000),
            row("2024-03-03", 1000), row("2024-03-04", 500)
        ]
        let end = date("2024-03-04")
        let cutoff = try XCTUnwrap(EqualWindow.observations(rows: rows, endingOn: end, cutoffIsPartial: true))
        let window = try XCTUnwrap(EqualWindow(scope: .equalDays(2), endingOn: end, observations: cutoff))
        XCTAssertEqual(window.current.totalMilliseconds, 1500)
        XCTAssertEqual(window.current.containsPartialObservation, true)
        XCTAssertEqual(window.current.isComplete, false)
        XCTAssertEqual(window.prior?.isComplete, true)
        XCTAssertEqual(window.comparison?.deltaMilliseconds, -500)
        XCTAssertEqual(window.comparison?.percentChange ?? 0, -25, accuracy: 0.0001)
        XCTAssertEqual(window.comparison?.currentIsPartial, true)
        XCTAssertNil(window.suppressionReason)

        let allTime = try XCTUnwrap(EqualWindow(scope: .allTime, endingOn: end, observations: cutoff))
        XCTAssertNil(allTime.prior)
        XCTAssertNil(allTime.comparison)
        XCTAssertEqual(allTime.suppressionReason, .allTime)
        XCTAssertEqual(allTime.current.length, 4)
        XCTAssertEqual(allTime.current.totalMilliseconds, 3500)
        XCTAssertEqual(allTime.current.containsPartialObservation, true)
    }

    func testStoreScopeRefusesPeriodDrilldownAndClampsCustomToHistory() throws {
        let start = date("2024-01-01")
        let rows = (0..<10).map { row(CivilDate.fromDayNumber(start.dayNumber + $0).isoString, 1000) }
        let store = DashboardStore(rawRows: rows, endDate: date("2024-01-10"))
        XCTAssertEqual(EqualWindow.Scope(store: store), .equalDays(30))
        XCTAssertTrue(store.setRange(.allTime))
        XCTAssertEqual(EqualWindow.Scope(store: store), .allTime)
        XCTAssertTrue(store.setCustomRange(days: 999))
        XCTAssertEqual(EqualWindow.Scope(store: store), .equalDays(store.snapshot.dayCount))
        let period = try XCTUnwrap(ListeningPeriod.month(year: 2024, month: 1, in: store))
        store.selectPeriod(period)
        XCTAssertEqual(store.selectedRange, .allTime)
        XCTAssertNotNil(store.period)
        XCTAssertNil(EqualWindow.Scope(store: store))
    }

    func testObservationsAfterEndAreIgnoredAndEmptyWindowStaysUnobserved() throws {
        let end = date("2024-01-04")
        let after = try XCTUnwrap(EqualWindow(scope: .equalDays(2), endingOn: end, observations: [
            observed("2024-01-01", 1000), observed("2024-01-02", 1000),
            observed("2024-01-03", 1000), observed("2024-01-04", 2000),
            observed("2024-01-05", Int64.max)
        ]))
        XCTAssertEqual(after.comparison?.deltaMilliseconds, 1000)
        let empty = try XCTUnwrap(EqualWindow(scope: .allTime, endingOn: end, observations: []))
        XCTAssertEqual(isoDays(empty.current), ["2024-01-04"])
        XCTAssertEqual(empty.current.unobservedDayCount, 1)
        XCTAssertNil(empty.current.totalMilliseconds)
    }
}
