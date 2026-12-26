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

struct HomeMatchedDelta: Equatable, Sendable {
    let delta: HomeMetricDelta
    let priorValue: Int64
    let priorLabel: String
}

struct HomeDatabaseState: Equatable, Sendable {
    let request: HomeDatabaseRequest
    let current: ListeningSummary
    let prior: ListeningSummary?
    let matchedSongsDelta: HomeMatchedDelta?
    let genres: HomeGenreBreakdown?

    init(
        request: HomeDatabaseRequest,
        current: ListeningSummary,
        prior: ListeningSummary?,
        matchedSongsDelta: HomeMatchedDelta? = nil,
        genres: HomeGenreBreakdown? = nil
    ) {
        self.request = request
        self.current = current
        self.prior = prior
        self.matchedSongsDelta = matchedSongsDelta
        self.genres = genres
    }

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

    /// Exact matched-day delta for `daily_song_plays`. Uses full totals when both
    /// windows have full coverage, otherwise sums only matching covered elapsed days
    /// (for example Oct 1–25 vs Sep 1–25).
    func playsDelta() -> HomeMatchedDelta? {
        guard let prior else { return nil }
        if current.dailyTracksCoverage == .full && prior.dailyTracksCoverage == .full {
            guard let cur = current.plays, let pri = prior.plays, pri > 0,
                  let suffix = request.priorSuffix, let label = request.priorLabel,
                  let delta = HomeMetricsBuilder.makeDelta(current: Double(cur), prior: Double(pri), suffix: suffix) else {
                return nil
            }
            return HomeMatchedDelta(delta: delta, priorValue: pri, priorLabel: label)
        }
        guard current.dailyTracksCoverage != .none, prior.dailyTracksCoverage != .none else { return nil }
        let count = min(current.dailyActivity.count, prior.dailyActivity.count)
        guard count > 0 else { return nil }
        var curSum: Int64 = 0
        var priSum: Int64 = 0
        var firstIdx: Int?
        var lastIdx: Int?
        var matchedDays = 0
        for i in 0..<count {
            if let cur = current.dailyActivity[i].plays,
               let pri = prior.dailyActivity[i].plays {
                curSum = SafeMath.saturatingAdd(curSum, cur)
                priSum = SafeMath.saturatingAdd(priSum, pri)
                if firstIdx == nil { firstIdx = i }
                lastIdx = i
                matchedDays += 1
            }
        }
        guard matchedDays > 0, priSum > 0, let firstIdx, let lastIdx else { return nil }
        let (suffix, label) = Self.matchedLabels(
            startISO: prior.dailyActivity[firstIdx].date,
            endISO: prior.dailyActivity[lastIdx].date,
            isContiguous: matchedDays == (lastIdx - firstIdx + 1),
            fallbackSuffix: request.priorSuffix,
            fallbackLabel: request.priorLabel
        )
        guard let suffix, let label,
              let delta = HomeMetricsBuilder.makeDelta(current: Double(curSum), prior: Double(priSum), suffix: suffix) else {
            return nil
        }
        return HomeMatchedDelta(delta: delta, priorValue: priSum, priorLabel: label)
    }

    /// Exact matched-day delta for distinct songs (`activity_duration`). Uses full
    /// totals when both windows are fully covered; otherwise uses the precomputed
    /// matched-day DuckDB distinct count from `HomeDatabaseLoader`.
    func songsDelta() -> HomeMatchedDelta? {
        if let matchedSongsDelta { return matchedSongsDelta }
        guard let prior,
              current.activityCoverage == .full, prior.activityCoverage == .full,
              let cur = current.distinctSongs, let pri = prior.distinctSongs, pri > 0,
              let suffix = request.priorSuffix, let label = request.priorLabel,
              let delta = HomeMetricsBuilder.makeDelta(current: Double(cur), prior: Double(pri), suffix: suffix) else {
            return nil
        }
        return HomeMatchedDelta(delta: delta, priorValue: Int64(pri), priorLabel: label)
    }

