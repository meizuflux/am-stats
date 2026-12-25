import Foundation

/// Adjacent equal-length local-calendar-day windows for comparing a current
/// observation window with the immediately preceding baseline window.
///
/// Local day identity uses `CivilDate.dayNumber`, so a window counts local
/// calendar days rather than fixed 24-hour durations. DST transitions and leap
/// days therefore never add or remove slots. Missing answers stay `nil` and are
/// never converted into zero milliseconds.
struct EqualWindow: Equatable, Sendable {
    private static let earliestSupportedDayNumber =
        CivilDate(year: CivilDate.supportedYears.lowerBound, month: 1, day: 1).dayNumber
    private static let latestSupportedDayNumber =
        CivilDate(year: CivilDate.supportedYears.upperBound, month: 12, day: 31).dayNumber

    private static func isSupported(dayNumber: Int) -> Bool {
        dayNumber >= earliestSupportedDayNumber && dayNumber <= latestSupportedDayNumber
    }

    /// One observed local day. `milliseconds == 0` is a real observed zero;
    /// an absent observation is represented by omitting the day entirely.
    /// Invalid observations return `nil` instead of trapping or clamping.
    struct Observation: Equatable, Sendable {
        let dayNumber: Int
        let milliseconds: Int64
        let isPartial: Bool

        init?(day: CivilDate, milliseconds: Int64, isPartial: Bool = false) {
            guard CivilDate.isSupported(day), milliseconds >= 0 else { return nil }
            self.dayNumber = day.dayNumber
            self.milliseconds = milliseconds
            self.isPartial = isPartial
        }

        init?(dayNumber: Int, milliseconds: Int64, isPartial: Bool = false) {
            guard EqualWindow.isSupported(dayNumber: dayNumber), milliseconds >= 0 else { return nil }
            self.dayNumber = dayNumber
            self.milliseconds = milliseconds
            self.isPartial = isPartial
        }
    }

    /// Converts dashboard rows to observations. Silent days are omitted, never
    /// invented as zeros; malformed dates or non-positive rows fail the whole
    /// conversion. A cutoff marks only the final day when it has a row.
    static func observations(
        rows: [DashboardRow],
        endingOn endDay: CivilDate,
        cutoffIsPartial: Bool = false
    ) -> [Observation]? {
        guard CivilDate.isSupported(endDay) else { return nil }
        var result: [Observation] = []
        result.reserveCapacity(rows.count)
        for row in rows {
            guard row.milliseconds > 0, let day = CivilDate.parseISO(row.date),
                  let observation = Observation(
                      day: day,
                      milliseconds: row.milliseconds,
                      isPartial: cutoffIsPartial && day == endDay
                  ) else { return nil }
            result.append(observation)
        }
        return result
    }

    enum Scope: Equatable, Sendable {
        /// Two adjacent windows of `equalDays` local calendar days each.
        case equalDays(Int)
        /// The current observation window with no prior baseline.
        case allTime

        /// Maps dashboard ranges to equal windows. `.custom` uses the same
        /// minimum-one-day clamp as `TimeRange`; callers must resolve
        /// `DashboardStore.period` first so variable-length drilldowns are
        /// never mistaken for `.allTime`.
        init?(range: TimeRange, customDayCount: Int? = nil) {
            switch range {
            case .days7: self = .equalDays(7)
            case .days30: self = .equalDays(30)
            case .days90: self = .equalDays(90)
            case .custom: self = .equalDays(max(1, customDayCount ?? 30))
            case .allTime: self = .allTime
            }
        }

        /// Resolves store state after refusing period drilldowns, and clamps
        /// custom windows to the available history like the store snapshot.
        init?(store: DashboardStore) {
            guard store.period == nil else { return nil }
            guard let scope = store.selectedRange == .custom
                ? EqualWindow.Scope(range: .custom, customDayCount: store.windowDayCount(for: .custom))
                : EqualWindow.Scope(range: store.selectedRange, customDayCount: store.customDayCount)
            else { return nil }
            self = scope
        }
    }

