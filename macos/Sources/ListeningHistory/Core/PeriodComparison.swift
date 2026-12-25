import Foundation

/// Compares dashboard Play Activity rows across adjacent equal-length local
/// calendar windows, or reports all-time without a prior baseline.
struct PeriodComparison: Equatable, Sendable {
    struct Day: Equatable, Sendable {
        let date: CivilDate
        /// `nil` means no Play Activity row was observed; never substitute zero.
        let milliseconds: Int64?
        let isPartial: Bool
    }

    struct Window: Equatable, Sendable {
        let days: [Day]
        var length: Int { days.count }
        var observedDayCount: Int { days.lazy.filter { $0.milliseconds != nil }.count }
        var unobservedDayCount: Int { length - observedDayCount }
        var observedMilliseconds: Int64 {
            days.reduce(0) { SafeMath.saturatingAdd($0, $1.milliseconds ?? 0) }
        }
        var totalMilliseconds: Int64? {
            unobservedDayCount == 0 ? observedMilliseconds : nil
        }
        var isFullyObserved: Bool { unobservedDayCount == 0 }
        var containsPartialObservation: Bool { days.contains(where: \.isPartial) }
        var isComplete: Bool { isFullyObserved && !containsPartialObservation }
        var startDayNumber: Int { days[0].date.dayNumber }
        var endDayNumber: Int { days[length - 1].date.dayNumber }
    }

    struct Comparison: Equatable, Sendable {
        let currentMilliseconds: Int64
        let priorMilliseconds: Int64
        let deltaMilliseconds: Int64
        /// Percentage change; `nil` when the prior denominator is zero.
        let percentChange: Double?
        /// `current / prior`; `nil` when the prior denominator is zero.
        let ratio: Double?
        let currentIsPartial: Bool
    }

    enum SuppressionReason: Equatable, Sendable {
        case allTime
        /// Left/prior window lacks a complete baseline.
        case partialPrior
        /// Current window contains an unobserved day.
        case unobservedCurrent
    }

    let range: TimeRange
    let current: Window
    let prior: Window?
    let comparison: Comparison?
    let suppressionReason: SuppressionReason?

    init(
        rows: [DashboardRow],
        range: TimeRange,
        endDate: CivilDate,
        customDayCount: Int? = nil,
        cutoffIsPartial: Bool = false
    ) {
        self.range = range
        let endDay = endDate.dayNumber
        var totals: [Int: Int64] = [:]
        for row in rows {
            guard row.milliseconds >= 0, let day = CivilDate.parseISO(row.date) else { continue }
            totals[day.dayNumber] = SafeMath.saturatingAdd(totals[day.dayNumber] ?? 0, row.milliseconds)
        }
        func makeWindow(_ lower: Int, _ upper: Int) -> Window {
            Window(days: (lower...upper).map { dayNumber in
                let milliseconds = totals[dayNumber]
                return PeriodComparison.Day(
                    date: CivilDate.fromDayNumber(dayNumber),
                    milliseconds: milliseconds,
                    isPartial: dayNumber == endDay && cutoffIsPartial && milliseconds != nil
                )
            })
        }
        switch range {
        case .allTime:
            let earliest = totals.keys.filter { $0 <= endDay }.min() ?? endDay
            current = makeWindow(earliest, endDay)
            prior = nil
            comparison = nil
            suppressionReason = .allTime
        default:
            let count: Int
            switch range {
            case .custom: count = max(1, customDayCount ?? 30)
            default: count = range.dayCount
            }
            let currentWindow = makeWindow(endDay - count + 1, endDay)
            let priorWindow = makeWindow(endDay - 2 * count + 1, endDay - count)
            current = currentWindow
            prior = priorWindow
            if !priorWindow.isComplete {
                comparison = nil
                suppressionReason = .partialPrior
            } else if !currentWindow.isFullyObserved {
                comparison = nil
                suppressionReason = .unobservedCurrent
            } else {
                let cur = currentWindow.totalMilliseconds!
                let prev = priorWindow.totalMilliseconds!
                let delta = cur - prev
                comparison = Comparison(
                    currentMilliseconds: cur,
                    priorMilliseconds: prev,
                    deltaMilliseconds: delta,
                    percentChange: prev == 0 ? nil : Double(delta) / Double(prev) * 100.0,
                    ratio: prev == 0 ? nil : Double(cur) / Double(prev),
                    currentIsPartial: currentWindow.containsPartialObservation
                )
                suppressionReason = nil
            }
        }
    }
}
