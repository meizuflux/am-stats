import Foundation

/// Errors for the private embedded listening database. Messages never include
/// artist names, song titles, or raw query values.
enum ListeningDatabaseError: LocalizedError, Equatable, Sendable {
    case missingDatabase
    case invalidDatabase
    case unsupportedSchema(Int)
    case invalidRange
    case queryFailed

    var errorDescription: String? {
        switch self {
        case .missingDatabase:
            return "The listing database is unavailable."
        case .invalidDatabase:
            return "The listing database could not be read."
        case .unsupportedSchema:
            return "The listing database schema version is unsupported."
        case .invalidRange:
            return "Enter a valid inclusive ISO date range."
        case .queryFailed:
            return "The listing database query failed."
        }
    }
}

struct ListeningQuery: Equatable, Sendable {
    let startDate: String
    let endDate: String
    var artist: String?
    var artistKey: String?
    var artistID: Int64?
    var artistIsUnknown: Bool

    init(
        startDate: String,
        endDate: String,
        artist: String? = nil,
        artistKey: String? = nil,
        artistID: Int64? = nil,
        artistIsUnknown: Bool = false
    ) {
        self.startDate = startDate
        self.endDate = endDate
        self.artist = artist
        self.artistKey = artistKey
        self.artistID = artistID
        self.artistIsUnknown = artistIsUnknown
    }
}

enum ListeningMetricCoverage: String, Equatable, Sendable {
    case full
    case partial
    case none
}

struct ListeningDatabaseCoverage: Equatable, Sendable {
    let activityStartDate: String?
    let activityEndDate: String?
    let dailyTracksAvailable: Bool
    let dailyTracksStartDate: String?
    let dailyTracksThroughDate: String?
    /// Subscription-era scope for this snapshot when the optional export table exists.
    var subscription: SubscriptionScopeInfo? = nil

    /// Window days inside the Play Activity bounds; 0 when unavailable or disjoint.
    func activityDayCount(in query: ListeningQuery) -> Int {
        guard let start = activityStartDate, let end = activityEndDate else { return 0 }
        return Self.dayCount(max(start, query.startDate), min(end, query.endDate))
    }

    /// Window days inside the Daily Tracks bounds; 0 when unavailable or disjoint.
    func dailyTracksDayCount(in query: ListeningQuery) -> Int {
        guard dailyTracksAvailable, let start = dailyTracksStartDate, let end = dailyTracksThroughDate else { return 0 }
        return Self.dayCount(max(start, query.startDate), min(end, query.endDate))
    }

    static func dayCount(_ start: String, _ end: String) -> Int {
        guard let a = CivilDate.parseISO(start), let b = CivilDate.parseISO(end) else { return 0 }
        return max(0, b.dayNumber - a.dayNumber + 1)
    }

    func activityCoverage(for query: ListeningQuery) -> ListeningMetricCoverage {
        Self.coverage(query, start: activityStartDate, end: activityEndDate)
    }

    func dailyTracksCoverage(for query: ListeningQuery) -> ListeningMetricCoverage {
        guard dailyTracksAvailable else { return .none }
        return Self.coverage(
            query,
            start: dailyTracksStartDate,
            end: dailyTracksThroughDate
        )
    }

    static func coverage(
        _ query: ListeningQuery,
        start: String?,
        end: String?
    ) -> ListeningMetricCoverage {
        guard let start, let end, !start.isEmpty, !end.isEmpty else { return .none }
        if query.endDate < start || query.startDate > end { return .none }
        if query.startDate >= start && query.endDate <= end { return .full }
        return .partial
    }
}

struct ListeningRankItem: Equatable, Sendable {
    let artistKey: String?
    let songKey: String?
    let title: String
    let artist: String?
    let milliseconds: Int64?
    let plays: Int64?
    /// Exact Daily Tracks skips when that source covers the range; nil otherwise.
    let skips: Int64?
    let recordingID: Int64?
    let trackID: Int64?
    let artistID: Int64?

    init(
        artistKey: String?,
        songKey: String?,
        title: String,
        artist: String?,
        milliseconds: Int64?,
        plays: Int64?,
        skips: Int64? = nil,
        recordingID: Int64? = nil,
        trackID: Int64? = nil,
        artistID: Int64? = nil
    ) {
        self.artistKey = artistKey
        self.songKey = songKey
        self.title = title
        self.artist = artist
        self.milliseconds = milliseconds
        self.plays = plays
        self.skips = skips
        self.recordingID = recordingID
        self.trackID = trackID
        self.artistID = artistID
    }
}

