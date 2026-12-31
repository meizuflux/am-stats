import Foundation

struct HomePlaylist: Equatable, Sendable {
    let title: String
    let listenedMs: Int64
    /// Stable identity from Play Activity (`id:<playlist_id>` or `ref:<playlist_ref>`);
    /// two playlists can share a title, so rows and lookups key off this.
    var key: String? = nil
    /// Tracks currently in the playlist and creation day, used only to tell
    /// same-titled playlists apart.
    var trackCount: Int? = nil
    var createdISO: String? = nil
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
    let artistIsUnknown: Bool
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
         priorSuffix: String?, artist: String?, artistIsUnknown: Bool = false) {
        self.sourcePath = sourcePath
        fingerprint = SnapshotResolver.sourceFingerprint(beside: sourcePath)
        self.startDate = startDate
        self.endDate = endDate
        self.priorStartDate = priorStartDate
        self.priorEndDate = priorEndDate
        self.priorLabel = priorLabel
        self.priorSuffix = priorSuffix
        self.artistIsUnknown = artistIsUnknown
        filter = artistIsUnknown ? nil : artist.map { ArtistFilter(display: $0, key: ListeningDatabase.canonicalArtistKey($0)) }
    }

    func matches(_ snapshot: DashboardSnapshot, sourcePath: String?) -> Bool {
        self.sourcePath == sourcePath
            && snapshot.selectedArtistIsUnknown == artistIsUnknown
            && (artistIsUnknown || snapshot.selectedArtist.map { ListeningDatabase.canonicalArtistKey($0) } == artistKey)
            && CivilDate.fromDayNumber(snapshot.windowStartDayNumber).isoString == startDate
            && CivilDate.fromDayNumber(snapshot.endDayNumber).isoString == endDate
    }

    var currentQuery: ListeningQuery {
        ListeningQuery(
            startDate: startDate,
            endDate: endDate,
            artist: artist,
            artistIsUnknown: artistIsUnknown
        )
    }

    var priorQuery: ListeningQuery? {
        guard let priorStartDate, let priorEndDate else { return nil }
        return ListeningQuery(
            startDate: priorStartDate,
            endDate: priorEndDate,
            artist: artist,
            artistIsUnknown: artistIsUnknown
        )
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
        let startDay = s.windowStartDayNumber
        let endDay = s.endDayNumber
        guard supported(startDay), supported(endDay), startDay <= endDay else { return nil }
        let startDate = CivilDate.fromDayNumber(startDay).isoString
        let endDate = CivilDate.fromDayNumber(endDay).isoString

        var priorStartDay: Int?
        var priorEndDay: Int?
        var priorLabel: String?
        var priorSuffix: String?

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
            artist: s.selectedArtistIsUnknown ? nil : s.selectedArtist,
            artistIsUnknown: s.selectedArtistIsUnknown
        )
    }
}



/// The measure a user asked to inspect from an Overview metric or ranking.
enum HomeMeasure: String, Equatable, Sendable {
    case listeningTime
    case plays
    case songs
    case artists
}

/// One resolved Overview selection shared by metric links, scoped browsers,
/// detail pages, and navigation restoration. Dates are inclusive civil dates
/// already resolved against the imported archive; the artist filter keeps the
/// unknown-artist bucket distinct from "no artist filter".
struct HomeSelection: Equatable, Sendable {
    enum Artist: Equatable, Sendable {
        case none
        case named(String)
        case unknown

        var displayName: String? {
            switch self {
            case .none: return nil
            case .named(let name): return MusicIdentity.display(name) ?? name
            case .unknown: return UnassignedArtistStat.displayName
            }
        }

        var key: String? {
            switch self {
            case .none, .unknown: return nil
            case .named(let name): return ListeningDatabase.canonicalArtistKey(name)
            }
        }

        var isUnknown: Bool {
            if case .unknown = self { return true }
            return false
        }
    }

