import Foundation

/// Adjacent equal-length local-calendar-day windows for comparing a current
/// observation window with the immediately preceding baseline window.
///
/// Local day identity uses `CivilDate.dayNumber`, so a window counts local
/// calendar days rather than fixed 24-hour durations. DST transitions and leap
/// days therefore never add or remove slots. Missing answers stay `nil` and are
/// never converted into zero milliseconds.
struct EqualWindow: Equatable, Sendable {
    /// One observed local day. `milliseconds == 0` is a real observed zero;
    /// an absent observation is represented by omitting the day entirely.
    struct Observation: Equatable, Sendable {
        let dayNumber: Int
        let milliseconds: Int64
        let isPartial: Bool

        init(day: CivilDate, milliseconds: Int64, isPartial: Bool = false) {
            self.init(dayNumber: day.dayNumber, milliseconds: milliseconds, isPartial: isPartial)
        }

        init(dayNumber: Int, milliseconds: Int64, isPartial: Bool = false) {
            precondition(milliseconds >= 0, "Observed milliseconds must be non-negative")
            self.dayNumber = dayNumber
            self.milliseconds = milliseconds
            self.isPartial = isPartial
        }
    }

    enum Scope: Equatable, Sendable {
        /// Two adjacent windows of `equalDays` local calendar days each.
        case equalDays(Int)
        /// The current observation window with no prior baseline.
        case allTime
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
        /// The left/prior window lacks a complete baseline (unobserved or
        /// explicitly partial days), so comparison is suppressed.
        case partialPrior
        /// The current window has an unobserved gap, so its total is unknown.
        case unobservedCurrent
    }

    let scope: Scope
    let current: Window
    let prior: Window?
    let comparison: Comparison?
    /// `nil` when comparison is available; otherwise why it was suppressed.
    let suppressionReason: SuppressionReason?

    init(scope: Scope, endingOn endDay: CivilDate, observations: [Observation]) {
        self.init(scope: scope, endingOn: endDay.dayNumber, observations: observations)
    }

    init(scope: Scope, endingOn endDayNumber: Int, observations: [Observation]) {
        var byDay: [Int: (milliseconds: Int64, isPartial: Bool)] = [:]
        for observation in observations {
            if let existing = byDay[observation.dayNumber] {
                byDay[observation.dayNumber] = (
                    SafeMath.saturatingAdd(existing.milliseconds, observation.milliseconds),
                    existing.isPartial || observation.isPartial
                )
            } else {
                byDay[observation.dayNumber] = (observation.milliseconds, observation.isPartial)
            }
        }

        self.scope = scope

        switch scope {
        case .allTime:
            let earliest = byDay.keys.filter { $0 <= endDayNumber }.min() ?? endDayNumber
            let window = Self.makeWindow(range: earliest...endDayNumber, byDay: byDay)
            current = window
            prior = nil
            comparison = nil
            suppressionReason = .allTime

        case let .equalDays(length):
            precondition(length > 0, "Equal window length must be at least one local day")
            let currentRange = (endDayNumber - length + 1)...endDayNumber
            let priorRange = (endDayNumber - 2 * length + 1)...(endDayNumber - length)
            let currentWindow = Self.makeWindow(range: currentRange, byDay: byDay)
            let priorWindow = Self.makeWindow(range: priorRange, byDay: byDay)
            current = currentWindow
            prior = priorWindow

            if !priorWindow.isComplete {
                comparison = nil
                suppressionReason = .partialPrior
            } else if !currentWindow.isFullyObserved {
                comparison = nil
                suppressionReason = .unobservedCurrent
            } else {
                let currentMilliseconds = currentWindow.totalMilliseconds!
                let priorMilliseconds = priorWindow.totalMilliseconds!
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
                    currentIsPartial: currentWindow.containsPartialObservation
                )
                suppressionReason = nil
            }
        }
    }

    private static func makeWindow(
        range: ClosedRange<Int>,
        byDay: [Int: (milliseconds: Int64, isPartial: Bool)]
    ) -> Window {
        var days: [Window.Day] = []
        days.reserveCapacity(range.count)
        var observedDayCount = 0
        var unobservedDayCount = 0
        var observedMilliseconds: Int64 = 0
        var containsPartialObservation = false

        for dayNumber in range {
            if let observation = byDay[dayNumber] {
                days.append(Window.Day(
                    dayNumber: dayNumber,
                    milliseconds: observation.milliseconds,
                    isPartial: observation.isPartial
                ))
                observedDayCount += 1
                observedMilliseconds = SafeMath.saturatingAdd(observedMilliseconds, observation.milliseconds)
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