struct ListeningDayActivity: Equatable, Sendable {
    let date: String
    let milliseconds: Int64?
    let plays: Int64?
}

/// One calendar month of range-scoped listening totals. `totalMilliseconds` and
/// `peakDayISO` are nil when Play Activity does not cover the month at all;
/// `plays`/`skips` are nil when Daily Tracks does not cover it. Plays are never
/// inferred from duration events.
struct ListeningMonthSummary: Equatable, Sendable {
    let year: Int
    let month: Int
    let monthKey: String
    /// Calendar days in the month (28...31), including uncovered outside days.
    let dayCount: Int
    let coveredDayCount: Int
    let activeDays: Int
    let totalMilliseconds: Int64?
    let plays: Int64?
    let skips: Int64?
    let peakDayISO: String?
    let peakMilliseconds: Int64
    let activityCoverage: ListeningMetricCoverage
    let dailyTracksCoverage: ListeningMetricCoverage

    var key: String { monthKey }
    var activeDayCount: Int { activeDays }
    var peakDay: String? { peakDayISO }
    var peakDayMilliseconds: Int64 { peakMilliseconds }
}

struct ListeningDaySummary: Equatable, Sendable {
    let iso: String
    let milliseconds: Int64?
    let plays: Int64?
    let skips: Int64?
    let distinctArtists: Int?
    let distinctSongs: Int?
    let topTrack: ListeningRankItem?
    let topArtist: ListeningRankItem?
    let activityCoverage: ListeningMetricCoverage
    let dailyTracksCoverage: ListeningMetricCoverage

    var date: String { iso }
    var isoDay: String { iso }
    var isActive: Bool { (milliseconds ?? 0) > 0 }
}

/// Single-day detail for the journal drilldown, with the same honest coverage
/// semantics as `ListeningSummary`: missing metrics stay nil instead of zero,
/// and Daily Tracks counters are never fabricated from Play Activity durations.
struct ListeningDayDetail: Equatable, Sendable {
    let iso: String
    let totalMilliseconds: Int64?
    let plays: Int64?
    let skips: Int64?
    let distinctArtists: Int?
    let distinctSongs: Int?
    let topTracks: [ListeningRankItem]
    let topArtists: [ListeningRankItem]
    let activityCoverage: ListeningMetricCoverage
    let dailyTracksCoverage: ListeningMetricCoverage

    var date: String { iso }
    var isoDay: String { iso }
    var milliseconds: Int64? { totalMilliseconds }
    var topSongs: [ListeningRankItem] { topTracks }
}

struct ListeningHeatmap: Equatable, Sendable {
    let values: [[Int64?]]
    let coverage: ListeningMetricCoverage

    static func empty(coverage: ListeningMetricCoverage) -> ListeningHeatmap {
        ListeningHeatmap(
            values: Array(repeating: Array<Int64?>(repeating: nil, count: 24), count: 7),
            coverage: coverage
        )
    }

    var peakMilliseconds: Int64 {
        values.flatMap { $0 }.compactMap { $0 }.max() ?? 0
    }
}

struct ListeningSummary: Equatable, Sendable {
    let query: ListeningQuery
    let coverage: ListeningDatabaseCoverage
    let activityCoverage: ListeningMetricCoverage
    let dailyTracksCoverage: ListeningMetricCoverage
    let durationMilliseconds: Int64?
    let plays: Int64?
    let distinctArtists: Int?
    let distinctSongs: Int?
    let topSongs: [ListeningRankItem]
    let topArtists: [ListeningRankItem]
    let dailyActivity: [ListeningDayActivity]
    let heatmap: ListeningHeatmap

    /// Days in the window inside the Daily Tracks date bounds. A day without
    /// plays inside those bounds is a quiet day, not missing coverage.
    var playsCoveredDayCount: Int { coverage.dailyTracksDayCount(in: query) }
    var windowDayCount: Int { ListeningDatabaseCoverage.dayCount(query.startDate, query.endDate) }
    /// Plays cover only part of the window.
    var playsCoverPartOfWindow: Bool { playsCoveredDayCount > 0 && playsCoveredDayCount < windowDayCount }
    /// Plays cover under half the window: no comparison, rank by listening time.
    var playsCoverageIsSparse: Bool {
        ListeningDatabase.playsCoverageIsSparse(coveredDays: playsCoveredDayCount, windowDays: windowDayCount)
    }
    /// Last window day the Daily Tracks export reaches.
    var playsThroughISO: String? { coverage.dailyTracksThroughDate.map { min($0, query.endDate) } }
}
