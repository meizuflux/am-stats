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

    init(startDate: String, endDate: String, artist: String? = nil, artistKey: String? = nil) {
        self.startDate = startDate
        self.endDate = endDate
        self.artist = artist
        self.artistKey = artistKey
    }
}

/// One aggregated `(genre, artist_name)` bucket for the Home genre breakdown.
/// Rows are returned in the legacy dashboard scan order so genre indexes match.
struct ListeningGenreArtistTotal: Equatable, Sendable {
    let genre: String?
    let artistName: String?
    let milliseconds: Int64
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

    init(
        artistKey: String?,
        songKey: String?,
        title: String,
        artist: String?,
        milliseconds: Int64?,
        plays: Int64?,
        skips: Int64? = nil
    ) {
        self.artistKey = artistKey
        self.songKey = songKey
        self.title = title
        self.artist = artist
        self.milliseconds = milliseconds
        self.plays = plays
        self.skips = skips
    }
}

struct ListeningDayActivity: Equatable, Sendable {
    let date: String
    /// nil means no Play Activity coverage for this day; 0 means covered with no time.
    let milliseconds: Int64?
    /// nil means no Daily Tracks coverage for this day; 0 means covered with no plays.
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
    /// Days in the month inside the Play Activity coverage window.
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

/// One inclusive day in a range for the scrolling calendar journal. Optional
/// metrics keep missing coverage distinct from a covered zero.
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
    /// 7 rows (Monday...Sunday) x 24 local-hour columns. nil when activity coverage is absent.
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
    /// nil means missing activity coverage for the requested range; 0 means covered zero.
    let durationMilliseconds: Int64?
    /// nil means missing Daily Tracks coverage for the requested range; 0 means covered zero.
    let plays: Int64?
    let distinctArtists: Int?
    let distinctSongs: Int?
    let topSongs: [ListeningRankItem]
    let topArtists: [ListeningRankItem]
    let dailyActivity: [ListeningDayActivity]
    let heatmap: ListeningHeatmap
}

enum ListeningDatabaseLocation {
    static let fileName = "listening.duckdb"

    /// True for a direct `listening.duckdb` path or a legacy `dashboard.json`
    /// fixture path. Other paths never resolve snapshot siblings.
    static func acceptsSourcePath(_ sourcePath: String?) -> Bool {
        guard let sourcePath, !sourcePath.isEmpty else { return false }
        let name = URL(fileURLWithPath: sourcePath).lastPathComponent
        return name == fileName || name == "dashboard.json"
    }

    /// Resolves the database for a direct `listening.duckdb` path or beside a
    /// legacy `dashboard.json` fixture. Managed generations must list and
    /// verify the database in their manifest; standalone files resolve only
    /// when they exist. Missing files return nil.
    static func url(beside sourcePath: String?) -> URL? {
        guard let sourcePath, acceptsSourcePath(sourcePath) else { return nil }
        let sourceURL = URL(fileURLWithPath: sourcePath)
        let isDirectDatabase = sourceURL.lastPathComponent == fileName
        let directory = sourceURL.deletingLastPathComponent()
        if SnapshotGeneration.isGeneration(directory) {
            guard let verified = SnapshotGeneration.verifiedListeningDatabase(in: directory) else {
                return nil
            }
            if isDirectDatabase,
               verified.standardizedFileURL.path != sourceURL.standardizedFileURL.path {
                return nil
            }
            return verified
        }
        let url = isDirectDatabase
            ? sourceURL
            : directory.appendingPathComponent(fileName, isDirectory: false)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        return url
    }
}
