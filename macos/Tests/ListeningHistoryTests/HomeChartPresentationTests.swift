import AppKit
import XCTest
@testable import ListeningHistory

final class HomeChartPresentationTests: XCTestCase {
    private let locale = Locale(identifier: "en_US_POSIX")
    private func day(_ iso: String) -> Int { CivilDate.parseISO(iso)!.dayNumber }

    private func bucket(_ start: String, _ end: String? = nil, ms: Int64 = 60_000, gap: Bool = false, plays: Int64? = nil) -> HomeActivityBucket {
        let a = day(start), b = day(end ?? start)
        return HomeActivityBucket(key: start, isoStart: start, isoEnd: CivilDate.fromDayNumber(b).isoString,
            startDayNumber: a, endDayNumber: b, shortLabel: start, tooltipLabel: start,
            milliseconds: ms, plays: plays, topArtist: nil, isGap: gap)
    }

    private func daily(_ start: String, _ end: String, step: Int = 1, omit: Set<String> = [],
                       gap: Set<String> = [], plays: Int64? = nil, ms: Int64 = 60_000) -> [HomeActivityBucket] {
        stride(from: day(start), through: day(end), by: step).compactMap { d in
            let iso = CivilDate.fromDayNumber(d).isoString
            guard !omit.contains(iso) else { return nil }
            let isGap = gap.contains(iso)
            return bucket(iso, CivilDate.fromDayNumber(min(d + step - 1, day(end))).isoString,
                ms: isGap ? 0 : ms, gap: isGap, plays: plays)
        }
    }

    private func monthlyBuckets(_ first: String, _ last: String, ms: Int64) -> [HomeActivityBucket] {
        let a = CivilDate.parseISO(first + "-01")!, b = CivilDate.parseISO(last + "-01")!
        var y = a.year, m = a.month, out: [HomeActivityBucket] = []
        while y < b.year || (y == b.year && m <= b.month) {
            let start = CivilDate(year: y, month: m, day: 1)
            let next = CivilDate(year: m == 12 ? y + 1 : y, month: m == 12 ? 1 : m + 1, day: 1)
            let end = CivilDate.fromDayNumber(next.dayNumber - 1)
            out.append(HomeActivityBucket(key: start.isoString, isoStart: start.isoString, isoEnd: end.isoString,
                startDayNumber: start.dayNumber, endDayNumber: end.dayNumber, shortLabel: start.shortMonthDay,
                tooltipLabel: start.shortMonthDay, milliseconds: ms, plays: 3, topArtist: nil, isGap: false))
            m += 1; if m > 12 { m = 1; y += 1 }
        }
        return out
    }

    private func make(_ buckets: [HomeActivityBucket], _ granularity: HomeActivityGranularity = .day,
                      width: CGFloat, start: String? = nil, end: String? = nil) -> HomeChartPresentation {
        HomeChartPresentation.make(buckets: buckets, available: granularity,
            rangeStartDay: start.map { day($0) }, rangeEndDay: end.map { day($0) }, plotWidth: width, locale: locale)
    }

    private func assertLabels(_ p: HomeChartPresentation, file: StaticString = #filePath, line: UInt = #line) {
        for l in p.axisLabels {
            XCTAssertGreaterThanOrEqual(l.minX, -0.01, "\(l.text)", file: file, line: line)
            XCTAssertLessThanOrEqual(l.maxX, p.width + 0.01, "\(l.text)", file: file, line: line)
        }
        for (a, b) in zip(p.axisLabels, p.axisLabels.dropFirst()) {
            XCTAssertGreaterThanOrEqual(b.minX - a.maxX, 8, "\(a.text) / \(b.text)", file: file, line: line)
        }
        XCTAssertEqual(Set(p.axisLabels.map(\.text)).count, p.axisLabels.count, file: file, line: line)
    }

