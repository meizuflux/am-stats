import AppKit
import Foundation

// MARK: - View Mode

enum CalendarJournalMode: Int, CaseIterable, Sendable {
    case journal = 0
    case yearOverview = 1

    var title: String {
        switch self {
        case .journal: return "Journal"
        case .yearOverview: return "Year"
        }
    }
}

// MARK: - Log + Percentile Intensity Scale

struct CalendarIntensityMetrics: Sendable, Equatable {
    let rawIntensity: Float     // ms / maxMs (0..1)
    let logPercentile: Float    // calibrated blend of log1p(ms) and percentile rank (0..1)
    let isPeakDay: Bool
}

struct CalendarIntensityScale: Sendable, Equatable {
    let maxMilliseconds: Int64
    let p95Milliseconds: Int64
    let peakThresholdMilliseconds: Int64
    private let sortedActive: [Int64]

    static let empty = CalendarIntensityScale(
        maxMilliseconds: 0,
        p95Milliseconds: 0,
        peakThresholdMilliseconds: Int64.max,
        sortedActive: []
    )

    static func build(from totals: [Int: Int64], in validRange: ClosedRange<Int>? = nil) -> CalendarIntensityScale {
        var active: [Int64] = []
        active.reserveCapacity(totals.count)
        for (day, ms) in totals where ms > 0 {
            if let validRange, !validRange.contains(day) { continue }
            active.append(ms)
        }
        guard !active.isEmpty else { return .empty }
        active.sort()
        let maxMs = active[active.count - 1]
        let p95Index = min(active.count - 1, max(0, Int((Double(active.count - 1) * 0.95).rounded(.toNearestOrAwayFromZero))))
        let p95Ms = max(1, active[p95Index])
        // Peak/marathon days: top ~5% (or >= 92% of p95 when sample is small) with at least 30 min so tiny fixtures still highlight authentically.
        let peakFloor: Int64 = active.count >= 20 ? p95Ms : max(1_800_000, Int64(Double(maxMs) * 0.88))
        let threshold = min(maxMs, peakFloor)
        return CalendarIntensityScale(
            maxMilliseconds: maxMs,
            p95Milliseconds: p95Ms,
            peakThresholdMilliseconds: threshold,
            sortedActive: active
        )
    }

