import CoreGraphics
import Foundation

enum HomeChartResolution: String, Sendable, Equatable {
    case single, daily, weekly, monthly, yearly
    var title: String { self == .single ? "Single value" : rawValue.capitalized }
}
enum HomeChartLabelAnchor: Sendable, Equatable { case start, center, end }
struct HomeChartBucketLayout: Sendable, Equatable {
    let index: Int, startDay: Int, endDay: Int
    let x0: CGFloat, x1: CGFloat
    let isVisible: Bool
    var centerX: CGFloat { (x0 + x1) / 2 }
    var width: CGFloat { max(0, x1 - x0) }
}
struct HomeChartMarker: Sendable, Equatable {
    enum Kind: String, Sendable { case month, week, year }
    let kind: Kind, day: Int
    let x: CGFloat
}
struct HomeChartAxisLabel: Sendable, Equatable {
    let text: String
    let x: CGFloat
    let anchor: HomeChartLabelAnchor
    let width: CGFloat
    var minX: CGFloat { anchor == .start ? x : anchor == .center ? x - width / 2 : x - width }
    var maxX: CGFloat { minX + width }
}
struct HomeChartPresentation: Sendable, Equatable {
    let width: CGFloat
    let startDay: Int, endDay: Int
    let resolution: HomeChartResolution
    let buckets: [HomeActivityBucket]
    let sourceIndices: [[Int]]
    let layouts: [HomeChartBucketLayout]
    let markers: [HomeChartMarker]
    let axisLabels: [HomeChartAxisLabel]
    let segments: [[Int]]

    static let empty = HomeChartPresentation(width: 0, startDay: 0, endDay: 0, resolution: .single,
        buckets: [], sourceIndices: [], layouts: [], markers: [], axisLabels: [], segments: [])

    func layout(for index: Int) -> HomeChartBucketLayout? {
        layouts.indices.contains(index) ? layouts[index] : nil
    }

    /// Exact date-interval hit targets, with nearest-bucket fallback on compact plots.
    func bucketIndex(atX x: CGFloat) -> Int? {
        let visible = layouts.filter(\.isVisible)
        guard !visible.isEmpty else { return nil }
        if let hit = visible.first(where: { x >= $0.x0 && x < $0.x1 }) { return hit.index }
        if let last = visible.last, x >= last.x1, x <= width { return last.index }
        return visible.min { abs($0.centerX - x) < abs($1.centerX - x) }?.index
    }

    static func make(
        series: HomeActivitySeries, plotWidth: CGFloat,
        rangeStartDay: Int? = nil, rangeEndDay: Int? = nil,
        locale: Locale = .current, measureLabel: ((String) -> CGFloat)? = nil
    ) -> HomeChartPresentation {
        let start = rangeStartDay ?? series.buckets.map(\.startDayNumber).min() ?? 0
        let end = rangeEndDay ?? series.buckets.map(\.endDayNumber).max() ?? 0
        return make(buckets: series.buckets, available: series.granularity, rangeStartDay: start,
            rangeEndDay: end, plotWidth: plotWidth, locale: locale, measureLabel: measureLabel)
    }