    func testDailySevenThirtyNinetyAndCustomMonths() {
        let p7 = make(daily("2024-12-26", "2025-01-01"), width: 700)
        XCTAssertEqual(p7.resolution, .daily); XCTAssertEqual(p7.layouts.count, 7)
        XCTAssertEqual(p7.layouts.first?.x0 ?? -1, 0); XCTAssertEqual(p7.layouts.last?.x1 ?? 0, 700, accuracy: 0.001)
        XCTAssertEqual(p7.layouts[3].width, 100, accuracy: 0.001)
        XCTAssertTrue(p7.axisLabels.contains { $0.text.contains("2024") })
        XCTAssertTrue(p7.axisLabels.contains { $0.text.contains("2025") }); assertLabels(p7)

        let p30 = make(daily("2024-12-03", "2025-01-01"), width: 720)
        XCTAssertEqual(p30.resolution, .daily); XCTAssertEqual(p30.layouts.count, 30)
        let jan = p30.markers.first { $0.kind == .year && $0.day == day("2025-01-01") }
        XCTAssertEqual(jan?.x ?? -1, CGFloat(day("2025-01-01") - day("2024-12-03")) / 30 * 720, accuracy: 0.001)
        assertLabels(p30)

        let p90 = make(daily("2025-01-01", "2025-03-31"), width: 300)
        XCTAssertEqual(p90.resolution, .daily); XCTAssertEqual(p90.layouts.count, 90)
        XCTAssertEqual(p90.layouts.map(\.width).reduce(0, +), 300, accuracy: 0.01)
        XCTAssertEqual(p90.markers.filter { $0.kind == .month }.count, 2); assertLabels(p90)

        let custom = make(daily("2024-08-17", "2024-10-12"), width: 570)
        XCTAssertEqual(custom.resolution, .daily); XCTAssertEqual(custom.layouts.count, 57)
        XCTAssertEqual(custom.markers.first { $0.day == day("2024-09-01") }?.x ?? -1, 150, accuracy: 0.001)
        XCTAssertEqual(custom.markers.first { $0.day == day("2024-10-01") }?.x ?? -1, 450, accuracy: 0.001)
        XCTAssertEqual(custom.axisLabels.map(\.text), ["Aug 17", "Sep", "Oct", "Oct 12"]); assertLabels(custom)
        assertLabels(make(daily("2024-08-17", "2024-10-12"), width: 180))
    }

    func testPartialBucketsLeapDayGapsAndYearCrossing() {
        let clipped = make([bucket("2024-02-26", "2024-02-29"), bucket("2024-03-01", "2024-03-03")],
                           width: 500, start: "2024-02-27", end: "2024-03-02")
        XCTAssertEqual(clipped.startDay, day("2024-02-27")); XCTAssertEqual(clipped.endDay, day("2024-03-02"))
        XCTAssertEqual(clipped.layouts[0].startDay, day("2024-02-27")); XCTAssertEqual(clipped.layouts[0].endDay, day("2024-02-29"))
        XCTAssertEqual(clipped.layouts[0].x0, 0); XCTAssertEqual(clipped.layouts[0].x1, 300, accuracy: 0.001)
        XCTAssertEqual(clipped.layouts[1].x0, 300, accuracy: 0.001); XCTAssertEqual(clipped.layouts[1].x1, 500, accuracy: 0.001)
        XCTAssertEqual(clipped.layouts[1].startDay, day("2024-03-01"))
        XCTAssertEqual(clipped.markers.first { $0.kind == .month }?.x ?? -1, 300, accuracy: 0.001)
        XCTAssertEqual(clipped.segments, [[0, 1]])
        XCTAssertEqual(CivilDate.fromDayNumber(clipped.layouts[0].startDay + 2).isoString, "2024-02-29")

        let gap = make([bucket("2025-01-01", ms: 120_000), bucket("2025-01-02", gap: true),
                        bucket("2025-01-03", ms: 60_000), bucket("2025-01-05", ms: 30_000)], width: 400)
        XCTAssertEqual(gap.layouts.count, 4); XCTAssertEqual(gap.segments, [[0], [2], [3]])
        XCTAssertEqual(gap.layouts[3].x0, 320, accuracy: 0.001)
        XCTAssertEqual(gap.layouts.reduce(0) { $0 + $1.width }, 320, accuracy: 0.001)

        let crossing = make(daily("2024-12-30", "2025-01-02"), width: 400)
        XCTAssertEqual(crossing.resolution, .daily); XCTAssertEqual(crossing.markers.map(\.kind), [.year])
        XCTAssertEqual(crossing.markers[0].x, 200, accuracy: 0.001)
        XCTAssertEqual(crossing.axisLabels.map(\.text), ["Dec 30, 2024", "2025", "Jan 2, 2025"])
        XCTAssertFalse(crossing.axisLabels.contains { $0.text.contains("'") }); assertLabels(crossing)
        assertLabels(make(daily("2024-12-30", "2025-01-02"), width: 200))
    }