    static func matchedLabels(
        startISO: String,
        endISO: String,
        isContiguous: Bool,
        fallbackSuffix: String?,
        fallbackLabel: String?
    ) -> (suffix: String?, label: String?) {
        guard isContiguous,
              let s = CivilDate.parseISO(startISO),
              let e = CivilDate.parseISO(endISO) else {
            return (fallbackSuffix, fallbackLabel)
        }
        if s.year == e.year && s.month == e.month {
            let month = CivilDate.monthNames[s.month - 1]
            let span = s.day == e.day ? "\(month) \(s.day)" : "\(month) \(s.day)–\(e.day)"
            return ("vs \(span)", "\(span), \(s.year)")
        }
        if s.year == e.year && s.month == 1 && s.day == 1 {
            let month = CivilDate.monthNames[e.month - 1]
            return ("vs \(s.year) YTD", "\(s.year) YTD (through \(month) \(e.day))")
        }
        return (fallbackSuffix, fallbackLabel)
    }
}

enum HomeDatabaseLoader {
    static func load(beside sourcePath: String, request: HomeDatabaseRequest) async -> HomeDatabaseState? {
        guard !Task.isCancelled else { return nil }
        let location = Task.detached(priority: .userInitiated) { () -> URL? in
            guard !Task.isCancelled else { return nil }
            return ListeningDatabaseLocation.url(beside: sourcePath)
        }
        let url = await withTaskCancellationHandler {
            await location.value
        } onCancel: {
            location.cancel()
        }
        guard !Task.isCancelled, let url else { return nil }
        return await load(url: url, request: request)
    }

    static func load(url: URL, request: HomeDatabaseRequest) async -> HomeDatabaseState? {
        guard !Task.isCancelled else { return nil }
        let task = Task.detached(priority: .userInitiated) { () -> HomeDatabaseState? in
            do {
                return try ListeningDatabase.withReadOnlySession(at: url) { session in
                    guard !Task.isCancelled else { throw CancellationError() }
                    let current = try session.load(query: request.currentQuery)
                    var prior: ListeningSummary?
                    var matchedSongsDelta: HomeMatchedDelta?
                    if let query = request.priorQuery,
                       session.coverage.activityCoverage(for: query) != .none ||
                       session.coverage.dailyTracksCoverage(for: query) != .none {
                        guard !Task.isCancelled else { throw CancellationError() }
                        prior = try session.load(query: query)
                        if let prior,
                           current.activityCoverage != .none, prior.activityCoverage != .none,
                           (current.activityCoverage == .partial || prior.activityCoverage == .partial) {
                            guard !Task.isCancelled else { throw CancellationError() }
                            matchedSongsDelta = loadMatchedSongsDelta(
                                session: session,
                                request: request,
                                current: current,
                                prior: prior
                            )
                        }
                    }
                    guard !Task.isCancelled else { throw CancellationError() }
                    let genres = try? HomeDashboardReader.genres(
                        session: session, request: request, current: current)
                    guard !Task.isCancelled else { throw CancellationError() }
                    return HomeDatabaseState(
                        request: request,
                        current: current,
                        prior: prior,
                        matchedSongsDelta: matchedSongsDelta,
                        genres: genres
                    )
                }
            } catch {
                return nil
            }
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func loadMatchedSongsDelta(
        session: ListeningDatabase.Session,
        request: HomeDatabaseRequest,
        current: ListeningSummary,
        prior: ListeningSummary
    ) -> HomeMatchedDelta? {
        let count = min(current.dailyActivity.count, prior.dailyActivity.count)
        guard count > 0 else { return nil }
        var firstIdx: Int?
        var lastIdx: Int?
        var matchedDays = 0
        for i in 0..<count {
            if current.dailyActivity[i].milliseconds != nil && prior.dailyActivity[i].milliseconds != nil {
                if firstIdx == nil { firstIdx = i }
                lastIdx = i
                matchedDays += 1
            }
        }
        guard matchedDays > 0, let firstIdx, let lastIdx,
              matchedDays == (lastIdx - firstIdx + 1) else {
            return nil
        }
        let curStart = current.dailyActivity[firstIdx].date
        let curEnd = current.dailyActivity[lastIdx].date
        let priStart = prior.dailyActivity[firstIdx].date
        let priEnd = prior.dailyActivity[lastIdx].date
        guard let priorCount = try? matchedDistinctSongs(
            session: session, request: request, summary: prior,
            startDate: priStart, endDate: priEnd
        ), priorCount > 0,
              let currentCount = try? matchedDistinctSongs(
            session: session, request: request, summary: current,
            startDate: curStart, endDate: curEnd
        ) else {
            return nil
        }
        let (suffix, label) = HomeDatabaseState.matchedLabels(
            startISO: priStart,
            endISO: priEnd,
            isContiguous: true,
            fallbackSuffix: request.priorSuffix,
            fallbackLabel: request.priorLabel
        )
        guard let suffix, let label,
              let delta = HomeMetricsBuilder.makeDelta(
                  current: Double(currentCount),
                  prior: Double(priorCount),
                  suffix: suffix
              ) else {
            return nil
        }
        return HomeMatchedDelta(delta: delta, priorValue: Int64(priorCount), priorLabel: label)
    }

    private static func matchedDistinctSongs(
        session: ListeningDatabase.Session,
        request: HomeDatabaseRequest,
        summary: ListeningSummary,
        startDate: String,
        endDate: String
    ) throws -> Int {
        if summary.activityCoverage == .full,
           summary.query.startDate == startDate,
           summary.query.endDate == endDate,
           summary.query.artist == request.artist,
           let distinct = summary.distinctSongs {
            return distinct
        }
        return try session.distinctSongsCount(
            query: ListeningQuery(startDate: startDate, endDate: endDate, artist: request.artist)
        )
    }
}

@MainActor
final class HomeDatabaseCoordinator {
    private(set) var request: HomeDatabaseRequest?
    private(set) var state: HomeDatabaseState?
    private var task: Task<Void, Never>?
    private var cache: [HomeDatabaseRequest: (state: HomeDatabaseState, fingerprint: SnapshotSourceFingerprint?)] = [:]
    private var loadToken: UInt64 = 0
    private var failedAttempts = 0
    private var failedFingerprint: SnapshotSourceFingerprint?
    private let maxCacheEntries = 16
    private let maxLoadAttempts = 3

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
            guard task == nil else { return nil }
            let fingerprint = SnapshotGeneration.sourceFingerprint(beside: sourcePath)
            if let entry = cache[next] {
                if entry.fingerprint == fingerprint { state = entry.state; return entry.state }
                cache.removeValue(forKey: next); state = nil; resetFailure()
            }
            if failedFingerprint != fingerprint { resetFailure() }
            guard failedAttempts < maxLoadAttempts else { return nil }
            startLoad(next, sourcePath: sourcePath, fingerprint: fingerprint, onChange: onChange)
            return nil
        }
        stopTask()
        let fingerprint = SnapshotGeneration.sourceFingerprint(beside: sourcePath)
        request = next
        resetFailure()
        if let entry = cache[next], entry.fingerprint == fingerprint {
            state = entry.state; return entry.state
        }
        cache.removeValue(forKey: next); state = nil
        startLoad(next, sourcePath: sourcePath, fingerprint: fingerprint, onChange: onChange)
        return nil
    }