    /// A contiguous span of local calendar days. Each slot keeps its own
    /// observed value so a gap cannot be mistaken for an observed zero.
    struct Window: Equatable, Sendable {
        struct Day: Equatable, Sendable {
            let dayNumber: Int
            /// `nil` means unobserved; never substitute zero.
            let milliseconds: Int64?
            let isPartial: Bool

            var isObserved: Bool { milliseconds != nil }
            var date: CivilDate { CivilDate.fromDayNumber(dayNumber) }
            var isoDay: String { date.isoString }
        }

        let days: [Day]
        let observedDayCount: Int
        let unobservedDayCount: Int
        /// Sum of observed days only. Do not use as a full-window total when
        /// `totalMilliseconds` is `nil`.
        let observedMilliseconds: Int64
        /// Sum of all days only when every day is observed; otherwise `nil`.
        let totalMilliseconds: Int64?
        let containsPartialObservation: Bool

        var length: Int { days.count }
        var startDayNumber: Int { days[0].dayNumber }
        var endDayNumber: Int { days[days.count - 1].dayNumber }

        /// Every slot has a value, though one may still be partial.
        var isFullyObserved: Bool { unobservedDayCount == 0 }

        /// Every slot has a complete, non-partial observation.
        var isComplete: Bool { unobservedDayCount == 0 && !containsPartialObservation }

        /// A partial day before the final day cannot be a trailing cutoff.
        var hasInteriorPartialObservation: Bool {
            days.dropLast().contains(where: \.isPartial)
        }
    }

    struct Comparison: Equatable, Sendable {
        let currentMilliseconds: Int64
        let priorMilliseconds: Int64
        let deltaMilliseconds: Int64
        /// Fractional change (`delta / prior`); `nil` when prior is zero.
        let fractionalChange: Double?
        /// Percentage change; `nil` when prior is zero.
        let percentChange: Double?
        /// `current / prior`; `nil` when prior is zero.
        let ratio: Double?
        /// The latest observation day may be partial even while both windows
        /// contain the same number of fully observed local days.
        let currentIsPartial: Bool

        var hasZeroDenominator: Bool { priorMilliseconds == 0 }
    }

    enum SuppressionReason: Equatable, Sendable {
        case allTime
        /// The left/prior window has unobserved (missing/truncated) days.
        case unobservedPrior
        /// The left/prior window is fully observed but has partial days.
        case partialPrior
        /// The current window has an unobserved gap, so its total is unknown.
        case unobservedCurrent
        /// The current window has a partial day before its trailing day.
        case partialCurrent
    }

    let scope: Scope
    let current: Window
    let prior: Window?
    let comparison: Comparison?
    /// `nil` when comparison is available; otherwise why it was suppressed.
    let suppressionReason: SuppressionReason?

    init?(scope: Scope, endingOn endDay: CivilDate, observations: [Observation]) {
        guard CivilDate.isSupported(endDay) else { return nil }
        self.init(scope: scope, endingOn: endDay.dayNumber, observations: observations)
    }