    static func make(
        buckets: [HomeActivityBucket], available: HomeActivityGranularity,
        rangeStartDay: Int? = nil, rangeEndDay: Int? = nil, plotWidth: CGFloat,
        locale: Locale = .current, measureLabel: ((String) -> CGFloat)? = nil
    ) -> HomeChartPresentation {
        let width = max(0, plotWidth)
        guard !buckets.isEmpty else {
            return HomeChartPresentation(width: width, startDay: 0, endDay: 0, resolution: .single,
                buckets: [], sourceIndices: [], layouts: [], markers: [], axisLabels: [], segments: [])
        }
        let start = rangeStartDay ?? buckets.map(\.startDayNumber).min() ?? 0
        let end = max(start, rangeEndDay ?? buckets.map(\.endDayNumber).max() ?? start)
        let span = end - start + 1
        let dayCount = CGFloat(span)
        let target = resolveResolution(available: available, buckets: buckets, spanDays: span, width: width)
        let prepared = prepareBuckets(buckets, available: available, target: target, rangeStart: start, rangeEnd: end)
        let resolution = prepared.resolution
        let displayBuckets = prepared.buckets
        func clampedX(_ day: Int) -> CGFloat { min(width, max(0, CGFloat(day - start) / dayCount * width)) }

        var layouts: [HomeChartBucketLayout] = []
        layouts.reserveCapacity(displayBuckets.count)
        for (index, bucket) in displayBuckets.enumerated() {
            let clippedStart = max(bucket.startDayNumber, start)
            let clippedEnd = min(bucket.endDayNumber, end)
            let visible = clippedStart <= clippedEnd
            layouts.append(HomeChartBucketLayout(index: index, startDay: clippedStart, endDay: clippedEnd,
                x0: visible ? clampedX(clippedStart) : 0, x1: visible ? clampedX(clippedEnd + 1) : 0,
                isVisible: visible))
        }

        var segments: [[Int]] = []
        var current: [Int] = []
        var previousEnd: Int?
        for layout in layouts where layout.isVisible {
            let bucket = displayBuckets[layout.index]
            let contiguous = previousEnd.map { layout.startDay == $0 + 1 } ?? false
            if bucket.isGap || !contiguous {
                if !current.isEmpty { segments.append(current); current = [] }
            }
            if !bucket.isGap { current.append(layout.index) }
            previousEnd = layout.endDay
        }
        if !current.isEmpty { segments.append(current) }

        let startCivil = CivilDate.fromDayNumber(start), endCivil = CivilDate.fromDayNumber(end)
        let multiMonth = startCivil.year != endCivil.year || startCivil.month != endCivil.month
        let multiYear = startCivil.year != endCivil.year
        var markers: [HomeChartMarker] = []
        var markerDays = Set<Int>()
        if multiMonth {
            var year = startCivil.year, month = startCivil.month
            while true {
                let first = CivilDate(year: year, month: month, day: 1).dayNumber
                let isYearBoundary = month == 1 && multiYear
                if first > start, first <= end, resolution != .yearly || isYearBoundary {
                    markers.append(HomeChartMarker(kind: isYearBoundary ? .year : .month, day: first, x: clampedX(first)))
                    markerDays.insert(first)
                }
                if year == endCivil.year && month == endCivil.month { break }
                month += 1
                if month > 12 { month = 1; year += 1 }
            }
        }
        if (resolution == .daily || resolution == .single), span <= 31, start < end,
           width * 7 / CGFloat(span) >= 36 {
            for day in (start + 1)...end where !markerDays.contains(day) && ((day + 3) % 7 + 7) % 7 == 0 {
                markers.append(HomeChartMarker(kind: .week, day: day, x: clampedX(day)))
                markerDays.insert(day)
            }
        }
        markers.sort { $0.day < $1.day }

        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        calendar.timeZone = timeZone
        let monthStyle = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone).month(.abbreviated)
        func date(_ civil: CivilDate) -> Date {
            calendar.date(from: DateComponents(year: civil.year, month: civil.month, day: civil.day))
                ?? Date(timeIntervalSince1970: 0)
        }
        func monthText(_ civil: CivilDate) -> String { date(civil).formatted(monthStyle) }
        func monthDay(_ civil: CivilDate) -> String { "\(monthText(civil)) \(civil.day)" }
        func yearText(_ civil: CivilDate) -> String { String(format: "%04d", civil.year) }
        func monthYear(_ civil: CivilDate) -> String { "\(monthText(civil)) \(yearText(civil))" }
        func full(_ civil: CivilDate) -> String { "\(monthDay(civil)), \(yearText(civil))" }
        let measure: (String) -> CGFloat = measureLabel ?? { CGFloat($0.count) * 7 }
        func label(_ text: String, x: CGFloat, anchor: HomeChartLabelAnchor) -> HomeChartAxisLabel {
            HomeChartAxisLabel(text: text, x: x, anchor: anchor, width: ceil(measure(text)))
        }
        if span == 1 {
            return HomeChartPresentation(width: width, startDay: start, endDay: end, resolution: resolution,
                buckets: displayBuckets, sourceIndices: prepared.sourceIndices, layouts: layouts, markers: markers,
                axisLabels: [label(full(startCivil), x: width / 2, anchor: .center)], segments: segments)
        }

