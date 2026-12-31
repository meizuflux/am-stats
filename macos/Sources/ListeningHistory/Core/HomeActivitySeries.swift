import Foundation


enum HomeActivityGranularity: String, Sendable, Equatable {
    case day
    case week
    case month
    case year

    var title: String {
        switch self {
        case .day: return "Daily"
        case .week: return "Weekly"
        case .month: return "Monthly"
        case .year: return "Yearly"
        }
    }
}

struct HomeActivityBucket: Sendable, Equatable {
    let key: String
    let isoStart: String
    let isoEnd: String
    let startDayNumber: Int
    let endDayNumber: Int
    let shortLabel: String
    let tooltipLabel: String
    let milliseconds: Int64
    let plays: Int64?
    let topArtist: String?
    let isGap: Bool

    var minutes: Double { Double(milliseconds) / 60_000.0 }
}

struct HomeActivitySeries: Sendable, Equatable {
    let granularity: HomeActivityGranularity
    let buckets: [HomeActivityBucket]
    let spanLabel: String
    let trimmedNote: String?
    let canTrimLeading: Bool
    let maxMilliseconds: Int64
    let yAxisMaxMinutes: Double
    let yAxisStepMinutes: Double
    let usesHoursAxis: Bool
    let firstDateLabel: String
    let lastDateLabel: String
    let hasGaps: Bool
    let hasAnyListening: Bool

    static let empty = HomeActivitySeries(
        granularity: .day,
        buckets: [],
        spanLabel: "",
        trimmedNote: nil,
        canTrimLeading: false,
        maxMilliseconds: 0,
        yAxisMaxMinutes: 60,
        yAxisStepMinutes: 20,
        usesHoursAxis: false,
        firstDateLabel: "",
        lastDateLabel: "",
        hasGaps: false,
        hasAnyListening: false
    )
}

enum HomeActivitySeriesBuilder {
    static func granularity(for snapshot: DashboardSnapshot, period: ListeningPeriod?) -> HomeActivityGranularity {
        if let period {
            switch period.kind {
            case .month: return .day
            case .year: return .week
            case .era:
                if snapshot.dayCount <= 120 { return .day }
                if snapshot.dayCount <= 400 { return .week }
                return snapshot.dayCount <= monthlyMaxDays ? .month : .year
            }
        }
        if snapshot.dayCount <= 120 { return .day }
        if snapshot.dayCount <= 400 { return .week }
        return snapshot.dayCount <= monthlyMaxDays ? .month : .year
    }

    /// Spans up to about six years read better as monthly bars than as a few yearly ones.
    static let monthlyMaxDays = 2200

    struct BucketAverage: Equatable, Sendable {
        let milliseconds: Int64
        let bucketCount: Int
        /// "day", "week", "month" or "year".
        let unit: String
        /// Text for a subtitle, e.g. "Avg 112h / month (36 months with listening)".
        var label: String {
            let base = "Avg \(FormatSupport.formatDuration(milliseconds: milliseconds)) / \(unit)"
            guard unit != "day" else { return base }
            return "\(base) (\(bucketCount) \(unit)s with listening)"
        }
    }

    /// Average listening per complete bucket with listening. Boundary buckets that
    /// cover part of a period and empty buckets are left out; quiet ones count.
    static func average(buckets: [HomeActivityBucket], granularity: HomeActivityGranularity) -> BucketAverage? {
        let unit: String
        switch granularity {
        case .day: unit = "day"
        case .week: unit = "week"
        case .month: unit = "month"
        case .year: unit = "year"
        }
        func isFull(_ b: HomeActivityBucket) -> Bool {
            let start = CivilDate.fromDayNumber(b.startDayNumber)
            let end = CivilDate.fromDayNumber(b.endDayNumber)
            switch granularity {
            case .day: return true
            case .week: return b.endDayNumber - b.startDayNumber == 6
            case .month:
                return start.day == 1
                    && b.endDayNumber - b.startDayNumber + 1 == HomeMetricsBuilder.daysInMonth(year: start.year, month: start.month)
                    && end.month == start.month
            case .year:
                return start.month == 1 && start.day == 1 && end.month == 12 && end.day == 31
            }
        }
        let observed = buckets.filter { !$0.isGap && $0.milliseconds > 0 }
        var full = observed.filter(isFull)
        if full.count < 2 { full = observed }
        guard full.count >= 2 else { return nil }
        let total = full.reduce(Int64(0)) { SafeMath.saturatingAdd($0, $1.milliseconds) }
        return BucketAverage(milliseconds: total / Int64(full.count), bucketCount: full.count, unit: unit)
    }