    func testWeekMarkersAndCompactLabels() {
        let wide = make(daily("2024-01-01", "2024-01-30"), width: 700)
        let weeks = wide.markers.filter { $0.kind == .week }
        XCTAssertEqual(weeks.map(\.day), ["2024-01-08", "2024-01-15", "2024-01-22", "2024-01-29"].map { day($0) })
        for week in weeks { XCTAssertEqual(CivilDate.weekdayNames[CivilDate.fromDayNumber(week.day).weekdayIndex], "Mon") }
        assertLabels(wide)
        let narrow = make(daily("2024-01-01", "2024-01-30"), width: 100)
        XCTAssertTrue(narrow.markers.filter { $0.kind == .week }.isEmpty); assertLabels(narrow)
        XCTAssertEqual(wide.layouts.count, 30); XCTAssertEqual(narrow.layouts.count, 30)
        for (a, b) in zip(wide.layouts, narrow.layouts) {
            XCTAssertEqual(b.x0, a.x0 * 100 / 700, accuracy: 0.001)
            XCTAssertEqual(b.x1, a.x1 * 100 / 700, accuracy: 0.001)
        }
    }

    func testCoarseningKnownSumsPartialEndpointsGapsHitsAndResizing() {
        let leap = daily("2024-01-01", "2024-12-31")
        let wide = make(leap, width: 900)
        XCTAssertEqual(wide.resolution, .daily); XCTAssertEqual(wide.layouts.count, 366); XCTAssertEqual(wide.buckets, leap)
        let monthly = make(leap, width: 200)
        let monthDays = [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        XCTAssertEqual(monthly.resolution, .monthly); XCTAssertEqual(monthly.layouts.count, 12)
        XCTAssertEqual(monthly.buckets.map(\.milliseconds), monthDays.map { Int64($0) * 60_000 })
        XCTAssertEqual(monthly.sourceIndices.map(\.count), monthDays)
        XCTAssertEqual(monthly.buckets.reduce(Int64(0)) { $0 + $1.milliseconds }, 366 * 60_000)
        XCTAssertEqual(monthly.layouts[0].startDay, day("2024-01-01")); XCTAssertEqual(monthly.layouts[0].endDay, day("2024-01-31"))
        XCTAssertEqual(monthly.layouts[11].startDay, day("2024-12-01")); XCTAssertEqual(monthly.layouts[11].endDay, day("2024-12-31"))
        XCTAssertEqual(monthly.buckets[0].tooltipLabel, "Jan 1 – Jan 31, 2024")
        XCTAssertEqual(monthly.markers.filter { $0.kind == .month }.count, 11); assertLabels(monthly)
        for index in [0, 5, 11] {
            let layout = monthly.layouts[index]
            for x in [layout.x0 + 0.1, layout.centerX, layout.x1 - 0.1] { XCTAssertEqual(monthly.bucketIndex(atX: x), index) }
            XCTAssertEqual(monthly.buckets[index].isoStart, CivilDate.fromDayNumber(layout.startDay).isoString)
            XCTAssertEqual(monthly.buckets[index].isoEnd, CivilDate.fromDayNumber(layout.endDay).isoString)
        }
        let resized = make(leap, width: 900)
        XCTAssertEqual(resized.layouts.count, wide.layouts.count)
        XCTAssertEqual(resized.buckets.reduce(Int64(0)) { $0 + $1.milliseconds }, monthly.buckets.reduce(Int64(0)) { $0 + $1.milliseconds })

        let partial = make(daily("2023-01-15", "2023-06-10"), width: 80)
        XCTAssertEqual(partial.resolution, .monthly); XCTAssertEqual(partial.layouts.count, 6)
        XCTAssertEqual(partial.buckets.first?.startDayNumber, day("2023-01-15")); XCTAssertEqual(partial.buckets.first?.endDayNumber, day("2023-01-31"))
        XCTAssertEqual(partial.buckets.last?.startDayNumber, day("2023-06-01")); XCTAssertEqual(partial.buckets.last?.endDayNumber, day("2023-06-10"))
        XCTAssertEqual(partial.buckets.first?.tooltipLabel, "Jan 15 – Jan 31, 2023")
        XCTAssertEqual(partial.buckets.reduce(Int64(0)) { $0 + $1.milliseconds }, 147 * 60_000)

        let febGaps = Set((1...28).map { String(format: "2023-02-%02d", $0) })
        var gapped = daily("2023-01-01", "2023-06-30", omit: ["2023-03-15"], gap: febGaps, plays: 2, ms: 1_000)
        let originalTotal = gapped.reduce(Int64(0)) { $0 + $1.milliseconds }
        gapped[0] = bucket("2023-01-01", ms: 1_000)
        let grouped = make(gapped, width: 100)
        XCTAssertEqual(grouped.resolution, .monthly); XCTAssertEqual(grouped.layouts.count, 35)
        XCTAssertEqual(grouped.buckets.reduce(Int64(0)) { $0 + $1.milliseconds }, originalTotal); XCTAssertEqual(originalTotal, 152_000)
        XCTAssertNil(grouped.buckets[0].plays); XCTAssertEqual(grouped.buckets[0].milliseconds, 31_000)
        XCTAssertTrue(grouped.buckets[1].isGap); XCTAssertEqual(grouped.buckets[1].milliseconds, 0); XCTAssertEqual(grouped.buckets[1].plays, 56)
        XCTAssertEqual(grouped.buckets[2].isoStart, "2023-03-01"); XCTAssertEqual(grouped.segments.map(\.count), [1, 14, 19])
        for x in [grouped.layouts[1].x0 + 0.1, grouped.layouts[1].centerX] { XCTAssertEqual(grouped.bucketIndex(atX: x), 1) }

        let weekly = daily("2024-01-01", "2024-12-31", step: 7)
        let weeklyNarrow = make(weekly, .week, width: 200)
        XCTAssertEqual(weeklyNarrow.resolution, .weekly); XCTAssertEqual(weeklyNarrow.layouts.count, weekly.count)
        XCTAssertEqual(weeklyNarrow.buckets.map(\.key), weekly.map(\.key))

        let months = monthlyBuckets("2023-01", "2025-12", ms: 60_000)
        let monthsWide = make(months, .month, width: 720), years = make(months, .month, width: 120)
        XCTAssertEqual(monthsWide.resolution, .monthly); XCTAssertEqual(monthsWide.layouts.count, 36)
        XCTAssertEqual(years.resolution, .yearly); XCTAssertEqual(years.layouts.count, 3)
        XCTAssertEqual(years.buckets.map(\.milliseconds), [720_000, 720_000, 720_000])
        XCTAssertEqual(years.sourceIndices.map(\.count), [12, 12, 12])
        XCTAssertEqual(years.buckets.map(\.isoStart), ["2023-01-01", "2024-01-01", "2025-01-01"])
        XCTAssertEqual(years.markers.filter { $0.kind == .year }.count, 2)
        XCTAssertTrue(years.axisLabels.allSatisfy { $0.text.count == 4 }); assertLabels(years)

        let hit = make(daily("2025-01-01", "2025-01-30"), width: 600)
        XCTAssertEqual(hit.resolution, .daily)
        for layout in hit.layouts { XCTAssertEqual(hit.bucketIndex(atX: layout.centerX), layout.index) }
        XCTAssertEqual(hit.bucketIndex(atX: 0), 0); XCTAssertEqual(hit.bucketIndex(atX: 600), 29)
        let single = make([bucket("2025-01-01", ms: 42_000)], width: 240)
        XCTAssertEqual(single.resolution, .single); XCTAssertEqual(single.axisLabels.map(\.text), ["Jan 1, 2025"])
        XCTAssertEqual(single.layouts[0].centerX, 120); XCTAssertEqual(single.bucketIndex(atX: 239), 0)
        XCTAssertEqual(single.segments, [[0]])
    }

    func testChartPairBreakpointProportionAndBounds() {
        // Pair widths after sidebar and page insets: min window 900pt, typical laptop 1440pt, wide 1920pt.
        let minSupportedWidth: CGFloat = 684
        let typicalLaptopWidth: CGFloat = 1224
        let wideWidth: CGFloat = 1704

        XCTAssertEqual(HomeChartsLayout.stackBreakpoint, 956)
        XCTAssertTrue(HomeChartsLayout.isStacked(width: minSupportedWidth))
        XCTAssertTrue(HomeChartsLayout.isStacked(width: HomeChartsLayout.stackBreakpoint - 0.01))
        XCTAssertFalse(HomeChartsLayout.isStacked(width: HomeChartsLayout.stackBreakpoint))
        XCTAssertFalse(HomeChartsLayout.isStacked(width: typicalLaptopWidth))
        XCTAssertFalse(HomeChartsLayout.isStacked(width: wideWidth))

        for stackedWidth in [minSupportedWidth, HomeChartsLayout.stackBreakpoint - 0.01] {
            XCTAssertEqual(HomeChartsLayout.activityWidth(for: stackedWidth), stackedWidth)
            XCTAssertEqual(HomeChartsLayout.heatmapWidth(for: stackedWidth), stackedWidth)
        }

        let buckets = daily("2025-01-01", "2025-01-30")
        for width in [HomeChartsLayout.stackBreakpoint, typicalLaptopWidth, wideWidth] {
            let activity = HomeChartsLayout.activityWidth(for: width)
            let heatmap = HomeChartsLayout.heatmapWidth(for: width)
            XCTAssertEqual(activity + HomeChartsLayout.gutter + heatmap, width, accuracy: 0.001)
            XCTAssertEqual(activity / (activity + heatmap), HomeChartsLayout.activityWidthRatio, accuracy: 0.001)
            let share = activity / width
            XCTAssertGreaterThanOrEqual(share, 0.64)
            XCTAssertLessThanOrEqual(share, 0.67)
            XCTAssertGreaterThanOrEqual(heatmap, HomeChartsLayout.minimumSideBySideHeatmapWidth)

            let grid = heatmap - HomeChartsLayout.heatmapLabelInset
            let cellWidth = (grid - HomeChartsLayout.heatmapCellGap * HomeChartsLayout.cellGapsPerDay) / HomeChartsLayout.cellsPerDay
            XCTAssertGreaterThanOrEqual(cellWidth, HomeChartsLayout.minimumHeatmapCellWidth)

            let plotWidth = activity - HomeChartsLayout.activityHorizontalInsets
            XCTAssertGreaterThanOrEqual(plotWidth, HomeChartsLayout.minimumActivityPlotWidth)
            assertLabels(make(buckets, width: plotWidth))
        }
    }
}