        let includeYear = multiYear || span >= 300 || resolution == .yearly
        func endpoint(_ civil: CivilDate) -> String {
            switch resolution {
            case .single: return full(civil)
            case .yearly: return yearText(civil)
            case .monthly: return includeYear ? monthYear(civil) : monthText(civil)
            case .daily, .weekly: return includeYear ? full(civil) : monthDay(civil)
            }
        }
        let gap: CGFloat = 8
        var placed: [HomeChartAxisLabel] = []
        let startText = endpoint(startCivil), endText = endpoint(endCivil)
        if startText == endText {
            placed.append(label(startText, x: width / 2, anchor: .center))
        } else {
            let first = label(startText, x: 0, anchor: .start)
            let last = label(endText, x: width, anchor: .end)
            placed.append(first)
            if first.maxX + gap <= last.minX { placed.append(last) }
        }
        func fits(_ candidate: HomeChartAxisLabel) -> Bool {
            guard candidate.minX >= 0, candidate.maxX <= width else { return false }
            return placed.allSatisfy { candidate.minX >= $0.maxX + gap || candidate.maxX <= $0.minX - gap }
        }
        let ordered = markers.filter { $0.kind == .year } + markers.filter { $0.kind == .month }
        var seenTexts = Set(placed.map(\.text))
        for marker in ordered {
            let civil = CivilDate.fromDayNumber(marker.day)
            let text = marker.kind == .year ? yearText(civil)
                : (multiYear ? monthYear(civil) : monthText(civil))
            guard !seenTexts.contains(text) else { continue }
            let candidate = label(text, x: marker.x, anchor: .center)
            guard fits(candidate) else { continue }
            placed.append(candidate)
            seenTexts.insert(text)
        }
        placed.sort { $0.minX < $1.minX }
        return HomeChartPresentation(width: width, startDay: start, endDay: end, resolution: resolution,
            buckets: displayBuckets, sourceIndices: prepared.sourceIndices, layouts: layouts, markers: markers,
            axisLabels: placed, segments: segments)
    }

    private struct PreparedBuckets {
        let buckets: [HomeActivityBucket]
        let sourceIndices: [[Int]]
        let resolution: HomeChartResolution
    }

    private static func prepareBuckets(
        _ input: [HomeActivityBucket], available: HomeActivityGranularity,
        target: HomeChartResolution, rangeStart: Int, rangeEnd: Int
    ) -> PreparedBuckets {
        let fallback: HomeChartResolution
        switch available {
        case .day: fallback = .daily
        case .week: fallback = .weekly
        case .month: fallback = .monthly
        case .year: fallback = .yearly
        }
        let singles = PreparedBuckets(buckets: input, sourceIndices: input.indices.map { [$0] }, resolution: fallback)
        guard target != fallback, target == .weekly || target == .monthly || target == .yearly else {
            return PreparedBuckets(buckets: input, sourceIndices: singles.sourceIndices, resolution: target)
        }
        var byKey: [Int: [(index: Int, start: Int, end: Int)]] = [:]
        var blocked = Set<Int>()
        for (index, bucket) in input.enumerated() {
            let s = max(bucket.startDayNumber, rangeStart), e = min(bucket.endDayNumber, rangeEnd)
            guard s <= e else { continue }
            let sKey = groupKey(day: s, target: target), eKey = groupKey(day: e, target: target)
            if sKey != eKey {
                blocked.insert(sKey); blocked.insert(eKey)
            } else {
                byKey[sKey, default: []].append((index, s, e))
            }
        }
        var indexToKey: [Int: Int] = [:]
        var grouped: [Int: [(index: Int, start: Int, end: Int)]] = [:]
        for (key, raw) in byKey where !blocked.contains(key) {
            let members = raw.sorted { $0.start < $1.start }
            let bounds = groupBounds(key: key, target: target)
            let clipStart = max(bounds.start, rangeStart), clipEnd = min(bounds.end, rangeEnd)
            guard clipStart <= clipEnd, members.first?.start == clipStart else { continue }
            var cursor = clipStart
            var contiguous = true
            for member in members {
                if member.start != cursor { contiguous = false; break }
                cursor = member.end + 1
            }
            guard contiguous, cursor - 1 == clipEnd else { continue }
            grouped[key] = members
            for member in members { indexToKey[member.index] = key }
        }
        guard !grouped.isEmpty else { return singles }
        var outBuckets: [HomeActivityBucket] = []
        var outSources: [[Int]] = []
        var emitted = Set<Int>()
        for (index, bucket) in input.enumerated() {
            guard let key = indexToKey[index] else {
                outBuckets.append(bucket); outSources.append([index]); continue
            }
            guard emitted.insert(key).inserted, let members = grouped[key] else { continue }
            outBuckets.append(makeGroup(members.map { input[$0.index] }, key: key, target: target,
                rangeStart: rangeStart, rangeEnd: rangeEnd))
            outSources.append(members.map { $0.index })
        }
        return PreparedBuckets(buckets: outBuckets, sourceIndices: outSources, resolution: target)
    }

    private static func groupKey(day: Int, target: HomeChartResolution) -> Int {
        switch target {
        case .weekly:
            return day - ((day + 3) % 7 + 7) % 7
        case .monthly:
            let civil = CivilDate.fromDayNumber(day)
            return civil.year * 12 + civil.month - 1
        case .yearly:
            return CivilDate.fromDayNumber(day).year
        default:
            return day
        }
    }

    private static func groupBounds(key: Int, target: HomeChartResolution) -> (start: Int, end: Int) {
        switch target {
        case .weekly:
            return (key, key + 6)
        case .monthly:
            let year = key / 12, month = key % 12 + 1
            let nextYear = month == 12 ? year + 1 : year
            let nextMonth = month == 12 ? 1 : month + 1
            let start = CivilDate(year: year, month: month, day: 1).dayNumber
            return (start, CivilDate(year: nextYear, month: nextMonth, day: 1).dayNumber - 1)
        case .yearly:
            let start = CivilDate(year: key, month: 1, day: 1).dayNumber
            return (start, CivilDate(year: key + 1, month: 1, day: 1).dayNumber - 1)
        default:
            return (key, key)
        }
    }

    private static func makeGroup(
        _ members: [HomeActivityBucket], key: Int, target: HomeChartResolution,
        rangeStart: Int, rangeEnd: Int
    ) -> HomeActivityBucket {
        let bounds = groupBounds(key: key, target: target)
        let start = max(bounds.start, rangeStart), end = min(bounds.end, rangeEnd)
        var milliseconds: Int64 = 0
        var plays: Int64? = 0
        var topArtist: String?
        var topMilliseconds: Int64 = -1
        for bucket in members {
            milliseconds = SafeMath.saturatingAdd(milliseconds, bucket.milliseconds)
            if let p = bucket.plays, let running = plays { plays = SafeMath.saturatingAdd(running, p) } else { plays = nil }
            if let artist = bucket.topArtist, bucket.milliseconds > topMilliseconds {
                topArtist = artist
                topMilliseconds = bucket.milliseconds
            }
        }
        let startCivil = CivilDate.fromDayNumber(start), endCivil = CivilDate.fromDayNumber(end)
        return HomeActivityBucket(
            key: "g:\(target.rawValue):\(startCivil.isoString)", isoStart: startCivil.isoString,
            isoEnd: endCivil.isoString, startDayNumber: start, endDayNumber: end,
            shortLabel: startCivil.shortMonthDay,
            tooltipLabel: TimeRange.rangeLabel(start: startCivil, end: endCivil),
            milliseconds: milliseconds, plays: plays, topArtist: topArtist, isGap: milliseconds <= 0)
    }

    private static func resolveResolution(
        available: HomeActivityGranularity, buckets: [HomeActivityBucket], spanDays: Int, width: CGFloat
    ) -> HomeChartResolution {
        if buckets.count <= 1 && spanDays == 1 { return .single }
        switch available {
        case .day:
            if spanDays <= 120 { return .daily }
            if width / CGFloat(spanDays) >= 2.0 { return .daily }
            if width / CGFloat(max(1, spanDays / 7)) >= 6.0 { return .weekly }
            if width / CGFloat(max(1, spanDays / 30)) >= 8.0 { return .monthly }
            return .yearly
        case .week:
            if width / CGFloat(max(1, buckets.count)) >= 4.0 { return .weekly }
            if width / CGFloat(max(1, spanDays / 30)) >= 8.0 { return .monthly }
            return .yearly
        case .month:
            return width / CGFloat(max(1, buckets.count)) >= 4.0 ? .monthly : .yearly
        case .year:
            return .yearly
        }
    }
}