    static func build(
        snapshot: DashboardSnapshot,
        period: ListeningPeriod?,
        trimLeadingSparse: Bool = true,
        dailyActivity: [ListeningDayActivity]? = nil
    ) -> HomeActivitySeries {
        let series: [DailyPoint]
        if let dailyActivity {
            let startDay = snapshot.windowStartDayNumber
            series = dailyActivity.enumerated().map { offset, day in
                let dayNum = startDay + offset
                let civil = CivilDate.fromDayNumber(dayNum)
                let ms = max(0, day.milliseconds ?? 0)
                return DailyPoint(
                    isoDay: day.date,
                    shortLabel: civil.shortMonthDay,
                    weekdayLabel: CivilDate.weekdayNames[civil.weekdayIndex],
                    tooltipLabel: civil.tooltipLabel,
                    milliseconds: ms,
                    minutes: FormatSupport.roundedMinutes(milliseconds: ms),
                    topArtist: nil,
                    topArtistMilliseconds: 0,
                    topArtistMinutes: 0,
                    artistCount: 0,
                    hasUnknownArtist: false
                )
            }
        } else {
            series = snapshot.dailySeries
        }
        guard !series.isEmpty else { return .empty }

        let gran = granularity(for: snapshot, period: period)
        let startDay = snapshot.windowStartDayNumber
        let endDay = snapshot.endDayNumber
        let startCivil = CivilDate.fromDayNumber(startDay)
        let endCivil = CivilDate.fromDayNumber(endDay)
        let spansMultipleYears = startCivil.year != endCivil.year
        let playsByOffset: [Int64?]? = dailyActivity?.map(\.plays)
        func playsForDays(_ start: Int, _ end: Int) -> Int64? {
            guard let playsByOffset else { return nil }
            var total: Int64 = 0
            for day in start...end {
                let offset = day - startDay
                guard playsByOffset.indices.contains(offset), let value = playsByOffset[offset] else { return nil }
                total = SafeMath.saturatingAdd(total, value)
            }
            return total
        }

        let rawBuckets: [HomeActivityBucket]
        switch gran {
        case .day:
            rawBuckets = series.enumerated().map { offset, pt in
                let dayNum = startDay + offset
                let civil = CivilDate.fromDayNumber(dayNum)
                return HomeActivityBucket(
                    key: pt.isoDay,
                    isoStart: pt.isoDay,
                    isoEnd: pt.isoDay,
                    startDayNumber: dayNum,
                    endDayNumber: dayNum,
                    shortLabel: civil.shortMonthDay,
                    tooltipLabel: pt.tooltipLabel,
                    milliseconds: pt.milliseconds,
                    plays: playsForDays(dayNum, dayNum),
                    topArtist: pt.topArtist,
                    isGap: pt.milliseconds <= 0
                )
            }

        case .week:
            rawBuckets = buildWeeklyBuckets(series: series, startDay: startDay, spansMultipleYears: spansMultipleYears, plays: playsForDays)

        case .month:
            rawBuckets = buildCalendarBuckets(
                series: series,
                startDay: startDay,
                keyForDate: { String(format: "%04d-%02d", $0.year, $0.month) },
                shortLabelForDate: { civil in
                    let month = CivilDate.monthNames[civil.month - 1]
                    return spansMultipleYears
                        ? "\(month) ’\(String(format: "%02d", civil.year % 100))"
                        : month
                },
                plays: playsForDays
            )

        case .year:
            rawBuckets = buildCalendarBuckets(
                series: series,
                startDay: startDay,
                keyForDate: { String(format: "%04d", $0.year) },
                shortLabelForDate: { String(format: "%04d", $0.year) },
                plays: playsForDays
            )
        }

        // Detect sparse leading years/months (< 1% of total) so multi-year All Time
        // views don't waste half the plot on empty history.
        let trimStart = leadingSparseTrimIndex(buckets: rawBuckets, granularity: gran)
        let canTrim = trimStart > 0
        let activeTrim = canTrim && trimLeadingSparse
        let buckets = activeTrim ? Array(rawBuckets.dropFirst(trimStart)) : rawBuckets

        let trimmedNote: String? = {
            guard canTrim else { return nil }
            let earlierActive = rawBuckets.prefix(trimStart).filter { !$0.isGap }
            if earlierActive.isEmpty {
                return activeTrim ? "Empty earlier span trimmed" : nil
            }
            if gran == .year {
                let labels = earlierActive.map(\.shortLabel)
                let joined = labels.count <= 3 ? labels.joined(separator: ", ") : "\(labels.count) years"
                return activeTrim ? "Earlier: \(joined)" : nil
            }
            return activeTrim ? "Earlier: \(earlierActive.count) quiet \(earlierActive.count == 1 ? "period" : "periods")" : nil
        }()

        let effStart = buckets.first.map { CivilDate.fromDayNumber($0.startDayNumber) } ?? startCivil
        let effEnd = buckets.last.map { CivilDate.fromDayNumber($0.endDayNumber) } ?? endCivil
        let effSpanLabel = activeTrim ? TimeRange.rangeLabel(start: effStart, end: effEnd) : snapshot.dateSpanLabel
        let maxMs = buckets.map(\.milliseconds).max() ?? 0
        let maxMins = max(0, Double(maxMs) / 60_000.0)
        let (yMax, yStep, useHours) = niceYAxis(maxMinutes: maxMins)
        let firstLabel = formatEdgeDate(effStart, includeYear: effStart.year != effEnd.year && gran != .year, granularity: gran)
        let lastLabel = formatEdgeDate(effEnd, includeYear: effStart.year != effEnd.year && gran != .year, granularity: gran)

        return HomeActivitySeries(
            granularity: gran,
            buckets: buckets,
            spanLabel: effSpanLabel,
            trimmedNote: trimmedNote,
            canTrimLeading: canTrim,
            maxMilliseconds: maxMs,
            yAxisMaxMinutes: yMax,
            yAxisStepMinutes: yStep,
            usesHoursAxis: useHours,
            firstDateLabel: firstLabel,
            lastDateLabel: lastLabel,
            hasGaps: buckets.contains(where: \.isGap),
            hasAnyListening: maxMs > 0
        )
    }