    let startDate: String
    let endDate: String
    let artist: Artist
    let measure: HomeMeasure
    let scope: MusicDetailScope
    let activityCoverage: ListeningMetricCoverage
    let dailyTracksCoverage: ListeningMetricCoverage

    init(
        startDate: String,
        endDate: String,
        artist: Artist,
        measure: HomeMeasure,
        scope: MusicDetailScope,
        activityCoverage: ListeningMetricCoverage,
        dailyTracksCoverage: ListeningMetricCoverage
    ) {
        self.startDate = startDate
        self.endDate = endDate
        self.artist = artist
        self.measure = measure
        self.scope = scope
        self.activityCoverage = activityCoverage
        self.dailyTracksCoverage = dailyTracksCoverage
    }

    static func resolve(
        store: DashboardStore,
        snapshot s: DashboardSnapshot,
        effectivePeriod: ListeningPeriod?,
        selectedDayISO: String? = nil,
        database: HomeDatabaseState? = nil,
        measure: HomeMeasure
    ) -> HomeSelection {
        let startDay: Int
        let endDay: Int
        let scope: MusicDetailScope
        if let selectedDayISO, let civil = CivilDate.parseISO(selectedDayISO) {
            startDay = civil.dayNumber
            endDay = civil.dayNumber
            scope = MusicDetailScope(
                kind: .dayRange(startISO: selectedDayISO, endISO: selectedDayISO),
                label: civil.monthDayYear
            )
        } else {
            startDay = s.windowStartDayNumber
            endDay = s.endDayNumber
            if let period = effectivePeriod {
                switch period.kind {
                case .year:
                    scope = MusicDetailScope(kind: .year(period.startYear), label: period.title)
                case .month:
                    scope = MusicDetailScope(
                        kind: .month(period.startYear, period.startMonth),
                        label: period.title
                    )
                case .era:
                    let start = CivilDate.fromDayNumber(period.days.lowerBound).isoString
                    let end = CivilDate.fromDayNumber(period.days.upperBound).isoString
                    scope = MusicDetailScope(
                        kind: .dayRange(startISO: start, endISO: end),
                        label: period.title
                    )
                }
            } else if s.range == .allTime {
                scope = .allTime
            } else {
                let start = CivilDate.fromDayNumber(startDay).isoString
                let end = CivilDate.fromDayNumber(endDay).isoString
                let label: String
                switch s.range {
                case .days7: label = "Last 7 days"
                case .days30: label = "Last 30 days"
                case .days90: label = "Last 90 days"
                case .custom:
                    let days = max(1, endDay - startDay + 1)
                    label = "Last \(days) days"
                case .allTime: label = "All Time"
                }
                scope = MusicDetailScope(
                    kind: .dayRange(startISO: start, endISO: end),
                    label: label
                )
            }
        }
        let startDate = CivilDate.fromDayNumber(startDay).isoString
        let endDate = CivilDate.fromDayNumber(endDay).isoString
        let artist: Artist
        if s.selectedArtistIsUnknown {
            artist = .unknown
        } else if let name = s.selectedArtist, !name.isEmpty {
            artist = .named(name)
        } else {
            artist = .none
        }

        var activityCoverage: ListeningMetricCoverage = .none
        var dailyTracksCoverage: ListeningMetricCoverage = .none
        if let database,
           database.request.startDate == startDate,
           database.request.endDate == endDate,
           selectionArtistMatches(artist, request: database.request) {
            let policy = database.coveragePolicy
            activityCoverage = policy.activity.current
            dailyTracksCoverage = policy.dailyTracks.current
        }

        return HomeSelection(
            startDate: startDate,
            endDate: endDate,
            artist: artist,
            measure: measure,
            scope: scope,
            activityCoverage: activityCoverage,
            dailyTracksCoverage: dailyTracksCoverage
        )
    }

    private static func selectionArtistMatches(_ artist: Artist, request: HomeDatabaseRequest) -> Bool {
        switch artist {
        case .none: return !request.artistIsUnknown && request.artist == nil
        case .unknown: return request.artistIsUnknown
        case .named(let name):
            return !request.artistIsUnknown
                && request.artistKey == ListeningDatabase.canonicalArtistKey(name)
        }
    }