/// Deterministic responsive layout rules for the side-by-side Activity + Rhythm charts.
/// The breakpoint is derived from the minimum heatmap cell hit target and hour-label spacing
/// so both charts stay legible without horizontal overflow.
enum HomeChartsLayout {
    /// Activity receives roughly two thirds of the chart row (after the gutter); rhythm gets one third.
    static let activityWidthRatio: CGFloat = 2.0 / 3.0
    static let gutter: CGFloat = 24
    static let heatmapLabelInset: CGFloat = 32
    static let heatmapCellGap: CGFloat = 2.2
    static let heatmapCompactLabelThreshold: CGFloat = 340
    static let cellsPerDay: CGFloat = 24
    static let cellGapsPerDay: CGFloat = 23
    static let hourTickCount: CGFloat = 8
    static let compactHourTickCount: CGFloat = 4
    static let minimumHeatmapCellWidth: CGFloat = 9.5
    static let minimumHourTickSpacing: CGFloat = 36
    static let activityHorizontalInsets: CGFloat = 60
    static let minimumActivityPlotWidth: CGFloat = 360

    static var activityToHeatmapWidthRatio: CGFloat {
        activityWidthRatio / (1 - activityWidthRatio)
    }

    static var minimumHeatmapWidthForHitTargets: CGFloat {
        cellsPerDay * minimumHeatmapCellWidth + cellGapsPerDay * heatmapCellGap + heatmapLabelInset
    }