    private static func leadingSparseTrimIndex(
        buckets: [HomeActivityBucket],
        granularity: HomeActivityGranularity
    ) -> Int {
        guard granularity == .year || granularity == .month, buckets.count >= 5 else { return 0 }
        let total = buckets.reduce(Int64(0)) { SafeMath.saturatingAdd($0, $1.milliseconds) }
        guard total > 0 else { return 0 }
        let threshold = Double(total) * 0.015
        let maxTrim = buckets.count - 3
        var cumulative: Double = 0
        var lastTrim = 0
        for i in 0..<maxTrim {
            cumulative += Double(buckets[i].milliseconds)
            if cumulative <= threshold {
                // Only trim when we actually gain meaningful horizontal room (at least 2 buckets).
                lastTrim = i + 1
            } else {
                break
            }
        }
        return lastTrim >= 2 ? lastTrim : 0
    }

    private static func formatEdgeDate(
        _ civil: CivilDate,
        includeYear: Bool,
        granularity: HomeActivityGranularity
    ) -> String {
        switch granularity {
        case .year:
            return String(civil.year)
        case .month:
            let month = CivilDate.monthNames[civil.month - 1]
            return includeYear ? "\(month) ’\(String(format: "%02d", civil.year % 100))" : month
        case .day, .week:
            return includeYear ? civil.monthDayYear : civil.shortMonthDay
        }
    }

