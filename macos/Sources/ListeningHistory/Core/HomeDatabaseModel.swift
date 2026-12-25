import Foundation

/// One Home scope (inclusive current and optional equal prior range) resolved
/// against the optional private DuckDB snapshot. JSON rendering stays the
/// fallback whenever no database or state is available.
struct HomeDatabaseRequest: Hashable, Sendable {
    let sourcePath: String
    let startDate: String
    let endDate: String
    let priorStartDate: String?
    let priorEndDate: String?
    let priorLabel: String?
    let priorSuffix: String?
    let artist: String?

    var currentQuery: ListeningQuery {
        ListeningQuery(startDate: startDate, endDate: endDate, artist: artist)
    }

    var priorQuery: ListeningQuery? {
        guard let priorStartDate, let priorEndDate else { return nil }
        return ListeningQuery(startDate: priorStartDate, endDate: priorEndDate, artist: artist)
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        let nextYear = month == 12 ? year + 1 : year
        let nextMonth = month == 12 ? 1 : month + 1
        return CivilDate(year: nextYear, month: nextMonth, day: 1).dayNumber
            - CivilDate(year: year, month: month, day: 1).dayNumber
    }

    private static func supported(_ dayNumber: Int) -> Bool {
        let date = CivilDate.fromDayNumber(dayNumber)
        return CivilDate.isSupported(date)
    }

    static func make(
        store: DashboardStore,
        snapshot s: DashboardSnapshot,
        effectivePeriod: ListeningPeriod?,
        sourcePath: String?
    ) -> HomeDatabaseRequest? {
        guard let sourcePath, !sourcePath.isEmpty,
              !s.selectedArtistIsUnknown else { return nil }
        let startDay = s.windowStartDayNumber
        let endDay = s.endDayNumber
        guard supported(startDay), supported(endDay), startDay <= endDay else { return nil }
        let startDate = CivilDate.fromDayNumber(startDay).isoString
        let endDate = CivilDate.fromDayNumber(endDay).isoString

        var priorStartDay: Int?
        var priorEndDay: Int?
        var priorLabel: String?
        var priorSuffix: String?

        if let period = effectivePeriod, store.period != nil || s.range != .allTime {
            switch period.kind {
            case .month:
                let py = period.startMonth == 1 ? period.startYear - 1 : period.startYear
                let pm = period.startMonth == 1 ? 12 : period.startMonth - 1
                let curMonthLen = daysInMonth(year: period.startYear, month: period.startMonth)
                let prevMonthLen = daysInMonth(year: py, month: pm)
                let endCivil = CivilDate.fromDayNumber(endDay)
                let isPartial = endCivil.day < curMonthLen
                let compareEnd = isPartial ? min(endCivil.day, prevMonthLen) : prevMonthLen
                let prevStart = CivilDate(year: py, month: pm, day: 1).dayNumber
                let prevEnd = CivilDate(year: py, month: pm, day: compareEnd).dayNumber
                if prevStart >= store.allTimeStartDayNumber, prevStart <= prevEnd,
                   supported(prevStart), supported(prevEnd) {
                    let month = CivilDate.monthNames[pm - 1]
                    priorStartDay = prevStart
                    priorEndDay = prevEnd
                    priorLabel = isPartial
                        ? "\(month) 1–\(compareEnd), \(py)"
                        : "\(month) \(py)"
                    priorSuffix = isPartial
                        ? "vs \(month) 1–\(compareEnd)"
                        : "vs \(month)"
                }
            case .year:
                let py = period.startYear - 1
                let prevStart = CivilDate(year: py, month: 1, day: 1).dayNumber
                let endCivil = CivilDate.fromDayNumber(endDay)
                let isPartial = endCivil.month < 12 || endCivil.day < 31
                let clampedDay = min(endCivil.day, daysInMonth(year: py, month: endCivil.month))
                let prevEnd = isPartial
                    ? CivilDate(year: py, month: endCivil.month, day: clampedDay).dayNumber
                    : CivilDate(year: py, month: 12, day: 31).dayNumber
                if prevStart >= store.allTimeStartDayNumber, prevStart <= prevEnd,
                   supported(prevStart), supported(prevEnd) {
                    priorStartDay = prevStart
                    priorEndDay = prevEnd
                    priorLabel = isPartial ? "\(py) YTD" : String(py)
                    priorSuffix = isPartial ? "vs \(py) YTD" : "vs \(py)"
                }
            case .era:
                break
            }
        } else if store.period == nil && s.range != .allTime {
            let length = max(1, store.windowDayCount(for: s.range))
            let priorEnd = startDay - 1
            let priorStart = priorEnd - length + 1
            if priorStart >= store.allTimeStartDayNumber, priorStart <= priorEnd,
               supported(priorStart), supported(priorEnd) {
                priorStartDay = priorStart
                priorEndDay = priorEnd
                priorLabel = "prior \(length)d"
                priorSuffix = "vs prior \(length)d"
            }
        }

        return HomeDatabaseRequest(
            sourcePath: sourcePath,
            startDate: startDate,
            endDate: endDate,
            priorStartDate: priorStartDay.map { CivilDate.fromDayNumber($0).isoString },
            priorEndDate: priorEndDay.map { CivilDate.fromDayNumber($0).isoString },
            priorLabel: priorLabel,
            priorSuffix: priorSuffix,
            artist: s.selectedArtist
        )
    }
}

