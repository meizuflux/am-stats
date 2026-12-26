import Foundation

struct HomePlaylist: Equatable, Sendable {
    let title: String
    let listenedMs: Int64
}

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
    let fingerprint: SnapshotSourceFingerprint?
    private let filter: ArtistFilter?
    var artist: String? { filter?.display }
    var artistKey: String? { filter?.key }

    private struct ArtistFilter: Hashable, Sendable {
        let display: String
        let key: String
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
        func hash(into hasher: inout Hasher) { hasher.combine(key) }
    }

    init(sourcePath: String, startDate: String, endDate: String,
         priorStartDate: String?, priorEndDate: String?, priorLabel: String?,
         priorSuffix: String?, artist: String?) {
        self.sourcePath = sourcePath
        fingerprint = SnapshotGeneration.sourceFingerprint(beside: sourcePath)
        self.startDate = startDate
        self.endDate = endDate
        self.priorStartDate = priorStartDate
        self.priorEndDate = priorEndDate
        self.priorLabel = priorLabel
        self.priorSuffix = priorSuffix
        filter = artist.map { ArtistFilter(display: $0, key: ListeningDatabase.canonicalArtistKey($0)) }
    }

    func matches(_ snapshot: DashboardSnapshot, sourcePath: String?) -> Bool {
        self.sourcePath == sourcePath && !snapshot.selectedArtistIsUnknown
            && snapshot.selectedArtist.map { ListeningDatabase.canonicalArtistKey($0) } == artistKey
            && CivilDate.fromDayNumber(snapshot.windowStartDayNumber).isoString == startDate
            && CivilDate.fromDayNumber(snapshot.endDayNumber).isoString == endDate
    }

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
        guard let sourcePath, !sourcePath.isEmpty else { return nil }
        return scoped(store: store, snapshot: s, effectivePeriod: effectivePeriod, sourcePath: sourcePath)
    }

    /// An in-memory index can share the comparison rules without a database path.
    static func scoped(
        store: DashboardStore, snapshot s: DashboardSnapshot,
        effectivePeriod: ListeningPeriod?, sourcePath: String
    ) -> HomeDatabaseRequest? {
        guard !s.selectedArtistIsUnknown else { return nil }
        let startDay = s.windowStartDayNumber
        let endDay = s.endDayNumber
        guard supported(startDay), supported(endDay), startDay <= endDay else { return nil }
        let startDate = CivilDate.fromDayNumber(startDay).isoString
        let endDate = CivilDate.fromDayNumber(endDay).isoString

        var priorStartDay: Int?
        var priorEndDay: Int?
        var priorLabel: String?
        var priorSuffix: String?

        // Explicit calendar selections retain calendar-aligned comparisons.
        // Arbitrary periods and custom windows compare equal elapsed days.
        if let period = effectivePeriod, period.kind != .era, s.range != .custom,
           period.days == startDay...endDay, store.period != nil || s.range != .allTime {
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
        } else if store.period != nil || s.range != .allTime {
            let length = endDay - startDay + 1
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
    let playlists: [HomePlaylist]?
    let genres: HomeGenreBreakdown?
    let coveragePolicy: HomeCoveragePolicy

    init(
        request: HomeDatabaseRequest,
        current: ListeningSummary,
        prior: ListeningSummary?,
        matchedSongsDelta: HomeMatchedDelta? = nil,
        playlists: [HomePlaylist]? = nil,
        genres: HomeGenreBreakdown? = nil
    ) {
        self.request = request
        self.current = current
        self.prior = prior
        self.matchedSongsDelta = matchedSongsDelta
        self.playlists = playlists
        self.genres = genres
        coveragePolicy = HomeCoveragePolicy(request: request, currentSummary: current, priorSummary: prior,
                                            current: EffectiveCoverage(current), prior: prior.map(EffectiveCoverage.init))
    }

    // Effective source spans never replace the requested comparison bounds.
    struct EffectiveCoverage: Equatable, Sendable {
        let activity: ClosedRange<String>?
        let dailyTracks: ClosedRange<String>?

        init(_ summary: ListeningSummary) {
            func intersection(_ start: String?, _ end: String?) -> ClosedRange<String>? {
                guard let start, let end else { return nil }
                let lower = max(summary.query.startDate, start)
                let upper = min(summary.query.endDate, end)
                return lower <= upper ? lower...upper : nil
            }
            let coverage = summary.coverage
            activity = summary.activityCoverage == .none ? nil :
                intersection(coverage.activityStartDate, coverage.activityEndDate)
            dailyTracks = summary.dailyTracksCoverage == .none ? nil :
                intersection(coverage.dailyTracksStartDate, coverage.dailyTracksThroughDate)
        }
    }

    var currentCoverage: EffectiveCoverage { EffectiveCoverage(current) }
    var priorCoverage: EffectiveCoverage? { prior.map(EffectiveCoverage.init) }

    var priorSuffix: String? { prior == nil ? nil : request.priorSuffix }
    var priorLabel: String? { prior == nil ? nil : request.priorLabel }

    func delta(
        current: Int64?,
        prior: Int64?,
        coverage: ListeningMetricCoverage,
        priorCoverage: ListeningMetricCoverage
    ) -> HomeMetricDelta? {
        guard let current, let prior, prior > 0,
              coverage == .full, priorCoverage == .full, coveragePolicy.activity.comparison == .full,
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
        let comparison = coveragePolicy.dailyTracks.comparison
        if comparison == .full {
            guard let cur = current.plays, let pri = prior.plays, pri > 0,
                  let suffix = request.priorSuffix, let label = request.priorLabel,
                  let delta = HomeMetricsBuilder.makeDelta(current: Double(cur), prior: Double(pri), suffix: suffix) else {
                return nil
            }
            return HomeMatchedDelta(delta: delta, priorValue: pri, priorLabel: label)
        }
        guard case let .matched(indices) = comparison else { return nil }
        var curSum: Int64 = 0
        var priSum: Int64 = 0
        for i in indices {
            guard let cur = current.dailyActivity[i].plays, let pri = prior.dailyActivity[i].plays else { return nil }
            curSum = SafeMath.saturatingAdd(curSum, cur)
            priSum = SafeMath.saturatingAdd(priSum, pri)
        }
        guard priSum > 0 else { return nil }
        let (suffix, label) = Self.matchedLabels(
            startISO: prior.dailyActivity[indices.lowerBound].date,
            endISO: prior.dailyActivity[indices.upperBound].date,
            isContiguous: true,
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
        let comparison = coveragePolicy.activity.comparison
        if case .matched = comparison { return matchedSongsDelta }
        guard let prior,
              comparison == .full,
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
        let span = TimeRange.rangeLabel(start: s, end: e)
        return ("vs \(span)", span)
    }
}

enum HomeDatabaseLoader {
    static func loadSync(beside sourcePath: String, request: HomeDatabaseRequest) -> HomeDatabaseState? {
        guard let url = ListeningDatabaseLocation.url(beside: sourcePath) else { return nil }
        return loadSync(url: url, request: request)
    }

    static func loadSync(url: URL, request: HomeDatabaseRequest) -> HomeDatabaseState? {
        loadState(url: url, request: request, checkCancellation: false)
    }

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
            loadState(url: url, request: request, checkCancellation: true)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func loadState(
        url: URL,
        request: HomeDatabaseRequest,
        checkCancellation: Bool
    ) -> HomeDatabaseState? {
        do {
            return try ListeningDatabase.withReadOnlySession(at: url) { session in
                if checkCancellation, Task.isCancelled { throw CancellationError() }
                let current = try session.load(query: request.currentQuery)
                var prior: ListeningSummary?
                var matchedSongsDelta: HomeMatchedDelta?
                if let query = request.priorQuery,
                   session.coverage.activityCoverage(for: query) != .none ||
                   session.coverage.dailyTracksCoverage(for: query) != .none {
                    if checkCancellation, Task.isCancelled { throw CancellationError() }
                    prior = try session.load(query: query)
                    if let prior,
                       current.activityCoverage != .none, prior.activityCoverage != .none,
                       (current.activityCoverage == .partial || prior.activityCoverage == .partial) {
                        if checkCancellation, Task.isCancelled { throw CancellationError() }
                        matchedSongsDelta = loadMatchedSongsDelta(
                            session: session,
                            request: request,
                            current: current,
                            prior: prior
                        )
                    }
                }
                if checkCancellation, Task.isCancelled { throw CancellationError() }
                let genres = try? HomeDashboardReader.genres(
                    session: session, request: request, current: current)
                if checkCancellation, Task.isCancelled { throw CancellationError() }
                return HomeDatabaseState(
                    request: request,
                    current: current,
                    prior: prior,
                    matchedSongsDelta: matchedSongsDelta,
                    playlists: try? session.playlists(query: request.currentQuery),
                    genres: genres
                )
            }
        } catch {
            return nil
        }
    }

    private static func loadMatchedSongsDelta(
        session: ListeningDatabase.Session,
        request: HomeDatabaseRequest,
        current: ListeningSummary,
        prior: ListeningSummary
    ) -> HomeMatchedDelta? {
        let policy = HomeDatabaseState(request: request, current: current, prior: prior).coveragePolicy
        guard case let .matched(indices) = policy.activity.comparison else { return nil }
        let curStart = current.dailyActivity[indices.lowerBound].date
        let curEnd = current.dailyActivity[indices.upperBound].date
        let priStart = prior.dailyActivity[indices.lowerBound].date
        let priEnd = prior.dailyActivity[indices.upperBound].date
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
    var isLoading: Bool { task != nil }
    private var task: Task<Void, Never>?
    private var cache: [HomeDatabaseRequest: HomeDatabaseState] = [:]
    private var loadToken: UInt64 = 0
    private var failedAttempts = 0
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
        resolve(HomeDatabaseRequest.make(store: store, snapshot: snapshot,
                                         effectivePeriod: effectivePeriod, sourcePath: sourcePath),
                onChange: onChange)
    }

    func resolve(
        _ context: HomeDatabaseRequest?,
        onChange: @escaping @MainActor (HomeDatabaseState?) -> Void
    ) -> HomeDatabaseState? {
        guard let next = context, !next.sourcePath.isEmpty else { cancel(); return nil }
        if next != request {
            stopTask()
            request = next
            state = nil
            resetFailure()
        }
        guard task == nil else { return nil }
        if let cached = cache[next] {
            state = cached
            return cached
        }
        guard failedAttempts < maxLoadAttempts else { return nil }
        startLoad(next, onChange: onChange)
        return nil
    }

    /// Resolves the current Home scope synchronously on the calling thread,
    /// cancelling any in-flight async task so stale completions cannot overwrite it.
    func resolveSynchronously(_ context: HomeDatabaseRequest?) -> HomeDatabaseState? {
        guard let next = context, !next.sourcePath.isEmpty else { cancel(); return nil }
        if next != request {
            stopTask()
            request = next
            state = nil
            resetFailure()
        } else if task != nil {
            stopTask()
        }
        if let cached = cache[next] {
            resetFailure()
            state = cached
            return cached
        }
        guard failedAttempts < maxLoadAttempts else { return nil }
        let loaded = HomeDatabaseLoader.loadSync(beside: next.sourcePath, request: next)
        guard SnapshotGeneration.sourceFingerprint(beside: next.sourcePath) == next.fingerprint else {
            cancel()
            return nil
        }
        guard let loaded else {
            state = nil
            failedAttempts += 1
            return nil
        }
        resetFailure()
        if cache.count >= maxCacheEntries { cache.removeAll(keepingCapacity: true) }
        cache[next] = loaded
        state = loaded
        return loaded
    }

    private func startLoad(
        _ next: HomeDatabaseRequest, onChange: @escaping @MainActor (HomeDatabaseState?) -> Void
    ) {
        let sourcePath = next.sourcePath
        loadToken &+= 1
        let token = loadToken; task?.cancel()
        task = Task { [weak self] in
            let loaded = await HomeDatabaseLoader.load(beside: sourcePath, request: next)
            guard !Task.isCancelled, let self,
                  self.loadToken == token, self.request == next else { return }
            self.task = nil
            guard SnapshotGeneration.sourceFingerprint(beside: sourcePath) == next.fingerprint else {
                self.cancel()
                return
            }
            guard let loaded else {
                self.state = nil
                self.failedAttempts += 1
                onChange(nil)
                return
            }
            self.resetFailure()
            if self.cache.count >= self.maxCacheEntries { self.cache.removeAll(keepingCapacity: true) }
            self.cache[next] = loaded
            self.state = loaded
            onChange(loaded)
        }
    }

    private func stopTask() { task?.cancel(); task = nil; loadToken &+= 1 }
    private func resetFailure() { failedAttempts = 0 }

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