    func coverage(for measure: HomeMeasure) -> ListeningMetricCoverage {
        switch measure {
        case .plays:
            return dailyTracksCoverage
        case .songs, .artists, .listeningTime:
            return activityCoverage
        }
    }

    var isAvailable: Bool { coverage(for: measure) != .none }
    var isPartial: Bool { coverage(for: measure) == .partial }

    var dateRangeLabel: String {
        TimeRange.rangeLabel(firstISO: startDate, lastISO: endDate)
    }

    var filterSummary: String {
        if let artistName = artist.displayName, !artistName.isEmpty {
            return "\(dateRangeLabel) · \(artistName)"
        }
        return dateRangeLabel
    }

    var measureLabel: String {
        switch measure {
        case .plays: return "Plays"
        case .songs: return "Listening time"
        case .artists: return "Listening time"
        case .listeningTime: return "Listening time"
        }
    }

    func unavailableMessage() -> String {
        switch measure {
        case .plays:
            return "Daily Tracks plays are not covered for this date range."
        case .songs:
            return "Play Activity listening time is not covered for this date range."
        case .artists:
            return "Play Activity listening time is not covered for this date range."
        case .listeningTime:
            return "Play Activity listening time is not covered for this date range."
        }
    }
}

struct HomeMatchedDelta: Equatable, Sendable {
    let delta: HomeMetricDelta
    let priorValue: Int64
    let priorLabel: String
}

enum HomeDatabaseLoadStage: Hashable, Sendable {
    case prior
    case matchedSongs
    case genres
    case playlists
}

struct HomeDatabaseState: Equatable, Sendable {
    let request: HomeDatabaseRequest
    let current: ListeningSummary
    let prior: ListeningSummary?
    let matchedSongsDelta: HomeMatchedDelta?
    let playlists: [HomePlaylist]?
    let genres: HomeGenreBreakdown?
    let coveragePolicy: HomeCoveragePolicy
    let pendingStages: Set<HomeDatabaseLoadStage>
    /// Stages that ran and threw, leaving their value `nil`. Distinct from a
    /// stage that succeeded with no data (value `nil`, stage not failed).
    let failedStages: Set<HomeDatabaseLoadStage>

    init(
        request: HomeDatabaseRequest,
        current: ListeningSummary,
        prior: ListeningSummary?,
        matchedSongsDelta: HomeMatchedDelta? = nil,
        playlists: [HomePlaylist]? = nil,
        genres: HomeGenreBreakdown? = nil,
        pendingStages: Set<HomeDatabaseLoadStage> = [],
        failedStages: Set<HomeDatabaseLoadStage> = []
    ) {
        self.request = request
        self.current = current
        self.prior = prior
        self.matchedSongsDelta = matchedSongsDelta
        self.playlists = playlists
        self.genres = genres
        self.pendingStages = pendingStages
        self.failedStages = failedStages
        coveragePolicy = HomeCoveragePolicy(request: request, currentSummary: current, priorSummary: prior,
                                            current: EffectiveCoverage(current), prior: prior.map(EffectiveCoverage.init))
    }

