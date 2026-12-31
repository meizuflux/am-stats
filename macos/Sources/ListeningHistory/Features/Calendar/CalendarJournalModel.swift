import AppKit
import Foundation


struct CalendarIntensityMetrics: Sendable, Equatable {
    let rawIntensity: Float     // ms / maxMs (0..1)
    let logPercentile: Float    // calibrated blend of magnitude and percentile rank (0..1)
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
        // Peak/marathon days: top ~5% (or >= 88% of max when sample is small) with at least 30 min so tiny fixtures still highlight authentically.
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
        let ratioVsP95 = min(1.0, max(0.0, Double(milliseconds) / Double(p95Milliseconds)))
        let magNorm = pow(ratioVsP95, 0.82)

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


enum CalendarDayCoverage: Equatable, Sendable {
    case observed
    case confirmedZero
    case unverifiedGap
    case outsideObservedRange
    case unknown
}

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
    let coverage: CalendarDayCoverage

    init(
        date: CivilDate,
        dayNumber: Int,
        iso: String,
        tooltip: String,
        milliseconds: Int64,
        inRange: Bool,
        isGapStretch: Bool,
        isPeakDay: Bool,
        isWeekend: Bool,
        rawIntensity: Float,
        logPercentile: Float,
        seed: Float,
        coverage: CalendarDayCoverage = .unknown
    ) {
        self.date = date
        self.dayNumber = dayNumber
        self.iso = iso
        self.tooltip = tooltip
        self.milliseconds = milliseconds
        self.inRange = inRange
        self.isGapStretch = isGapStretch
        self.isPeakDay = isPeakDay
        self.isWeekend = isWeekend
        self.rawIntensity = rawIntensity
        self.logPercentile = logPercentile
        self.seed = seed
        self.coverage = coverage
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
    let quietWeekRows: [Int]
    /// Set form of `quietWeekRows`, derived once in `init` from `quietWeekRows`.
    /// Months are immutable values, so this set travels with its month and can
    /// never be stale for new data: per-frame rendering does set lookups only,
    /// with no per-frame `Set(month.quietWeekRows)` allocation.
    let quietWeekRowSet: Set<Int>

    init(
        year: Int,
        month: Int,
        title: String,
        shortTitle: String,
        startDayNumber: Int,
        endDayNumber: Int,
        firstMondayWeekday: Int,
        totalMilliseconds: Int64,
        activeDays: Int,
        gapDayCount: Int,
        peakDayISO: String?,
        peakMilliseconds: Int64,
        days: [CalendarJournalDay],
        quietWeekRows: [Int]
    ) {
        self.year = year
        self.month = month
        self.title = title
        self.shortTitle = shortTitle
        self.startDayNumber = startDayNumber
        self.endDayNumber = endDayNumber
        self.firstMondayWeekday = firstMondayWeekday
        self.totalMilliseconds = totalMilliseconds
        self.activeDays = activeDays
        self.gapDayCount = gapDayCount
        self.peakDayISO = peakDayISO
        self.peakMilliseconds = peakMilliseconds
        self.days = days
        self.quietWeekRows = quietWeekRows
        self.quietWeekRowSet = Set(quietWeekRows)
    }

    var id: Int { year * 100 + month }
    var rowCount: Int { max(1, (firstMondayWeekday + days.count + 6) / 7) }
    var isInRange: Bool { days.contains(where: \.inRange) }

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

    /// Identifies days belonging to contiguous confirmed zero-listening runs of at least `thresholdDays` inside `validRange`.
    /// Absent days are treated as unknown/unverified unless explicitly marked `.confirmedZero` (or present as `0` when no
    /// coverage map is supplied), never certifying silence from missing observations.
    static func computeGapDays(
        dailyTotals: [Int: Int64],
        validRange: ClosedRange<Int>,
        thresholdDays: Int = 14,
        coverageByDay: [Int: CalendarDayCoverage]? = nil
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
            let isConfirmedZero: Bool
            if let coverageByDay {
                let state = coverageByDay[day] ?? .unknown
                isConfirmedZero = (state == .confirmedZero) && ((dailyTotals[day] ?? 0) <= 0)
            } else if let ms = dailyTotals[day] {
                isConfirmedZero = ms <= 0
            } else {
                isConfirmedZero = false
            }
            if isConfirmedZero {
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
        trimEmptyGapMonths: Bool = false,
        coverageByDay: [Int: CalendarDayCoverage]? = nil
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
            thresholdDays: quietStretchThresholdDays,
            coverageByDay: coverageByDay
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
                    let dayCoverage: CalendarDayCoverage
                    if !inRange {
                        dayCoverage = .outsideObservedRange
                    } else if let explicit = coverageByDay?[num] {
                        dayCoverage = explicit
                    } else if let recorded = dailyTotals[num] {
                        dayCoverage = recorded > 0 ? .observed : .confirmedZero
                    } else {
                        dayCoverage = .unknown
                    }
                    let metrics = scale.metrics(for: ms)
                    let isGap = inRange && dayCoverage == .confirmedZero && gapSet.contains(num)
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
                        seed: seed,
                        coverage: dayCoverage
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


struct CalendarMonthLayout: Sendable, Equatable {
    let monthIndex: Int
    let frame: CGRect
    let headerFrame: CGRect
    let weekdayFrame: CGRect  // M T W T F S S row rect (.zero when collapsed empty)
    let gridFrame: CGRect     // day cell matrix rect (.zero when collapsed empty)
    let cellSize: CGSize
    let cellGap: CGFloat
    let cornerRadius: CGFloat
    let dayRects: [CGRect]    // parallel to month.days (empty when collapsed empty)
    let gapBandRects: [CGRect]
    let isCollapsedEmpty: Bool
}

/// The three overscan-expanded visible-month ranges the journal needs for one
/// (`scrollY`, `viewportHeight`) pair: Metal rendering (140), the CPU text
/// overlay (60), and accessibility (100).
struct CalendarVisibleMonthRanges: Sendable, Equatable {
    let overscan140: Range<Int>
    let overscan60: Range<Int>
    let overscan100: Range<Int>
}

struct CalendarJournalLayout: Sendable, Equatable {
    let contentWidth: CGFloat
    let contentHeight: CGFloat
    let columns: Int
    let rows: Int
    let monthLayouts: [CalendarMonthLayout]
    let stickyHeaderHeight: CGFloat

    static let empty = CalendarJournalLayout(
        contentWidth: 0,
        contentHeight: 0,
        columns: 1,
        rows: 0,
        monthLayouts: [],
        stickyHeaderHeight: 40
    )

    static func build(
        dataset: CalendarJournalDataset,
        width: CGFloat,
        horizontalPadding: CGFloat = 24,
        leadingInset: CGFloat = 0,
        trailingInset: CGFloat = 0,
        topPadding: CGFloat = 12,
        bottomPadding: CGFloat = 56
    ) -> CalendarJournalLayout {
        guard width > 0, !dataset.months.isEmpty else { return .empty }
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
            contentWidth: width,
            contentHeight: totalHeight,
            columns: 1,
            rows: dataset.months.count,
            monthLayouts: layouts,
            stickyHeaderHeight: headerH
        )
    }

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

    /// Computes all three overscan ranges from `visibleMonthIndices` in a
    /// single enumeration of `monthLayouts` instead of three separate scans.
    ///
    /// Equivalence: each returned range tracks exactly the same
    /// `frame.maxY >= minY && frame.minY <= maxY` predicate, over the same
    /// enumerated layouts, with the same lower/upper bounding bookkeeping as
    /// `visibleMonthIndices(scrollY:viewportHeight:overscan:)` instantiated
    /// with overscan 140, 60, and 100 respectively — hence identical results
    /// for every input, including empty layouts and layouts whose frames are
    /// not monotonic in `y` (where contiguous index expansion from a base
    /// range would not be valid). `visibleMonthIndices` is kept unchanged as
    /// the reference implementation.
    func visibleMonthRanges(scrollY: CGFloat, viewportHeight: CGFloat) -> CalendarVisibleMonthRanges {
        guard !monthLayouts.isEmpty else {
            return CalendarVisibleMonthRanges(overscan140: 0..<0, overscan60: 0..<0, overscan100: 0..<0)
        }
        let height = max(viewportHeight, 1)
        let minY140 = scrollY - 140
        let maxY140 = scrollY + height + 140
        let minY60 = scrollY - 60
        let maxY60 = scrollY + height + 60
        let minY100 = scrollY - 100
        let maxY100 = scrollY + height + 100
        var lower140 = monthLayouts.count
        var upper140 = 0
        var lower60 = monthLayouts.count
        var upper60 = 0
        var lower100 = monthLayouts.count
        var upper100 = 0
        for (i, layout) in monthLayouts.enumerated() {
            if layout.frame.maxY >= minY140 && layout.frame.minY <= maxY140 {
                if i < lower140 { lower140 = i }
                if i + 1 > upper140 { upper140 = i + 1 }
            }
            if layout.frame.maxY >= minY60 && layout.frame.minY <= maxY60 {
                if i < lower60 { lower60 = i }
                if i + 1 > upper60 { upper60 = i + 1 }
            }
            if layout.frame.maxY >= minY100 && layout.frame.minY <= maxY100 {
                if i < lower100 { lower100 = i }
                if i + 1 > upper100 { upper100 = i + 1 }
            }
        }
        return CalendarVisibleMonthRanges(
            overscan140: lower140 < upper140 ? lower140..<upper140 : 0..<0,
            overscan60: lower60 < upper60 ? lower60..<upper60 : 0..<0,
            overscan100: lower100 < upper100 ? lower100..<upper100 : 0..<0
        )
    }

    struct StickyHeaderState: Sendable, Equatable {
        let monthIndex: Int
        let yOffset: CGFloat // 0 when pinned flush at top, negative when pushed upward by next month
    }

    func stickyHeader(forScrollY scrollY: CGFloat) -> StickyHeaderState? {
        guard !monthLayouts.isEmpty, scrollY > 4 else { return nil }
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