    static var minimumHeatmapWidthForHourLabels: CGFloat {
        let compactGrid = compactHourTickCount * minimumHourTickSpacing - heatmapCellGap
        let compactWidth = compactGrid + heatmapLabelInset
        if compactWidth < heatmapCompactLabelThreshold { return compactWidth }
        let fullGrid = hourTickCount * minimumHourTickSpacing - heatmapCellGap
        return max(fullGrid + heatmapLabelInset, heatmapCompactLabelThreshold)
    }

    static var minimumSideBySideHeatmapWidth: CGFloat {
        max(minimumHeatmapWidthForHitTargets, minimumHeatmapWidthForHourLabels)
    }

    static var minimumActivityWidth: CGFloat {
        activityHorizontalInsets + minimumActivityPlotWidth
    }

    static var stackBreakpoint: CGFloat {
        let fromHeatmap = minimumSideBySideHeatmapWidth / (1 - activityWidthRatio) + gutter
        let fromActivity = minimumActivityWidth / activityWidthRatio + gutter
        return ceil(max(fromHeatmap, fromActivity))
    }

    static func isStacked(width: CGFloat) -> Bool {
        width < stackBreakpoint
    }

    static func activityWidth(for totalWidth: CGFloat, stacked: Bool? = nil) -> CGFloat {
        let width = max(0, totalWidth)
        if stacked ?? isStacked(width: width) { return width }
        return max(0, width - gutter) * activityWidthRatio
    }

    static func heatmapWidth(for totalWidth: CGFloat, stacked: Bool? = nil) -> CGFloat {
        let width = max(0, totalWidth)
        if stacked ?? isStacked(width: width) { return width }
        return max(0, max(0, width - gutter) * (1 - activityWidthRatio))
    }
}
