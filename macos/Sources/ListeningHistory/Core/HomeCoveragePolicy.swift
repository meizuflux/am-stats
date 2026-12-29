import Foundation

struct HomeCoveragePolicy: Equatable, Sendable {
    enum Population { case activity, dailyTracks, songsArchive, statsArchive }

    static func playsPerSong(plays: Int64?, songs: Int?, numerator: Population,
                             denominator: Population) -> Double? {
        // Only SongsArchive currently supplies both counts from the same population.
        guard numerator == .songsArchive, denominator == .songsArchive,
              let plays, let songs, plays > 0, songs > 0 else { return nil }
        return Double(plays) / Double(songs)
    }

    enum DayState: Equatable, Sendable {
        case complete
        case observedSubtotal
        case unverifiedGap
        case outsideObservedRange
        case noObservations
    }

    enum Comparison: Equatable, Sendable {
        case unavailable
        case full
        case matched(IndexSet)
    }

    struct Source: Equatable, Sendable {
        let current: ListeningMetricCoverage
        let prior: ListeningMetricCoverage
        let coveredDays: Int
        let comparison: Comparison
        let observedOffsets: IndexSet
        let unverifiedGapOffsets: IndexSet
        let outsideRangeOffsets: IndexSet
        let dayStates: [DayState]

        func dailyAverage(_ total: Int64?) -> Double? {
            guard coveredDays > 0, let total else { return nil }
            return Double(total) / Double(coveredDays)
        }

        var isAvailable: Bool { current != .none }
        var isComplete: Bool { current == .full }
        var isPartial: Bool { current == .partial }
        var hasUnverifiedGaps: Bool { !unverifiedGapOffsets.isEmpty }
        var isContiguousComparison: Bool {
            switch comparison {
            case .full: return true
            case .matched(let indices): return indices.rangeView.count == 1
            case .unavailable: return false
            }
        }

        fileprivate init(_ now: Window?, _ then: Window?, compatible: Bool) {
            current = now?.status ?? .none
            prior = then?.status ?? .none
            observedOffsets = now?.observedOffsets ?? IndexSet()
            unverifiedGapOffsets = now?.unverifiedGapOffsets ?? IndexSet()
            outsideRangeOffsets = now?.outsideRangeOffsets ?? IndexSet()
            dayStates = now?.dayStates ?? []
            coveredDays = observedOffsets.count
            guard compatible, let now, let then else {
                comparison = .unavailable
                return
            }
            let shared = now.observedOffsets.intersection(then.observedOffsets)
            guard !shared.isEmpty else {
                comparison = .unavailable
                return
            }
            comparison = current == .full && prior == .full && shared.count == now.expectedCount
                ? .full : .matched(shared)
        }
    }

    fileprivate struct Window {
        let observedOffsets: IndexSet
        let unverifiedGapOffsets: IndexSet
        let outsideRangeOffsets: IndexSet
        let dayStates: [DayState]
        let expectedCount: Int
        let status: ListeningMetricCoverage

        init?(_ summary: ListeningSummary?, expected: ListeningQuery?,
              span: ClosedRange<String>?, value: KeyPath<ListeningDayActivity, Int64?>) {
            guard let summary, let expected, summary.query == expected,
                  let start = CivilDate.parseISO(expected.startDate)?.dayNumber,
                  let end = CivilDate.parseISO(expected.endDate)?.dayNumber,
                  start <= end,
                  summary.dailyActivity.count == end - start + 1 else { return nil }
            let spanBounds: ClosedRange<Int>?
            if let span,
               let first = CivilDate.parseISO(span.lowerBound)?.dayNumber,
               let last = CivilDate.parseISO(span.upperBound)?.dayNumber,
               first <= last {
                spanBounds = first...last
            } else {
                spanBounds = nil
            }
            var observed = IndexSet()
            var gaps = IndexSet()
            var outside = IndexSet()
            var states: [DayState] = []
            states.reserveCapacity(summary.dailyActivity.count)
            for (index, day) in summary.dailyActivity.enumerated() {
                let dayNumber = start + index
                guard day.date == CivilDate.fromDayNumber(dayNumber).isoString else { return nil }
                if day[keyPath: value] != nil {
                    observed.insert(index)
                    states.append(.observedSubtotal)
                } else if let spanBounds {
                    if spanBounds.contains(dayNumber) {
                        gaps.insert(index)
                        states.append(.unverifiedGap)
                    } else {
                        outside.insert(index)
                        states.append(.outsideObservedRange)
                    }
                } else {
                    outside.insert(index)
                    states.append(.noObservations)
                }
            }
            guard !observed.isEmpty else { return nil }
            observedOffsets = observed
            unverifiedGapOffsets = gaps
            outsideRangeOffsets = outside
            expectedCount = summary.dailyActivity.count
            let isFull = observed.count == expectedCount && gaps.isEmpty && outside.isEmpty
            dayStates = isFull ? Array(repeating: .complete, count: expectedCount) : states
            status = isFull ? .full : .partial
        }
    }

    let activity: Source
    let dailyTracks: Source

    init(request: HomeDatabaseRequest, currentSummary: ListeningSummary, priorSummary: ListeningSummary?,
         current: HomeDatabaseState.EffectiveCoverage, prior: HomeDatabaseState.EffectiveCoverage?) {
        let compatible = Self.compatible(request)
        func source(_ span: KeyPath<HomeDatabaseState.EffectiveCoverage, ClosedRange<String>?>,
                    _ value: KeyPath<ListeningDayActivity, Int64?>) -> Source {
            Source(Window(currentSummary, expected: request.currentQuery, span: current[keyPath: span], value: value),
                   Window(priorSummary, expected: request.priorQuery, span: prior?[keyPath: span], value: value),
                   compatible: compatible)
        }
        activity = source(\.activity, \.milliseconds)
        dailyTracks = source(\.dailyTracks, \.plays)
    }

    private static func compatible(_ request: HomeDatabaseRequest) -> Bool {
        guard let prior = request.priorQuery,
              let a = CivilDate.parseISO(prior.startDate), let b = CivilDate.parseISO(prior.endDate),
              let c = CivilDate.parseISO(request.startDate), let d = CivilDate.parseISO(request.endDate),
              b.dayNumber < c.dayNumber else { return false }
        if b.dayNumber - a.dayNumber == d.dayNumber - c.dayNumber { return true }
        guard a.day == 1, c.day == 1, a.year == b.year, c.year == d.year else { return false }
        let months = (c.year - a.year) * 12 + c.month - a.month
        if months == 1 { return a.month == b.month && c.month == d.month }
        return months == 12 && a.month == 1 && b.month == d.month
    }
}