    private static func buildWeeklyBuckets(
        series: [DailyPoint],
        startDay: Int,
        spansMultipleYears: Bool,
        plays: (Int, Int) -> Int64?
    ) -> [HomeActivityBucket] {
        struct Accumulator {
            let key: String
            let startDay: Int
            var endDay: Int
            var ms: Int64 = 0
            var bestArtist: String?
            var bestArtistMs: Int64 = 0
        }
        var groups: [Accumulator] = []
        groups.reserveCapacity(series.count / 7 + 2)

        for (offset, pt) in series.enumerated() {
            let dayNum = startDay + offset
            let mondayOffset = ((dayNum + 3) % 7 + 7) % 7 // 0 = Mon .. 6 = Sun
            let weekMonday = dayNum - mondayOffset
            let weekKey = "w:\(weekMonday)"

            if var last = groups.last, last.key == weekKey {
                last.endDay = dayNum
                last.ms = SafeMath.saturatingAdd(last.ms, pt.milliseconds)
                if let artist = pt.topArtist, pt.topArtistMilliseconds > last.bestArtistMs {
                    last.bestArtist = artist
                    last.bestArtistMs = pt.topArtistMilliseconds
                }
                groups[groups.count - 1] = last
            } else {
                var acc = Accumulator(key: weekKey, startDay: dayNum, endDay: dayNum)
                acc.ms = pt.milliseconds
                acc.bestArtist = pt.topArtist
                acc.bestArtistMs = pt.topArtistMilliseconds
                groups.append(acc)
            }
        }

        return groups.map { acc in
            let sCivil = CivilDate.fromDayNumber(acc.startDay)
            let eCivil = CivilDate.fromDayNumber(acc.endDay)
            let short = spansMultipleYears
                ? "\(CivilDate.monthNames[sCivil.month - 1]) ’\(String(format: "%02d", sCivil.year % 100))"
                : sCivil.shortMonthDay
            return HomeActivityBucket(
                key: acc.key,
                isoStart: sCivil.isoString,
                isoEnd: eCivil.isoString,
                startDayNumber: acc.startDay,
                endDayNumber: acc.endDay,
                shortLabel: short,
                tooltipLabel: TimeRange.rangeLabel(start: sCivil, end: eCivil),
                milliseconds: acc.ms,
                plays: plays(acc.startDay, acc.endDay),
                topArtist: acc.bestArtist,
                isGap: acc.ms <= 0
            )
        }
    }

    private static func buildCalendarBuckets(
        series: [DailyPoint],
        startDay: Int,
        keyForDate: (CivilDate) -> String,
        shortLabelForDate: (CivilDate) -> String,
        plays: (Int, Int) -> Int64?
    ) -> [HomeActivityBucket] {
        struct Accumulator {
            let key: String
            let startDay: Int
            var endDay: Int
            let startCivil: CivilDate
            var endCivil: CivilDate
            var ms: Int64 = 0
            var bestArtist: String?
            var bestArtistMs: Int64 = 0
        }
        var groups: [Accumulator] = []

        for (offset, pt) in series.enumerated() {
            let dayNum = startDay + offset
            let civil = CivilDate.fromDayNumber(dayNum)
            let key = keyForDate(civil)

            if var last = groups.last, last.key == key {
                last.endDay = dayNum
                last.endCivil = civil
                last.ms = SafeMath.saturatingAdd(last.ms, pt.milliseconds)
                if let artist = pt.topArtist, pt.topArtistMilliseconds > last.bestArtistMs {
                    last.bestArtist = artist
                    last.bestArtistMs = pt.topArtistMilliseconds
                }
                groups[groups.count - 1] = last
            } else {
                var acc = Accumulator(key: key, startDay: dayNum, endDay: dayNum, startCivil: civil, endCivil: civil)
                acc.ms = pt.milliseconds
                acc.bestArtist = pt.topArtist
                acc.bestArtistMs = pt.topArtistMilliseconds
                groups.append(acc)
            }
        }

        return groups.map { acc in
            HomeActivityBucket(
                key: acc.key,
                isoStart: acc.startCivil.isoString,
                isoEnd: acc.endCivil.isoString,
                startDayNumber: acc.startDay,
                endDayNumber: acc.endDay,
                shortLabel: shortLabelForDate(acc.startCivil),
                tooltipLabel: TimeRange.rangeLabel(start: acc.startCivil, end: acc.endCivil),
                milliseconds: acc.ms,
                plays: plays(acc.startDay, acc.endDay),
                topArtist: acc.bestArtist,
                isGap: acc.ms <= 0
            )
        }
    }

    static func niceYAxis(maxMinutes: Double) -> (upper: Double, step: Double, usesHours: Bool) {
        if maxMinutes <= 300 {
            let raw = max(maxMinutes * 1.12, 20)
            let step: Double
            if raw <= 40 { step = 10 }
            else if raw <= 100 { step = 20 }
            else if raw <= 200 { step = 40 }
            else if raw <= 280 { step = 50 }
            else { step = 60 }
            let upper = (raw / step).rounded(.up) * step
            return (upper, step, false)
        }
        let maxHours = maxMinutes / 60.0
        let rawHours = max(maxHours * 1.12, 1.0)
        let candidateSteps: [Double] = [1, 2, 3, 5, 10, 15, 20, 25, 50, 100, 150, 200, 250, 500, 1000]
        let stepHours = candidateSteps.first(where: { rawHours / $0 <= 5.0 }) ?? max(1, (rawHours / 4.0).rounded(.up))
        let upperHours = (rawHours / stepHours).rounded(.up) * stepHours
        return (upperHours * 60.0, stepHours * 60.0, true)
    }
}