    private func startLoad(
        _ next: HomeDatabaseRequest, sourcePath: String,
        fingerprint: SnapshotSourceFingerprint?, onChange: @escaping @MainActor (HomeDatabaseState?) -> Void
    ) {
        loadToken &+= 1
        let token = loadToken; task?.cancel()
        task = Task { [weak self] in
            let loaded = await HomeDatabaseLoader.load(beside: sourcePath, request: next)
            guard !Task.isCancelled, let self,
                  self.loadToken == token, self.request == next else { return }
            self.task = nil
            guard let loaded, SnapshotGeneration.sourceFingerprint(beside: sourcePath) == fingerprint else {
                self.state = nil
                if loaded != nil { self.resetFailure() } else {
                    self.failedAttempts += 1; self.failedFingerprint = fingerprint
                }
                onChange(nil)
                return
            }
            self.resetFailure()
            if self.cache.count >= self.maxCacheEntries { self.cache.removeAll(keepingCapacity: true) }
            self.cache[next] = (loaded, fingerprint)
            self.state = loaded
            onChange(loaded)
        }
    }

    private func stopTask() { task?.cancel(); task = nil; loadToken &+= 1 }
    private func resetFailure() { failedAttempts = 0; failedFingerprint = nil }

    func cancel() {
        stopTask()
        request = nil
        state = nil
        resetFailure()
    }

    func invalidate() {
        stopTask()
        cache.removeAll()
        resetFailure()
        state = nil
        SnapshotGeneration.invalidateValidationCache()
    }
}
