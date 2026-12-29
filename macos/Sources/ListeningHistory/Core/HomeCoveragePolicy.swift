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

    enum Comparison: Equatable, Sendable {
        case unavailable
        case full
        case matched(ClosedRange<Int>)
    }

    struct Source: Equatable, Sendable {
        let current: ListeningMetricCoverage
        let prior: ListeningMetricCoverage
        let coveredDays: Int
        let comparison: Comparison

        func dailyAverage(_ total: Int64?) -> Double? {
            guard coveredDays > 0, let total else { return nil }
            return Double(total) / Double(coveredDays)
        }

        var isAvailable: Bool { current != .none }
        var isComplete: Bool { current == .full }
        var isPartial: Bool { current == .partial }

        fileprivate init(_ now: Window?, _ then: Window?, compatible: Bool) {
            current = now?.status ?? .none
            prior = then?.status ?? .none
            coveredDays = now?.offsets.count ?? 0
            guard compatible, let now, let then, now.offsets.overlaps(then.offsets) else {
                comparison = .unavailable
                return
            }
            comparison = current == .full && prior == .full
                ? .full : .matched(now.offsets.clamped(to: then.offsets))
        }
    }

    fileprivate struct Window {
        let offsets: ClosedRange<Int>
        let status: ListeningMetricCoverage

        init?(_ summary: ListeningSummary?, expected: ListeningQuery?,
              span: ClosedRange<String>?, value: KeyPath<ListeningDayActivity, Int64?>) {
            guard let summary, let expected, summary.query == expected, let span,
                  let start = CivilDate.parseISO(expected.startDate)?.dayNumber,
                  let end = CivilDate.parseISO(expected.endDate)?.dayNumber,
                  let first = CivilDate.parseISO(span.lowerBound)?.dayNumber,
                  let last = CivilDate.parseISO(span.upperBound)?.dayNumber,
                  start <= first, first <= last, last <= end,
                  summary.dailyActivity.count == end - start + 1 else { return nil }
            offsets = (first - start)...(last - start)
            for (index, day) in summary.dailyActivity.enumerated() {
                guard day.date == CivilDate.fromDayNumber(start + index).isoString,
                      (day[keyPath: value] != nil) == offsets.contains(index) else { return nil }
            }
            status = first == start && last == end ? .full : .partial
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