    var isComplete: Bool { pendingStages.isEmpty }
    func isPending(_ stage: HomeDatabaseLoadStage) -> Bool { pendingStages.contains(stage) }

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
        guard case let .matched(indices) = comparison,
              let first = indices.first, let last = indices.last else { return nil }
        var curSum: Int64 = 0
        var priSum: Int64 = 0
        for i in indices {
            guard let cur = current.dailyActivity[i].plays, let pri = prior.dailyActivity[i].plays else { return nil }
            curSum = SafeMath.saturatingAdd(curSum, cur)
            priSum = SafeMath.saturatingAdd(priSum, pri)
        }
        guard priSum > 0 else { return nil }
        let (suffix, label) = Self.matchedLabels(
            startISO: prior.dailyActivity[first].date,
            endISO: prior.dailyActivity[last].date,
            isContiguous: indices.rangeView.count == 1,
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

struct HomeDatabaseLoadProgress: Sendable {
    let updates: AsyncStream<HomeDatabaseState>
    let completion: Task<HomeDatabaseState?, Never>

    func cancel() { completion.cancel() }
}

enum HomeDatabaseLoader {
    private static let stageHookLock = NSLock()
    nonisolated(unsafe) private static var stageHook: (@Sendable (HomeDatabaseLoadStage) -> Void)?

    static func setStageHook(_ hook: (@Sendable (HomeDatabaseLoadStage) -> Void)?) {
        stageHookLock.lock()
        stageHook = hook
        stageHookLock.unlock()
    }

    private static func notifyStage(_ stage: HomeDatabaseLoadStage) {
        stageHookLock.lock()
        let hook = stageHook
        stageHookLock.unlock()
        hook?(stage)
    }

    static func loadSync(beside sourcePath: String, request: HomeDatabaseRequest) -> HomeDatabaseState? {
        guard let url = ListeningDatabaseLocation.url(beside: sourcePath) else { return nil }
        return loadSync(url: url, request: request)
    }

    static func loadSync(url: URL, request: HomeDatabaseRequest) -> HomeDatabaseState? {
        loadStateStreaming(url: url, request: request, checkCancellation: false) { _ in }
    }

    static func load(beside sourcePath: String, request: HomeDatabaseRequest) async -> HomeDatabaseState? {
        guard !Task.isCancelled else { return nil }
        let progress = loadProgressively(beside: sourcePath, request: request)
        return await withTaskCancellationHandler {
            await progress.completion.value
        } onCancel: {
            progress.cancel()
        }
    }

    static func load(url: URL, request: HomeDatabaseRequest) async -> HomeDatabaseState? {
        guard !Task.isCancelled else { return nil }
        let progress = loadProgressively(url: url, request: request)
        return await withTaskCancellationHandler {
            await progress.completion.value
        } onCancel: {
            progress.cancel()
        }
    }

    static func loadProgressively(
        beside sourcePath: String,
        request: HomeDatabaseRequest
    ) -> HomeDatabaseLoadProgress {
        let (updates, continuation) = AsyncStream<HomeDatabaseState>.makeStream()
        let completion = Task.detached(priority: .userInitiated) { () -> HomeDatabaseState? in
            defer { continuation.finish() }
            guard !Task.isCancelled else { return nil }
            guard let url = ListeningDatabaseLocation.url(beside: sourcePath) else { return nil }
            guard !Task.isCancelled else { return nil }
            return loadStateStreaming(
                url: url,
                request: request,
                checkCancellation: true
            ) { state in
                continuation.yield(state)
            }
        }
        return HomeDatabaseLoadProgress(updates: updates, completion: completion)
    }

    static func loadProgressively(
        url: URL,
        request: HomeDatabaseRequest
    ) -> HomeDatabaseLoadProgress {
        let (updates, continuation) = AsyncStream<HomeDatabaseState>.makeStream()
        let completion = Task.detached(priority: .userInitiated) { () -> HomeDatabaseState? in
            defer { continuation.finish() }
            guard !Task.isCancelled else { return nil }
            return loadStateStreaming(
                url: url,
                request: request,
                checkCancellation: true
            ) { state in
                continuation.yield(state)
            }
        }
        return HomeDatabaseLoadProgress(updates: updates, completion: completion)
    }

    private static func loadStateStreaming(
        url: URL,
        request: HomeDatabaseRequest,
        checkCancellation: Bool,
        onUpdate: (HomeDatabaseState) -> Void
    ) -> HomeDatabaseState? {
        do {
            return try ListeningDatabase.withReadOnlySession(at: url) { session in
                func checkCancelled() throws {
                    if checkCancellation, Task.isCancelled { throw CancellationError() }
                }
                try checkCancelled()
                let current = try session.load(query: request.currentQuery)
                try checkCancelled()

                let priorQuery = request.priorQuery
                let hasPriorCoverage = priorQuery.map { query in
                    session.coverage.activityCoverage(for: query) != .none
                        || session.coverage.dailyTracksCoverage(for: query) != .none
                } ?? false
                var pending: Set<HomeDatabaseLoadStage> = [.genres, .playlists]
                if hasPriorCoverage { pending.insert(.prior) }
                var failedStages: Set<HomeDatabaseLoadStage> = []

                var state = HomeDatabaseState(
                    request: request,
                    current: current,
                    prior: nil,
                    pendingStages: pending,
                    failedStages: failedStages
                )
                onUpdate(state)

                var prior: ListeningSummary?
                var matchedSongsDelta: HomeMatchedDelta?
                if hasPriorCoverage, let query = priorQuery {
                    notifyStage(.prior)
                    try checkCancelled()
                    prior = try session.load(query: query)
                    try checkCancelled()
                    pending.remove(.prior)
                    let needsMatchedSongs: Bool
                    if let prior,
                       current.activityCoverage != .none, prior.activityCoverage != .none,
                       current.activityCoverage == .partial || prior.activityCoverage == .partial {
                        needsMatchedSongs = true
                        pending.insert(.matchedSongs)
                    } else {
                        needsMatchedSongs = false
                    }
                    state = HomeDatabaseState(
                        request: request,
                        current: current,
                        prior: prior,
                        matchedSongsDelta: nil,
                        pendingStages: pending,
                        failedStages: failedStages
                    )
                    onUpdate(state)
                    if needsMatchedSongs, let prior {
                        notifyStage(.matchedSongs)
                        try checkCancelled()
                        matchedSongsDelta = loadMatchedSongsDelta(
                            session: session,
                            request: request,
                            current: current,
                            prior: prior
                        )
                        try checkCancelled()
                        pending.remove(.matchedSongs)
                        state = HomeDatabaseState(
                            request: request,
                            current: current,
                            prior: prior,
                            matchedSongsDelta: matchedSongsDelta,
                            pendingStages: pending,
                            failedStages: failedStages
                        )
                        onUpdate(state)
                    }
                }

                notifyStage(.genres)
                try checkCancelled()
                let genres: HomeGenreBreakdown?
                do {
                    genres = try HomeDashboardReader.genres(
                        session: session, request: request, current: current)
                } catch {
                    failedStages.insert(.genres)
                    genres = nil
                }
                try checkCancelled()
                pending.remove(.genres)
                state = HomeDatabaseState(
                    request: request,
                    current: current,
                    prior: prior,
                    matchedSongsDelta: matchedSongsDelta,
                    genres: genres,
                    pendingStages: pending,
                    failedStages: failedStages
                )
                onUpdate(state)

                notifyStage(.playlists)
                try checkCancelled()
                let playlists: [HomePlaylist]?
                do {
                    playlists = try session.playlists(query: request.currentQuery)
                } catch {
                    failedStages.insert(.playlists)
                    playlists = nil
                }
                try checkCancelled()
                pending.remove(.playlists)
                return HomeDatabaseState(
                    request: request,
                    current: current,
                    prior: prior,
                    matchedSongsDelta: matchedSongsDelta,
                    playlists: playlists,
                    genres: genres,
                    pendingStages: pending,
                    failedStages: failedStages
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
        guard case let .matched(indices) = policy.activity.comparison,
              let first = indices.first, let last = indices.last else { return nil }
        let isContiguous = indices.rangeView.count == 1
        let curDays = indices.map { current.dailyActivity[$0].date }
        let priDays = indices.map { prior.dailyActivity[$0].date }
        let priStart = prior.dailyActivity[first].date
        let priEnd = prior.dailyActivity[last].date
        guard let priorCount = try? session.distinctSongsCount(
            days: priDays,
            artist: request.artist,
            artistKey: request.artistKey,
            artistIsUnknown: request.artistIsUnknown
        ), priorCount > 0,
              let currentCount = try? session.distinctSongsCount(
            days: curDays,
            artist: request.artist,
            artistKey: request.artistKey,
            artistIsUnknown: request.artistIsUnknown
        ) else {
            return nil
        }
        let (suffix, label) = HomeDatabaseState.matchedLabels(
            startISO: priStart,
            endISO: priEnd,
            isContiguous: isContiguous,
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
}

@MainActor
final class HomeDatabaseCoordinator {
    private(set) var request: HomeDatabaseRequest?
    private(set) var state: HomeDatabaseState?
    private(set) var partialState: HomeDatabaseState?
    /// Latest state suitable for progressive rendering: settled `state` when available,
    /// otherwise the most recent in-flight partial stage for the current request.
    var displayState: HomeDatabaseState? { state ?? partialState }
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
        onProgress: (@MainActor (HomeDatabaseState) -> Void)? = nil,
        onChange: @escaping @MainActor (HomeDatabaseState?) -> Void
    ) -> HomeDatabaseState? {
        guard let next = context, !next.sourcePath.isEmpty else { cancel(); return nil }
        if next != request {
            stopTask()
            request = next
            state = nil
            partialState = nil
            resetFailure()
        }
        guard task == nil else { return nil }
        if let cached = cache[next] {
            state = cached
            partialState = nil
            return cached
        }
        guard failedAttempts < maxLoadAttempts else { return nil }
        startLoad(next, onProgress: onProgress, onChange: onChange)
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
            partialState = nil
            resetFailure()
        } else if task != nil {
            stopTask()
        }
        if let cached = cache[next] {
            resetFailure()
            state = cached
            partialState = nil
            return cached
        }
        guard failedAttempts < maxLoadAttempts else { return nil }
        let loaded = HomeDatabaseLoader.loadSync(beside: next.sourcePath, request: next)
        guard SnapshotResolver.sourceFingerprint(beside: next.sourcePath) == next.fingerprint else {
            cancel()
            return nil
        }
        guard let loaded else {
            state = nil
            partialState = nil
            failedAttempts += 1
            return nil
        }
        resetFailure()
        if cache.count >= maxCacheEntries { cache.removeAll(keepingCapacity: true) }
        cache[next] = loaded
        state = loaded
        partialState = nil
        return loaded
    }

    private func startLoad(
        _ next: HomeDatabaseRequest,
        onProgress: (@MainActor (HomeDatabaseState) -> Void)?,
        onChange: @escaping @MainActor (HomeDatabaseState?) -> Void
    ) {
        let sourcePath = next.sourcePath
        loadToken &+= 1
        let token = loadToken; task?.cancel()
        let progress = HomeDatabaseLoader.loadProgressively(beside: sourcePath, request: next)
        task = Task { [weak self] in
            await withTaskCancellationHandler {
                for await update in progress.updates {
                    guard !Task.isCancelled, let self,
                          self.loadToken == token, self.request == next else { return }
                    guard SnapshotResolver.sourceFingerprint(beside: sourcePath) == next.fingerprint else {
                        self.cancel()
                        return
                    }
                    self.partialState = update
                    onProgress?(update)
                }
                let loaded = await progress.completion.value
                guard !Task.isCancelled, let self,
                      self.loadToken == token, self.request == next else { return }
                self.task = nil
                self.partialState = nil
                guard SnapshotResolver.sourceFingerprint(beside: sourcePath) == next.fingerprint else {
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
            } onCancel: {
                progress.cancel()
            }
        }
    }

    private func stopTask() { task?.cancel(); task = nil; loadToken &+= 1 }
    private func resetFailure() { failedAttempts = 0 }

    func cancel() {
        stopTask()
        request = nil
        state = nil
        partialState = nil
        resetFailure()
    }

    func invalidate() {
        stopTask()
        cache.removeAll()
        resetFailure()
        state = nil
        partialState = nil
        SnapshotResolver.invalidateValidationCache()
    }
}