struct HomeDatabaseState: Equatable, Sendable {
    let request: HomeDatabaseRequest
    let current: ListeningSummary
    let prior: ListeningSummary?

    var priorSuffix: String? { prior == nil ? nil : request.priorSuffix }
    var priorLabel: String? { prior == nil ? nil : request.priorLabel }

    var currentActivityFull: Bool { current.activityCoverage == .full }
    var currentDailyFull: Bool { current.dailyTracksCoverage == .full }

    func delta(
        current: Int64?,
        prior: Int64?,
        coverage: ListeningMetricCoverage,
        priorCoverage: ListeningMetricCoverage
    ) -> HomeMetricDelta? {
        guard let current, let prior, prior > 0,
              coverage == .full, priorCoverage == .full,
              let suffix = priorSuffix else { return nil }
        return HomeMetricsBuilder.makeDelta(
            current: Double(current),
            prior: Double(prior),
            suffix: suffix
        )
    }
}

enum HomeDatabaseLoader {
    static func load(url: URL, request: HomeDatabaseRequest) async -> HomeDatabaseState? {
        guard let current = try? await ListeningDatabase.loadAsync(
            at: url,
            query: request.currentQuery
        ) else { return nil }
        var prior: ListeningSummary?
        if let query = request.priorQuery {
            prior = try? await ListeningDatabase.loadAsync(at: url, query: query)
        }
        return HomeDatabaseState(request: request, current: current, prior: prior)
    }
}

@MainActor
final class HomeDatabaseCoordinator {
    private(set) var request: HomeDatabaseRequest?
    private(set) var state: HomeDatabaseState?
    private var task: Task<Void, Never>?
    private var cache: [HomeDatabaseRequest: HomeDatabaseState] = [:]
    private var failed: Set<HomeDatabaseRequest> = []
    private let maxCacheEntries = 16

    /// Resolves the current Home scope. Returns a cached state synchronously;
    /// otherwise starts one detached read-only query pair and reports later.
    func resolve(
        sourcePath: String?,
        store: DashboardStore,
        snapshot: DashboardSnapshot,
        effectivePeriod: ListeningPeriod?,
        onChange: @escaping @MainActor (HomeDatabaseState?) -> Void
    ) -> HomeDatabaseState? {
        guard let sourcePath,
              let url = ListeningDatabaseLocation.url(beside: sourcePath),
              let next = HomeDatabaseRequest.make(
                  store: store,
                  snapshot: snapshot,
                  effectivePeriod: effectivePeriod,
                  sourcePath: sourcePath
              ) else {
            cancel()
            return nil
        }
        if next == request {
            return state
        }
        task?.cancel()
        task = nil
        request = next
        if let cached = cache[next] {
            state = cached
            return cached
        }
        state = nil
        if failed.contains(next) { return nil }
        task = Task { [weak self] in
            let loaded = await HomeDatabaseLoader.load(url: url, request: next)
            guard !Task.isCancelled, let self, self.request == next else { return }
            self.task = nil
            if let loaded {
                if self.cache.count >= self.maxCacheEntries {
                    self.cache.removeAll(keepingCapacity: true)
                }
                self.cache[next] = loaded
                self.state = loaded
                onChange(loaded)
            } else {
                self.failed.insert(next)
                self.state = nil
                onChange(nil)
            }
        }
        return nil
    }

    func cancel() {
        task?.cancel()
        task = nil
        request = nil
        state = nil
    }

    func invalidate() {
        cache.removeAll()
        failed.removeAll()
    }
}