    init?(scope: Scope, endingOn endDayNumber: Int, observations: [Observation]) {
        guard Self.isSupported(dayNumber: endDayNumber) else { return nil }
        self.scope = scope

        switch scope {
        case .allTime:
            let relevant = observations.filter { $0.dayNumber <= endDayNumber }
            let earliest = relevant.map(\.dayNumber).min() ?? endDayNumber
            guard endDayNumber - earliest + 1 <= CivilDate.maximumSupportedSpanDays,
                  let byDay = Self.aggregate(relevant),
                  let window = Self.makeWindow(range: earliest...endDayNumber, byDay: byDay) else {
                return nil
            }
            current = window
            prior = nil
            comparison = nil
            suppressionReason = .allTime

        case let .equalDays(length):
            guard length > 0,
                  length <= CivilDate.maximumSupportedSpanDays / 2 else { return nil }
            let priorEnd = endDayNumber - length
            let priorStart = endDayNumber - 2 * length + 1
            guard priorStart >= Self.earliestSupportedDayNumber else { return nil }
            let currentRange = (priorEnd + 1)...endDayNumber
            let priorRange = priorStart...priorEnd
            let relevant = observations.filter {
                currentRange.contains($0.dayNumber) || priorRange.contains($0.dayNumber)
            }
            guard let byDay = Self.aggregate(relevant),
                  let currentWindow = Self.makeWindow(range: currentRange, byDay: byDay),
                  let priorWindow = Self.makeWindow(range: priorRange, byDay: byDay) else {
                return nil
            }
            current = currentWindow
            prior = priorWindow

            if priorWindow.unobservedDayCount > 0 {
                comparison = nil
                suppressionReason = .unobservedPrior
            } else if priorWindow.containsPartialObservation {
                comparison = nil
                suppressionReason = .partialPrior
            } else if !currentWindow.isFullyObserved {
                comparison = nil
                suppressionReason = .unobservedCurrent
            } else if currentWindow.hasInteriorPartialObservation {
                comparison = nil
                suppressionReason = .partialCurrent
            } else {
                guard let currentMilliseconds = currentWindow.totalMilliseconds,
                      let priorMilliseconds = priorWindow.totalMilliseconds else { return nil }
                let delta = currentMilliseconds - priorMilliseconds
                let fractional: Double? = priorMilliseconds == 0
                    ? nil
                    : Double(delta) / Double(priorMilliseconds)
                let percent = fractional.map { $0 * 100.0 }
                let ratio: Double? = priorMilliseconds == 0
                    ? nil
                    : Double(currentMilliseconds) / Double(priorMilliseconds)
                comparison = Comparison(
                    currentMilliseconds: currentMilliseconds,
                    priorMilliseconds: priorMilliseconds,
                    deltaMilliseconds: delta,
                    fractionalChange: fractional,
                    percentChange: percent,
                    ratio: ratio,
                    currentIsPartial: currentWindow.days.last?.isPartial ?? false
                )
                suppressionReason = nil
            }
        }
    }

    private static func aggregate(
        _ observations: [Observation]
    ) -> [Int: (milliseconds: Int64, isPartial: Bool)]? {
        var byDay: [Int: (milliseconds: Int64, isPartial: Bool)] = [:]
        for observation in observations {
            if let existing = byDay[observation.dayNumber] {
                guard let total = SafeMath.adding(existing.milliseconds, observation.milliseconds) else {
                    return nil
                }
                byDay[observation.dayNumber] = (
                    total,
                    existing.isPartial || observation.isPartial
                )
            } else {
                byDay[observation.dayNumber] = (observation.milliseconds, observation.isPartial)
            }
        }
        return byDay
    }

    private static func makeWindow(
        range: ClosedRange<Int>,
        byDay: [Int: (milliseconds: Int64, isPartial: Bool)]
    ) -> Window? {
        var days: [Window.Day] = []
        days.reserveCapacity(range.count)
        var observedDayCount = 0
        var unobservedDayCount = 0
        var observedMilliseconds: Int64 = 0
        var containsPartialObservation = false

        for dayNumber in range {
            if let observation = byDay[dayNumber] {
                guard let total = SafeMath.adding(observedMilliseconds, observation.milliseconds) else {
                    return nil
                }
                observedMilliseconds = total
                days.append(Window.Day(
                    dayNumber: dayNumber,
                    milliseconds: observation.milliseconds,
                    isPartial: observation.isPartial
                ))
                observedDayCount += 1
                containsPartialObservation = containsPartialObservation || observation.isPartial
            } else {
                days.append(Window.Day(dayNumber: dayNumber, milliseconds: nil, isPartial: false))
                unobservedDayCount += 1
            }
        }

        return Window(
            days: days,
            observedDayCount: observedDayCount,
            unobservedDayCount: unobservedDayCount,
            observedMilliseconds: observedMilliseconds,
            totalMilliseconds: unobservedDayCount == 0 ? observedMilliseconds : nil,
            containsPartialObservation: containsPartialObservation
        )
    }
}