    func metrics(for milliseconds: Int64) -> CalendarIntensityMetrics {
        guard milliseconds > 0, maxMilliseconds > 0, !sortedActive.isEmpty else {
            return CalendarIntensityMetrics(rawIntensity: 0, logPercentile: 0, isPeakDay: false)
        }
        let raw = Float(min(1.0, max(0.0, Double(milliseconds) / Double(maxMilliseconds))))
        // Power-scaled magnitude against p95 keeps typical listening days in calm deep burgundy
        // while reserving the top vivid coral stops for genuinely exceptional days.
        let ratioVsP95 = min(1.0, max(0.0, Double(milliseconds) / Double(p95Milliseconds)))
        let magNorm = pow(ratioVsP95, 0.82)

        // Binary search for percentile rank among active days.
        var low = 0
        var high = sortedActive.count
        while low < high {
            let mid = (low + high) / 2
            if sortedActive[mid] <= milliseconds {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let pct = Double(low) / Double(sortedActive.count)
        let blended = Float(min(1.0, max(0.0, 0.62 * magNorm + 0.38 * pct)))
        let isPeak = milliseconds >= peakThresholdMilliseconds && milliseconds > 0
        return CalendarIntensityMetrics(rawIntensity: raw, logPercentile: blended, isPeakDay: isPeak)
    }
}

// MARK: - Domain Model

struct CalendarJournalDay: Sendable, Equatable {
    let date: CivilDate
    let dayNumber: Int
    let iso: String
    let tooltip: String
    let milliseconds: Int64
    let inRange: Bool
    let isGapStretch: Bool
    let isPeakDay: Bool
    let isWeekend: Bool
    let rawIntensity: Float
    let logPercentile: Float
    let seed: Float

    /// Monday = 0 ... Sunday = 6 (derived from CivilDate's Thursday-0 epoch index).
    var mondayWeekdayIndex: Int {
        (date.weekdayIndex + 3) % 7
    }
}

struct CalendarJournalMonth: Sendable, Equatable, Identifiable {
    let year: Int
    let month: Int // 1...12
    let title: String
    let shortTitle: String
    let startDayNumber: Int
    let endDayNumber: Int
    let firstMondayWeekday: Int // 0=Mon..6=Sun
    let totalMilliseconds: Int64
    let activeDays: Int
    let gapDayCount: Int
    let peakDayISO: String?
    let peakMilliseconds: Int64
    let days: [CalendarJournalDay]
    /// 0-based row indices (within this month's calendar grid) where every in-range day is part of a multi-week quiet stretch.
    let quietWeekRows: [Int]

    var id: Int { year * 100 + month }
    var rowCount: Int { max(1, (firstMondayWeekday + days.count + 6) / 7) }
    var isInRange: Bool { days.contains(where: \.inRange) }

    func overviewTitle(includeYear: Bool) -> String {
        includeYear ? "\(shortTitle) \(year)" : shortTitle
    }

    func day(matchingISO iso: String) -> CalendarJournalDay? {
        days.first { $0.iso == iso }
    }
}

struct CalendarJournalDataset: Sendable, Equatable {
    let years: [Int]
    let validRange: ClosedRange<Int>
    let months: [CalendarJournalMonth]
    let scale: CalendarIntensityScale
    let artistName: String?
    let quietStretchThresholdDays: Int
    let totalGapDays: Int
    let activeDaysCount: Int
    let peakDayISO: String?
    let peakMilliseconds: Int64

    static let empty = CalendarJournalDataset(
        years: [],
        validRange: 0...0,
        months: [],
        scale: .empty,
        artistName: nil,
        quietStretchThresholdDays: 14,
        totalGapDays: 0,
        activeDaysCount: 0,
        peakDayISO: nil,
        peakMilliseconds: 0
    )

    static let mondayWeekdaySymbols = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    static let mondayShortSymbols = ["M", "T", "W", "T", "F", "S", "S"]

    static func daysInMonth(year: Int, month: Int) -> Int {
        let nextYear = month == 12 ? year + 1 : year
        let nextMonth = month == 12 ? 1 : month + 1
        return CivilDate(year: nextYear, month: nextMonth, day: 1).dayNumber
            - CivilDate(year: year, month: month, day: 1).dayNumber
    }

    static func fullMonthName(_ month: Int) -> String {
        switch month {
        case 1: return "January"
        case 2: return "February"
        case 3: return "March"
        case 4: return "April"
        case 5: return "May"
        case 6: return "June"
        case 7: return "July"
        case 8: return "August"
        case 9: return "September"
        case 10: return "October"
        case 11: return "November"
        case 12: return "December"
        default: return ""
        }
    }

    /// Identifies days belonging to contiguous zero-listening runs of at least `thresholdDays` inside `validRange`.
    static func computeGapDays(
        dailyTotals: [Int: Int64],
        validRange: ClosedRange<Int>,
        thresholdDays: Int = 14
    ) -> Set<Int> {
        guard validRange.lowerBound <= validRange.upperBound, thresholdDays > 0 else { return [] }
        var gapDays = Set<Int>()
        var runStart: Int?
        var runLength = 0

        func flush(endingAt end: Int) {
            guard let start = runStart, runLength >= thresholdDays else { return }
            for day in start...end {
                gapDays.insert(day)
            }
        }

        for day in validRange {
            let ms = dailyTotals[day] ?? 0
            if ms <= 0 {
                if runStart == nil { runStart = day }
                runLength += 1
            } else {
                if runLength > 0 { flush(endingAt: day - 1) }
                runStart = nil
                runLength = 0
            }
        }
        if runLength > 0 { flush(endingAt: validRange.upperBound) }
        return gapDays
    }

    static func build(
        years: [Int],
        dailyTotals: [Int: Int64],
        validRange: ClosedRange<Int>,
        artistName: String? = nil,
        quietStretchThresholdDays: Int = 14,
        scaleOverride: CalendarIntensityScale? = nil,
        descendingMonths: Bool = false,
        includeOutsideSpanMonths: Bool = true,
        trimEmptyGapMonths: Bool = false
    ) -> CalendarJournalDataset {
        guard !years.isEmpty, validRange.lowerBound <= validRange.upperBound else {
            return .empty
        }
        let sortedYears = Array(Set(years)).sorted()
        let yearSet = Set(sortedYears)
        let scale = scaleOverride ?? CalendarIntensityScale.build(from: dailyTotals, in: validRange)
        let gapSet = computeGapDays(
            dailyTotals: dailyTotals,
            validRange: validRange,
            thresholdDays: quietStretchThresholdDays
        )

        var months: [CalendarJournalMonth] = []
        months.reserveCapacity(sortedYears.count * 12)
        var globalPeakISO: String?
        var globalPeakMs: Int64 = 0
        var totalActive = 0
        var totalGaps = 0

        let yearOrder = descendingMonths ? sortedYears.reversed() : sortedYears
        for year in yearOrder {
            let monthNumbers = descendingMonths ? Array((1...12).reversed()) : Array(1...12)
            var yearMonths: [CalendarJournalMonth] = []
            yearMonths.reserveCapacity(12)
            for month in monthNumbers {
                let count = daysInMonth(year: year, month: month)
                let firstDate = CivilDate(year: year, month: month, day: 1)
                let startNum = firstDate.dayNumber
                let endNum = startNum + count - 1
                if !includeOutsideSpanMonths && (endNum < validRange.lowerBound || startNum > validRange.upperBound) {
                    continue
                }
                let firstMonIdx = (firstDate.weekdayIndex + 3) % 7

                var days: [CalendarJournalDay] = []
                days.reserveCapacity(count)
                var monthTotal: Int64 = 0
                var monthActive = 0
                var monthGapCount = 0
                var monthPeakISO: String?
                var monthPeakMs: Int64 = 0

                let rowCount = max(1, (firstMonIdx + count + 6) / 7)
                var rowInRangeCounts = Array(repeating: 0, count: rowCount)
                var rowGapCounts = Array(repeating: 0, count: rowCount)

                for d in 1...count {
                    let civil = CivilDate(year: year, month: month, day: d)
                    let num = civil.dayNumber
                    let inRange = validRange.contains(num)
                    let ms = inRange ? max(0, dailyTotals[num] ?? 0) : 0
                    let metrics = scale.metrics(for: ms)
                    let isGap = inRange && ms <= 0 && gapSet.contains(num)
                    let monIdx = (civil.weekdayIndex + 3) % 7
                    let isWeekend = monIdx >= 5
                    // Deterministic pseudo-random grain seed per day (zero runtime randomness).
                    let seedHash = Theme.stableHash(civil.isoString)
                    let seed = Float(seedHash & 0xFFFF) / 65535.0

                    if inRange {
                        monthTotal += ms
                        if ms > 0 {
                            monthActive += 1
                            totalActive += 1
                            if ms > monthPeakMs {
                                monthPeakMs = ms
                                monthPeakISO = civil.isoString
                            }
                            if ms > globalPeakMs {
                                globalPeakMs = ms
                                globalPeakISO = civil.isoString
                            }
                        }
                        if isGap {
                            monthGapCount += 1
                            totalGaps += 1
                        }
                        let row = (firstMonIdx + d - 1) / 7
                        rowInRangeCounts[row] += 1
                        if isGap { rowGapCounts[row] += 1 }
                    }

                    days.append(CalendarJournalDay(
                        date: civil,
                        dayNumber: num,
                        iso: civil.isoString,
                        tooltip: civil.tooltipLabel,
                        milliseconds: ms,
                        inRange: inRange,
                        isGapStretch: isGap,
                        isPeakDay: inRange && metrics.isPeakDay,
                        isWeekend: isWeekend,
                        rawIntensity: metrics.rawIntensity,
                        logPercentile: metrics.logPercentile,
                        seed: seed
                    ))
                }

                var quietRows: [Int] = []
                for row in 0..<rowCount {
                    if rowInRangeCounts[row] >= 5 && rowGapCounts[row] == rowInRangeCounts[row] {
                        quietRows.append(row)
                    }
                }

                yearMonths.append(CalendarJournalMonth(
                    year: year,
                    month: month,
                    title: "\(fullMonthName(month)) \(year)",
                    shortTitle: CivilDate.monthNames[month - 1],
                    startDayNumber: startNum,
                    endDayNumber: endNum,
                    firstMondayWeekday: firstMonIdx,
                    totalMilliseconds: monthTotal,
                    activeDays: monthActive,
                    gapDayCount: monthGapCount,
                    peakDayISO: monthPeakISO,
                    peakMilliseconds: monthPeakMs,
                    days: days,
                    quietWeekRows: quietRows
                ))
            }

            // When bridging multi-year gaps (e.g. sparse 2017 -> 2021), trim empty months adjacent to missing years
            // so users don't scroll through blank zero-data stretches before/after isolated historical plays.
            if trimEmptyGapMonths && sortedYears.count > 1 {
                let activeMonthNumbers = yearMonths.filter { $0.totalMilliseconds > 0 }.map(\.month)
                if let minActiveM = activeMonthNumbers.min(), let maxActiveM = activeMonthNumbers.max() {
                    let hasPrevYear = yearSet.contains(year - 1)
                    let hasNextYear = yearSet.contains(year + 1)
                    yearMonths.removeAll { m in
                        guard m.totalMilliseconds == 0 else { return false }
                        if !hasPrevYear && m.month < minActiveM { return true }
                        if !hasNextYear && m.month > maxActiveM { return true }
                        return false
                    }
                }
            }
            months.append(contentsOf: yearMonths)
        }

        return CalendarJournalDataset(
            years: sortedYears,
            validRange: validRange,
            months: months,
            scale: scale,
            artistName: artistName,
            quietStretchThresholdDays: quietStretchThresholdDays,
            totalGapDays: totalGaps,
            activeDaysCount: totalActive,
            peakDayISO: globalPeakISO,
            peakMilliseconds: globalPeakMs
        )
    }

    func day(forDayNumber dayNumber: Int) -> CalendarJournalDay? {
        for month in months where dayNumber >= month.startDayNumber && dayNumber <= month.endDayNumber {
            let offset = dayNumber - month.startDayNumber
            if month.days.indices.contains(offset) {
                return month.days[offset]
            }
        }
        return nil
    }

    func day(forISO iso: String) -> CalendarJournalDay? {
        guard let civil = CivilDate.parseISO(iso) else { return nil }
        return day(forDayNumber: civil.dayNumber)
    }

    func monthIndex(year: Int, month: Int) -> Int? {
        months.firstIndex { $0.year == year && $0.month == month }
    }

    /// Finds the nearest in-range active day (`milliseconds > 0`) strictly before (`direction < 0`)
    /// or strictly after (`direction > 0`) `iso` within the displayed dataset.
    func adjacentActiveDayISO(from iso: String, direction: Int) -> String? {
        guard direction != 0, let origin = CivilDate.parseISO(iso)?.dayNumber else { return nil }
        var bestDayNumber: Int?
        var bestISO: String?
        for month in months {
            for day in month.days where day.inRange && day.milliseconds > 0 {
                if direction < 0 {
                    if day.dayNumber < origin, bestDayNumber == nil || day.dayNumber > bestDayNumber! {
                        bestDayNumber = day.dayNumber
                        bestISO = day.iso
                    }
                } else {
                    if day.dayNumber > origin, bestDayNumber == nil || day.dayNumber < bestDayNumber! {
                        bestDayNumber = day.dayNumber
                        bestISO = day.iso
                    }
                }
            }
        }
        return bestISO
    }

    /// Computes total listening milliseconds per calendar year within `validRange`.
    static func yearTotals(
        from dailyTotals: [Int: Int64],
        years: [Int],
        validRange: ClosedRange<Int>
    ) -> [Int: Int64] {
        var totals: [Int: Int64] = Dictionary(uniqueKeysWithValues: years.map { ($0, 0) })
        guard validRange.lowerBound <= validRange.upperBound else { return totals }
        for (dayNum, ms) in dailyTotals where ms > 0 && validRange.contains(dayNum) {
            let year = CivilDate.fromDayNumber(dayNum).year
            if totals[year] != nil {
                totals[year] = SafeMath.saturatingAdd(totals[year] ?? 0, ms)
            }
        }
        return totals
    }
}

// MARK: - Pure Virtualized Layout Calculator

struct CalendarYearHeaderLayout: Sendable, Equatable {
    let year: Int
    let frame: CGRect
    let totalMilliseconds: Int64
    let activeDays: Int
}

struct CalendarMonthLayout: Sendable, Equatable {
    let monthIndex: Int
    let frame: CGRect         // full month section rect in document coordinates
    let headerFrame: CGRect   // title/summary header rect
    let weekdayFrame: CGRect  // M T W T F S S row rect (.zero when collapsed empty)
    let gridFrame: CGRect     // day cell matrix rect (.zero when collapsed empty)
    let cellSize: CGSize
    let cellGap: CGFloat
    let cornerRadius: CGFloat
    let dayRects: [CGRect]    // parallel to month.days (empty when collapsed empty)
    let gapBandRects: [CGRect]
    let isCollapsedEmpty: Bool
}

struct CalendarJournalLayout: Sendable, Equatable {
    let mode: CalendarJournalMode
    let contentWidth: CGFloat
    let contentHeight: CGFloat
    let columns: Int
    let rows: Int
    let monthLayouts: [CalendarMonthLayout]
    let yearHeaderLayouts: [CalendarYearHeaderLayout]
    let stickyHeaderHeight: CGFloat

    static let empty = CalendarJournalLayout(
        mode: .journal,
        contentWidth: 0,
        contentHeight: 0,
        columns: 1,
        rows: 0,
        monthLayouts: [],
        yearHeaderLayouts: [],
        stickyHeaderHeight: 40
    )

    static let overviewFourColumnBreakpoint: CGFloat = 820

    static func build(
        dataset: CalendarJournalDataset,
        mode: CalendarJournalMode,
        width: CGFloat,
        horizontalPadding: CGFloat = 24,
        leadingInset: CGFloat = 0,
        trailingInset: CGFloat = 0,
        topPadding: CGFloat = 12,
        bottomPadding: CGFloat = 32
    ) -> CalendarJournalLayout {
        guard width > 0, !dataset.months.isEmpty else { return .empty }
        switch mode {
        case .journal:
            return buildJournal(
                dataset: dataset,
                width: width,
                horizontalPadding: horizontalPadding,
                leadingInset: leadingInset,
                trailingInset: trailingInset,
                topPadding: topPadding,
                bottomPadding: bottomPadding
            )
        case .yearOverview:
            return buildYearOverview(
                dataset: dataset,
                width: width,
                horizontalPadding: horizontalPadding,
                leadingInset: leadingInset,
                trailingInset: trailingInset,
                topPadding: topPadding,
                bottomPadding: bottomPadding
            )
        }
    }

    private static func buildJournal(
        dataset: CalendarJournalDataset,
        width: CGFloat,
        horizontalPadding: CGFloat,
        leadingInset: CGFloat,
        trailingInset: CGFloat,
        topPadding: CGFloat,
        bottomPadding: CGFloat
    ) -> CalendarJournalLayout {
        let minLeft = max(horizontalPadding, leadingInset)
        let minRight = max(horizontalPadding, trailingInset)
        let symmetricMargin = max(minLeft, minRight)
        // Center symmetrically in the viewport when space permits; fall back to exact dock clearance on tight widths.
        let useSymmetric = (width - symmetricMargin * 2) >= 540
        let leftBound = useSymmetric ? symmetricMargin : minLeft
        let rightBound = useSymmetric ? symmetricMargin : minRight
        let usableWidth = max(240, width - leftBound - rightBound)
        // Cap readable journal width so day cells stay physical and proportioned on ultrawide displays.
        let columnWidth = min(usableWidth, 840)
        let originX = leftBound + floor((usableWidth - columnWidth) * 0.5)
        let headerH: CGFloat = 34
        let weekdayH: CGFloat = 18
        let cellGap: CGFloat = 7
        let cellW = floor((columnWidth - cellGap * 6) / 7)
        let cellH = min(58, max(40, floor(cellW * 0.56)))
        let cornerR: CGFloat = 7.5
        let monthGap: CGFloat = 32
        let collapsedMonthGap: CGFloat = 18
        let collapsedSubtitleH: CGFloat = 20

        var cursorY = max(topPadding, 16)
        var lastGap: CGFloat = 0
        var layouts: [CalendarMonthLayout] = []
        layouts.reserveCapacity(dataset.months.count)

        for (index, month) in dataset.months.enumerated() {
            let gridW = cellW * 7 + cellGap * 6
            let gridX = originX + floor((columnWidth - gridW) * 0.5)
            let headerFrame = CGRect(x: gridX, y: cursorY, width: gridW, height: headerH)

            // Entirely empty months collapse cleanly into title + "No data" subtitle without drawing a full blank grid.
            if month.totalMilliseconds <= 0 {
                let sectionFrame = CGRect(x: gridX, y: cursorY, width: gridW, height: headerH + collapsedSubtitleH)
                layouts.append(CalendarMonthLayout(
                    monthIndex: index,
                    frame: sectionFrame,
                    headerFrame: headerFrame,
                    weekdayFrame: .zero,
                    gridFrame: .zero,
                    cellSize: .zero,
                    cellGap: cellGap,
                    cornerRadius: cornerR,
                    dayRects: [],
                    gapBandRects: [],
                    isCollapsedEmpty: true
                ))
                cursorY = sectionFrame.maxY + collapsedMonthGap
                lastGap = collapsedMonthGap
                continue
            }

            let rowCount = month.rowCount
            let weekdayFrame = CGRect(x: gridX, y: headerFrame.maxY + 4, width: gridW, height: weekdayH)
            let gridY = weekdayFrame.maxY + 6
            let gridH = CGFloat(rowCount) * cellH + CGFloat(max(0, rowCount - 1)) * cellGap
            let gridFrame = CGRect(x: gridX, y: gridY, width: gridW, height: gridH)
            let sectionFrame = CGRect(x: gridX, y: cursorY, width: gridW, height: gridFrame.maxY - cursorY)

            var dayRects: [CGRect] = []
            dayRects.reserveCapacity(month.days.count)
            for (dIdx, _) in month.days.enumerated() {
                let slot = month.firstMondayWeekday + dIdx
                let col = slot % 7
                let row = slot / 7
                let x = gridX + CGFloat(col) * (cellW + cellGap)
                let y = gridY + CGFloat(row) * (cellH + cellGap)
                dayRects.append(CGRect(x: x, y: y, width: cellW, height: cellH))
            }

            let gapBands: [CGRect] = month.quietWeekRows.map { row in
                let y = gridY + CGFloat(row) * (cellH + cellGap) - 1
                return CGRect(x: gridX - 2, y: y, width: gridW + 4, height: cellH + 2)
            }

            layouts.append(CalendarMonthLayout(
                monthIndex: index,
                frame: sectionFrame,
                headerFrame: headerFrame,
                weekdayFrame: weekdayFrame,
                gridFrame: gridFrame,
                cellSize: CGSize(width: cellW, height: cellH),
                cellGap: cellGap,
                cornerRadius: cornerR,
                dayRects: dayRects,
                gapBandRects: gapBands,
                isCollapsedEmpty: false
            ))
            cursorY = sectionFrame.maxY + monthGap
            lastGap = monthGap
        }

        let totalHeight = max(cursorY - lastGap + bottomPadding, topPadding + bottomPadding)
        return CalendarJournalLayout(
            mode: .journal,
            contentWidth: width,
            contentHeight: totalHeight,
            columns: 1,
            rows: dataset.months.count,
            monthLayouts: layouts,
            yearHeaderLayouts: [],
            stickyHeaderHeight: headerH
        )
    }

    private static func buildYearOverview(
        dataset: CalendarJournalDataset,
        width: CGFloat,
        horizontalPadding: CGFloat,
        leadingInset: CGFloat,
        trailingInset: CGFloat,
        topPadding: CGFloat,
        bottomPadding: CGFloat
    ) -> CalendarJournalLayout {
        let minLeft = max(horizontalPadding, leadingInset)
        let minRight = max(horizontalPadding, trailingInset)
        let symmetricMargin = max(minLeft, minRight)
        let useSymmetric = (width - symmetricMargin * 2) >= 620
        let leftBound = useSymmetric ? symmetricMargin : minLeft
        let rightBound = useSymmetric ? symmetricMargin : minRight
        let usableW = max(240, width - leftBound - rightBound)
        // Responsive 4×3 when wide, 3×4 when narrower.
        let effectiveWidth = usableW + horizontalPadding * 2
        let cols = effectiveWidth >= overviewFourColumnBreakpoint ? 4 : 3
        let count = dataset.months.count
        let colGap: CGFloat = 18
        let rowGap: CGFloat = 20
        let cardW = floor((usableW - colGap * CGFloat(cols - 1)) / CGFloat(cols))
        let cardPadX: CGFloat = 12
        let headerH: CGFloat = 24
        let weekdayH: CGFloat = 15
        let cellGap: CGFloat = 3.5
        let gridW = max(70, cardW - cardPadX * 2)
        let cellW = floor((gridW - cellGap * 6) / 7)
        let cellH = min(28, max(16, cellW))
        let actualGridW = cellW * 7 + cellGap * 6
        let cornerR: CGFloat = 4.5
        let cardBottomPad: CGFloat = 12
        let fixedRows = 6 // uniform card height across all 12 months
        let gridH = CGFloat(fixedRows) * cellH + CGFloat(fixedRows - 1) * cellGap
        let cardH = 8 + headerH + 2 + weekdayH + 4 + gridH + cardBottomPad

        let totalGridW = cardW * CGFloat(cols) + colGap * CGFloat(cols - 1)
        let originX = leftBound + floor((usableW - totalGridW) * 0.5)
        let groupByYear = dataset.years.count > 1
        let yearHeaderH: CGFloat = 34
        let yearHeaderGap: CGFloat = 10
        let yearSectionGap: CGFloat = 28

        var layouts: [CalendarMonthLayout] = []
        layouts.reserveCapacity(count)
        var yearHeaders: [CalendarYearHeaderLayout] = []

        // Partition months into contiguous year groups preserving dataset order.
        var groups: [(year: Int, indices: [Int])] = []
        for (index, month) in dataset.months.enumerated() {
            if let last = groups.last, last.year == month.year {
                groups[groups.count - 1].indices.append(index)
            } else {
                groups.append((month.year, [index]))
            }
        }

        var cursorY = topPadding
        var totalRows = 0

        for (groupIdx, group) in groups.enumerated() {
            if groupIdx > 0 {
                cursorY += yearSectionGap
            }
            if groupByYear {
                var yearTotal: Int64 = 0
                var yearActive = 0
                for idx in group.indices {
                    yearTotal = SafeMath.saturatingAdd(yearTotal, dataset.months[idx].totalMilliseconds)
                    yearActive += dataset.months[idx].activeDays
                }
                yearHeaders.append(CalendarYearHeaderLayout(
                    year: group.year,
                    frame: CGRect(x: originX, y: cursorY, width: totalGridW, height: yearHeaderH),
                    totalMilliseconds: yearTotal,
                    activeDays: yearActive
                ))
                cursorY += yearHeaderH + yearHeaderGap
            }

            let groupRows = max(1, (group.indices.count + cols - 1) / cols)
            // Place each year's overview cards Jan -> Dec left-to-right even when the journal stream is reverse-time,
            // while keeping `layouts` parallel to `dataset.months`.
            let orderedIndices = group.indices.sorted { dataset.months[$0].month < dataset.months[$1].month }
            let visualPosByMonthIndex = Dictionary(uniqueKeysWithValues: orderedIndices.enumerated().map { ($1, $0) })
            for monthIndex in group.indices {
                let localIdx = visualPosByMonthIndex[monthIndex] ?? 0
                let month = dataset.months[monthIndex]
                let colIdx = localIdx % cols
                let rowIdx = localIdx / cols
                let cardX = originX + CGFloat(colIdx) * (cardW + colGap)
                let cardY = cursorY + CGFloat(rowIdx) * (cardH + rowGap)
                let gx = cardX + floor((cardW - actualGridW) * 0.5)
                let headerFrame = CGRect(x: gx, y: cardY + 8, width: actualGridW, height: headerH)
                let weekdayFrame = CGRect(x: gx, y: headerFrame.maxY + 2, width: actualGridW, height: weekdayH)
                let gridY = weekdayFrame.maxY + 4
                let gridFrame = CGRect(x: gx, y: gridY, width: actualGridW, height: gridH)
                let sectionFrame = CGRect(x: cardX, y: cardY, width: cardW, height: cardH)
                let isEmpty = month.totalMilliseconds <= 0

                if isEmpty {
                    layouts.append(CalendarMonthLayout(
                        monthIndex: monthIndex,
                        frame: sectionFrame,
                        headerFrame: headerFrame,
                        weekdayFrame: .zero,
                        gridFrame: .zero,
                        cellSize: .zero,
                        cellGap: cellGap,
                        cornerRadius: cornerR,
                        dayRects: [],
                        gapBandRects: [],
                        isCollapsedEmpty: true
                    ))
                    continue
                }

                var dayRects: [CGRect] = []
                dayRects.reserveCapacity(month.days.count)
                for (dIdx, _) in month.days.enumerated() {
                    let slot = month.firstMondayWeekday + dIdx
                    let c = slot % 7
                    let r = slot / 7
                    let x = gx + CGFloat(c) * (cellW + cellGap)
                    let y = gridY + CGFloat(r) * (cellH + cellGap)
                    dayRects.append(CGRect(x: x, y: y, width: cellW, height: cellH))
                }

                let gapBands: [CGRect] = month.quietWeekRows.map { r in
                    let y = gridY + CGFloat(r) * (cellH + cellGap) - 0.5
                    return CGRect(x: gx - 1, y: y, width: actualGridW + 2, height: cellH + 1)
                }

                layouts.append(CalendarMonthLayout(
                    monthIndex: monthIndex,
                    frame: sectionFrame,
                    headerFrame: headerFrame,
                    weekdayFrame: weekdayFrame,
                    gridFrame: gridFrame,
                    cellSize: CGSize(width: cellW, height: cellH),
                    cellGap: cellGap,
                    cornerRadius: cornerR,
                    dayRects: dayRects,
                    gapBandRects: gapBands,
                    isCollapsedEmpty: false
                ))
            }

            cursorY += CGFloat(groupRows) * cardH + CGFloat(max(0, groupRows - 1)) * rowGap
            totalRows += groupRows
        }

        let totalHeight = cursorY + bottomPadding
        return CalendarJournalLayout(
            mode: .yearOverview,
            contentWidth: width,
            contentHeight: totalHeight,
            columns: cols,
            rows: totalRows,
            monthLayouts: layouts,
            yearHeaderLayouts: yearHeaders,
            stickyHeaderHeight: 0
        )
    }

    /// Returns indices of months overlapping `[scrollY - overscan, scrollY + viewportHeight + overscan]`.
    func visibleMonthIndices(scrollY: CGFloat, viewportHeight: CGFloat, overscan: CGFloat = 140) -> Range<Int> {
        guard !monthLayouts.isEmpty else { return 0..<0 }
        let minY = scrollY - overscan
        let maxY = scrollY + max(viewportHeight, 1) + overscan
        var lower = monthLayouts.count
        var upper = 0
        for (i, layout) in monthLayouts.enumerated() where layout.frame.maxY >= minY && layout.frame.minY <= maxY {
            if i < lower { lower = i }
            if i + 1 > upper { upper = i + 1 }
        }
        return lower < upper ? lower..<upper : 0..<0
    }

    struct StickyHeaderState: Sendable, Equatable {
        let monthIndex: Int
        let yOffset: CGFloat // 0 when pinned flush at top, negative when pushed upward by next month
    }

    /// Resolves which month header is pinned at the top of the journal viewport.
    func stickyHeader(forScrollY scrollY: CGFloat) -> StickyHeaderState? {
        guard mode == .journal, !monthLayouts.isEmpty, scrollY > 4 else { return nil }
        var activeIdx: Int?
        for layout in monthLayouts {
            if layout.frame.minY <= scrollY + 2 {
                activeIdx = layout.monthIndex
            } else {
                break
            }
        }
        guard let activeIdx else { return nil }
        let current = monthLayouts[activeIdx]
        if current.isCollapsedEmpty { return nil }
        var pushY: CGFloat = 0
        if activeIdx + 1 < monthLayouts.count {
            let next = monthLayouts[activeIdx + 1]
            let overlap = (scrollY + stickyHeaderHeight) - next.frame.minY
            if overlap > 0 {
                pushY = -min(stickyHeaderHeight, overlap)
            }
        }
        // Only show sticky bar once the real header has scrolled off the top edge.
        guard current.headerFrame.minY < scrollY else { return nil }
        return StickyHeaderState(monthIndex: activeIdx, yOffset: pushY)
    }

    /// Resolves the discrete index into `dataset.months` that best represents the viewport at `scrollY`.
    func activeMonthIndex(forScrollY scrollY: CGFloat, viewportHeight: CGFloat) -> Int? {
        guard !monthLayouts.isEmpty else { return nil }
        let maxScrollY = max(0, contentHeight - max(1, viewportHeight))
        if scrollY <= 4 {
            return monthLayouts.first?.monthIndex
        }
        if maxScrollY > 0 && scrollY >= maxScrollY - 8 {
            return monthLayouts.last?.monthIndex
        }
        let anchorY = scrollY + min(110, max(48, viewportHeight * 0.22))
        var bestIdx = monthLayouts[0].monthIndex
        var bestDist = CGFloat.greatestFiniteMagnitude
        for layout in monthLayouts {
            if anchorY >= layout.frame.minY && anchorY <= layout.frame.maxY {
                return layout.monthIndex
            }
            let centerDist = abs(layout.frame.midY - anchorY)
            if centerDist < bestDist {
                bestDist = centerDist
                bestIdx = layout.monthIndex
            }
        }
        return bestIdx
    }

    func yearHeaderFrame(forYear year: Int) -> CGRect? {
        yearHeaderLayouts.first(where: { $0.year == year })?.frame
    }

    func hitTestDay(at docPoint: CGPoint, in dataset: CalendarJournalDataset) -> (monthIndex: Int, dayIndex: Int, day: CalendarJournalDay)? {
        for layout in monthLayouts where layout.frame.insetBy(dx: -4, dy: -4).contains(docPoint) {
            guard dataset.months.indices.contains(layout.monthIndex) else { continue }
            let month = dataset.months[layout.monthIndex]
            for (dIdx, rect) in layout.dayRects.enumerated() where rect.insetBy(dx: -1.5, dy: -1.5).contains(docPoint) {
                return (layout.monthIndex, dIdx, month.days[dIdx])
            }
        }
        return nil
    }

    func hitTestMonthHeader(at docPoint: CGPoint) -> Int? {
        for layout in monthLayouts {
            if layout.headerFrame.insetBy(dx: -2, dy: -2).contains(docPoint) {
                return layout.monthIndex
            }
            if mode == .yearOverview && layout.frame.contains(docPoint) && !layout.gridFrame.contains(docPoint) {
                return layout.monthIndex
            }
        }
        return nil
    }

    func dayRect(forDayNumber dayNumber: Int, in dataset: CalendarJournalDataset) -> CGRect? {
        for layout in monthLayouts {
            guard dataset.months.indices.contains(layout.monthIndex) else { continue }
            let month = dataset.months[layout.monthIndex]
            if dayNumber >= month.startDayNumber && dayNumber <= month.endDayNumber {
                let offset = dayNumber - month.startDayNumber
                if layout.dayRects.indices.contains(offset) {
                    return layout.dayRects[offset]
                }
            }
        }
        return nil
    }
}

// MARK: - Interaction-Only Scroll Velocity Decay Tracker

struct CalendarVelocityTracker: Sendable, Equatable {
    static let restThreshold: Float = 0.004
    static let maxNormalizationSpeed: Double = 2400.0 // pts/sec -> velocity 1.0

    private(set) var velocity: Float = 0
    private var lastSampleTime: TimeInterval?

    var isActive: Bool {
        abs(velocity) >= Self.restThreshold
    }

    mutating func ingestScroll(deltaY: CGFloat, timestamp: TimeInterval) {
        let dt: Double
        if let prev = lastSampleTime {
            dt = max(0.004, min(0.12, timestamp - prev))
        } else {
            dt = 1.0 / 60.0
        }
        lastSampleTime = timestamp
        let rawSpeed = Double(deltaY) / dt
        let normalized = Float(max(-1.0, min(1.0, rawSpeed / Self.maxNormalizationSpeed)))
        // Smooth blend with impulse priority so quick flicks register immediately.
        velocity = velocity * 0.35 + normalized * 0.65
        if abs(velocity) < Self.restThreshold {
            velocity = 0
        }
    }

    /// Exponentially decays velocity toward zero. Returns `true` while still moving.
    @discardableResult
    mutating func decay(dt: TimeInterval) -> Bool {
        guard isActive else {
            velocity = 0
            lastSampleTime = nil
            return false
        }
        let clampedDt = max(0.001, min(0.1, dt))
        let factor = Float(exp(-9.5 * clampedDt))
        velocity *= factor
        if abs(velocity) < Self.restThreshold {
            velocity = 0
            lastSampleTime = nil
            return false
        }
        return true
    }

    mutating func reset() {
        velocity = 0
        lastSampleTime = nil
    }
}
