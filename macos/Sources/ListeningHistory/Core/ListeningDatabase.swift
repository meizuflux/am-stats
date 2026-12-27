import Darwin
import DuckDB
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

    /// Resolves the optional database beside a literal `dashboard.json`.
    /// Managed generations must list and verify the file in their manifest;
    /// flat/legacy snapshots use the sibling only when it exists. Missing files
    /// return nil so Home keeps its existing JSON rendering.
    static func url(beside sourcePath: String?) -> URL? {
        guard let sourcePath, !sourcePath.isEmpty else { return nil }
        let dashboardURL = URL(fileURLWithPath: sourcePath)
        guard dashboardURL.lastPathComponent == "dashboard.json" else { return nil }
        let directory = dashboardURL.deletingLastPathComponent()
        if SnapshotGeneration.isGeneration(directory) {
            return SnapshotGeneration.verifiedListeningDatabase(in: directory)
        }
        let url = directory.appendingPathComponent(fileName, isDirectory: false)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        return url
    }
}

/// On-disk identity for one read-only DuckDB snapshot file. Device and inode
/// catch atomic replacements that happen to preserve size and modification time.
struct ListeningDatabaseFileIdentity: Hashable, Sendable {
    let path: String
    let byteSize: Int64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64
    let device: UInt64
    let inode: UInt64
}

/// Validated read-only database handle plus the metadata read when it was opened.
struct ReadOnlyDatabaseHandle: Sendable {
    let identity: ListeningDatabaseFileIdentity
    let database: Database
    let metadata: [String: String]
    let coverage: ListeningDatabaseCoverage
}

/// Serializes the single active read-only DuckDB handle. Only one snapshot file
/// is cached at a time: switching snapshot URLs or replacing a file closes the
/// previous handle immediately, and cache growth is bounded to one entry.
final class ReadOnlyDatabaseHandleCache: @unchecked Sendable {
    static let shared = ReadOnlyDatabaseHandleCache()

    private struct ValidatedMetadata {
        let metadata: [String: String]
        let coverage: ListeningDatabaseCoverage
    }

    private struct Entry {
        let identity: ListeningDatabaseFileIdentity
        let database: Database
        var validated: ValidatedMetadata?
    }

    private let lock = NSLock()
    private var current: Entry?
    private var opens = 0

    /// Reuses the cached read-only database for sibling readers that validate
    /// their own schema capability, without requiring core listening metadata.
    func acquireDatabase(for url: URL) throws -> Database {
        let identity = try ListeningDatabase.fileIdentity(at: url)

        lock.lock()
        if let cached = current, cached.identity == identity {
            let database = cached.database
            lock.unlock()
            return database
        }
        let stale = current
        current = nil
        lock.unlock()
        _ = stale

        let opened = try ListeningDatabase.openReadOnlyDatabase(at: url)

        lock.lock()
        opens += 1
        if let cached = current, cached.identity == identity {
            let database = cached.database
            lock.unlock()
            return database
        }
        current = Entry(identity: identity, database: opened, validated: nil)
        lock.unlock()
        return opened
    }

    func acquire(for url: URL) throws -> ReadOnlyDatabaseHandle {
        let identity = try ListeningDatabase.fileIdentity(at: url)

        lock.lock()
        if let cached = current, cached.identity == identity {
            if let validated = cached.validated {
                let handle = ReadOnlyDatabaseHandle(
                    identity: cached.identity,
                    database: cached.database,
                    metadata: validated.metadata,
                    coverage: validated.coverage)
                lock.unlock()
                return handle
            }
            let database = cached.database
            lock.unlock()
            do {
                let validated = try ListeningDatabase.validateReadOnlyDatabase(database)
                let wrapped = ValidatedMetadata(
                    metadata: validated.metadata, coverage: validated.coverage)
                lock.lock()
                if let latest = current, latest.identity == identity {
                    current?.validated = wrapped
                    let handle = ReadOnlyDatabaseHandle(
                        identity: latest.identity,
                        database: latest.database,
                        metadata: validated.metadata,
                        coverage: validated.coverage)
                    lock.unlock()
                    return handle
                }
                lock.unlock()
                return try acquire(for: url)
            } catch {
                lock.lock()
                if current?.identity == identity {
                    current = nil
                }
                lock.unlock()
                throw error
            }
        }
        let stale = current
        current = nil
        lock.unlock()
        _ = stale

        let opened = try ListeningDatabase.openReadOnlyHandle(at: url, identity: identity)

        lock.lock()
        opens += 1
        if let cached = current, cached.identity == identity {
            if let validated = cached.validated {
                let handle = ReadOnlyDatabaseHandle(
                    identity: cached.identity,
                    database: cached.database,
                    metadata: validated.metadata,
                    coverage: validated.coverage)
                lock.unlock()
                return handle
            }
            current?.validated = ValidatedMetadata(
                metadata: opened.metadata, coverage: opened.coverage)
            let handle = ReadOnlyDatabaseHandle(
                identity: cached.identity,
                database: cached.database,
                metadata: opened.metadata,
                coverage: opened.coverage)
            lock.unlock()
            return handle
        }
        current = Entry(
            identity: identity,
            database: opened.database,
            validated: ValidatedMetadata(metadata: opened.metadata, coverage: opened.coverage))
        lock.unlock()
        return opened
    }

    func invalidate() {
        lock.lock()
        let stale = current
        current = nil
        lock.unlock()
        _ = stale
    }

    func entryCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return current == nil ? 0 : 1
    }

    func openCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return opens
    }

    func cachedDatabase(forPath path: String) -> Database? {
        lock.lock()
        defer { lock.unlock() }
        guard let current, current.identity.path == path else { return nil }
        return current.database
    }
}

enum ListeningDatabase {
    static let schemaVersion = 1

    /// Canonical artist key matching exporter `normalize_text` (NFC/case folding
    /// plus whitespace collapse); punctuation, diacritics, width preserved.
    static func canonicalArtistKey(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        let folded = raw.unicodeScalars.allSatisfy(\.isASCII)
            ? raw.lowercased()
            : raw.precomposedStringWithCanonicalMapping
                .folding(options: [.caseInsensitive], locale: nil)
        return folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    fileprivate static func validateRange(_ query: ListeningQuery) throws {
        guard let start = CivilDate.parseISO(query.startDate),
              let end = CivilDate.parseISO(query.endDate),
              CivilDate.isSupported(start),
              CivilDate.isSupported(end),
              start.dayNumber <= end.dayNumber,
              end.dayNumber - start.dayNumber < CivilDate.maximumSupportedSpanDays else {
            throw ListeningDatabaseError.invalidRange
        }
    }

    /// Read-only handle scoped to one coordinated load over a single connection.
    struct Session: Sendable {
        fileprivate let connection: Connection
        fileprivate let metadata: [String: String]
        let coverage: ListeningDatabaseCoverage

        var hasHomeRollups: Bool { metadata["home_rollup_version"] == "1" }

        func playlists(query: ListeningQuery) throws -> [HomePlaylist]? {
            guard metadata["activity_playlist_version"] == "1" else { return nil }
            try ListeningDatabase.validateRange(query)
            let scope = ListeningDatabase.filter(for: query)
            let result = try ListeningDatabase.statement(connection, """
                SELECT COALESCE(first(playlist_title ORDER BY local_date DESC, local_hour DESC,
                                      playlist_title) FILTER (WHERE playlist_title IS NOT NULL),
                                'Untitled playlist'),
                       CAST(SUM(duration_ms) AS BIGINT) AS total
                FROM activity_duration
                WHERE \(scope.sql) AND NULLIF(trim(playlist_id), '') IS NOT NULL
                GROUP BY playlist_id
                ORDER BY total DESC, playlist_id LIMIT 6
                """, scope.binds)
            let titles = result[0].cast(to: String.self)
            let totals = result[1].cast(to: Int64.self)
            return try (0..<result.rowCount).map { index in
                guard let title = titles[index], let ms = totals[index] else {
                    throw ListeningDatabaseError.invalidDatabase
                }
                return HomePlaylist(title: title, listenedMs: ms)
            }
        }

        /// Aggregates window genre totals directly in SQL, grouped by raw genre
        /// and artist so the caller can fold only canonical artist aliases while
        /// retaining every row for window shares.
        func genreArtistTotals(
            startDate: String,
            endDate: String
        ) throws -> [ListeningGenreArtistTotal]? {
            let range = ListeningQuery(startDate: startDate, endDate: endDate)
            try ListeningDatabase.validateRange(range)
            guard metadata["activity_genre_version"] == "1" else { return nil }
            do {
                let result = try ListeningDatabase.statement(connection, """
                    WITH scoped AS (
                        SELECT genre, artist_name, duration_ms,
                               ROW_NUMBER() OVER (ORDER BY local_date, artist_name, genre) AS position
                        FROM activity_duration
                        WHERE local_date BETWEEN ? AND ?
                    )
                    SELECT genre, artist_name,
                           CAST(SUM(duration_ms) AS BIGINT),
                           CAST(MIN(duration_ms) AS BIGINT),
                           CAST(COUNT(duration_ms) AS BIGINT),
                           CAST(COUNT(*) AS BIGINT)
                    FROM scoped
                    GROUP BY genre, artist_name
                    ORDER BY MIN(position)
                    """, [startDate, endDate])
                let genres = result[0].cast(to: String.self)
                let artists = result[1].cast(to: String.self)
                let totals = result[2].cast(to: Int64.self)
                let minimums = result[3].cast(to: Int64.self)
                let durationCounts = result[4].cast(to: Int64.self)
                let rowCounts = result[5].cast(to: Int64.self)
                var output: [ListeningGenreArtistTotal] = []
                output.reserveCapacity(Int(result.rowCount))
                for index in 0..<result.rowCount {
                    let i = DBInt(index)
                    guard let total = totals[i], let minimum = minimums[i],
                          let durationCount = durationCounts[i], let rows = rowCounts[i],
                          minimum > 0, durationCount == rows else {
                        throw ListeningDatabaseError.invalidDatabase
                    }
                    for value in [genres[i], artists[i]].compactMap({ $0 }) {
                        guard value.rangeOfCharacter(from: .newlines.union(.controlCharacters)) == nil else {
                            throw ListeningDatabaseError.invalidDatabase
                        }
                    }
                    output.append(ListeningGenreArtistTotal(
                        genre: genres[i],
                        artistName: artists[i],
                        milliseconds: total
                    ))
                }
                return output
            } catch let error as ListeningDatabaseError {
                throw error
            } catch {
                throw ListeningDatabaseError.invalidDatabase
            }
        }

        /// Keep the whole window for the denominator of each filtered genre.
        func dashboardRows(startDate: String, endDate: String) throws -> [DashboardRow]? {
            let range = ListeningQuery(startDate: startDate, endDate: endDate)
            try ListeningDatabase.validateRange(range)
            guard metadata["activity_genre_version"] == "1" else { return nil }
            do {
                let result = try ListeningDatabase.statement(connection, """
                    SELECT local_date, artist_name, genre, CAST(SUM(duration_ms) AS BIGINT)
                    FROM activity_duration
                    WHERE local_date BETWEEN ? AND ?
                    GROUP BY local_date, artist_name, genre
                    ORDER BY local_date, artist_name, genre
                    """, [startDate, endDate])
                return try HomeDashboardReader.decode(result)
            } catch {
                throw ListeningDatabaseError.invalidDatabase
            }
        }

        func load(query: ListeningQuery) throws -> ListeningSummary {
            try ListeningDatabase.validateRange(query)
            do {
                return try ListeningDatabase.summarize(
                    connection: connection, query: query, metadata: metadata, coverage: coverage)
            } catch let error as ListeningDatabaseError {
                throw error
            } catch {
                throw ListeningDatabaseError.invalidDatabase
            }
        }

        func distinctSongsCount(query: ListeningQuery) throws -> Int {
            try ListeningDatabase.validateRange(query)
            do {
                return try ListeningDatabase.distinctSongsCount(connection: connection, query: query)
            } catch let error as ListeningDatabaseError {
                throw error
            } catch {
                throw ListeningDatabaseError.invalidDatabase
            }
        }
    }

    /// Shared read-only database for sibling readers that validate their own
    /// schema capability. Backed by the same single-entry handle cache.
    static func readOnlyDatabase(at url: URL) throws -> Database {
        try ReadOnlyDatabaseHandleCache.shared.acquireDatabase(for: url)
    }

    /// Reuses the cached read-only handle for the current snapshot file and
    /// opens a fresh connection scoped to `body`. The connection and its
    /// session are released when `body` returns or throws.
    static func withReadOnlySession<T>(at url: URL, _ body: (Session) throws -> T) throws -> T {
        let session: Session
        do {
            let handle = try ReadOnlyDatabaseHandleCache.shared.acquire(for: url)
            let connection = try handle.database.connect()
            session = Session(
                connection: connection,
                metadata: handle.metadata,
                coverage: handle.coverage)
        } catch let error as ListeningDatabaseError {
            throw error
        } catch {
            throw ListeningDatabaseError.invalidDatabase
        }
        return try body(session)
    }

    fileprivate static func fileIdentity(at url: URL) throws -> ListeningDatabaseFileIdentity {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            throw ListeningDatabaseError.missingDatabase
        }
        var info = stat()
        guard url.path.withCString({ stat($0, &info) }) == 0 else {
            throw ListeningDatabaseError.missingDatabase
        }
        return ListeningDatabaseFileIdentity(
            path: url.standardizedFileURL.path,
            byteSize: Int64(info.st_size),
            modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
            modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
            device: UInt64(info.st_dev),
            inode: UInt64(info.st_ino)
        )
    }

    fileprivate static func openReadOnlyDatabase(at url: URL) throws -> Database {
        do {
            let configuration = Database.Configuration()
            try configuration.setValue("READ_ONLY", forKey: "access_mode")
            return try Database(store: .file(at: url), configuration: configuration)
        } catch let error as ListeningDatabaseError {
            throw error
        } catch {
            throw ListeningDatabaseError.invalidDatabase
        }
    }

    fileprivate static func validateReadOnlyDatabase(
        _ database: Database
    ) throws -> (metadata: [String: String], coverage: ListeningDatabaseCoverage) {
        do {
            let connection = try database.connect()
            let metadata = try readMetadata(connection)
            guard let rawVersion = metadata["schema_version"],
                  let version = Int(rawVersion) else {
                throw ListeningDatabaseError.invalidDatabase
            }
            guard version == schemaVersion else {
                throw ListeningDatabaseError.unsupportedSchema(version)
            }
            let coverage = ListeningDatabaseCoverage(
                activityStartDate: validatedDate(metadata["activity_start_date"]),
                activityEndDate: validatedDate(metadata["activity_end_date"]),
                dailyTracksAvailable: metadata["daily_tracks_available"] == "1",
                dailyTracksStartDate: validatedDate(metadata["daily_tracks_start_date"]),
                dailyTracksThroughDate: validatedDate(metadata["daily_tracks_through_date"]))
            return (metadata, coverage)
        } catch let error as ListeningDatabaseError {
            throw error
        } catch {
            throw ListeningDatabaseError.invalidDatabase
        }
    }

    fileprivate static func openReadOnlyHandle(
        at url: URL,
        identity: ListeningDatabaseFileIdentity
    ) throws -> ReadOnlyDatabaseHandle {
        let database = try openReadOnlyDatabase(at: url)
        let (metadata, coverage) = try validateReadOnlyDatabase(database)
        return ReadOnlyDatabaseHandle(
            identity: identity,
            database: database,
            metadata: metadata,
            coverage: coverage)
    }

    /// Clears the cached read-only handle, closing it once no active session
    /// connection retains the database.
    static func invalidateReadOnlyCache() {
        ReadOnlyDatabaseHandleCache.shared.invalidate()
    }

    static func readOnlyCacheEntryCount() -> Int {
        ReadOnlyDatabaseHandleCache.shared.entryCount()
    }

    static func readOnlyCacheOpenCount() -> Int {
        ReadOnlyDatabaseHandleCache.shared.openCount()
    }

    static func readOnlyCachedDatabase(at url: URL) -> Database? {
        ReadOnlyDatabaseHandleCache.shared.cachedDatabase(forPath: url.standardizedFileURL.path)
    }

    static func withReadOnlySessionAsync<T: Sendable>(
        at url: URL, _ body: @escaping @Sendable (Session) throws -> T
    ) async throws -> T {
        try await Task.detached(priority: .userInitiated) {
            try withReadOnlySession(at: url, body)
        }.value
    }

    static func load(at url: URL, query: ListeningQuery) throws -> ListeningSummary {
        try validateRange(query)
        return try withReadOnlySession(at: url) { try $0.load(query: query) }
    }

    /// Opens, queries, and closes the read-only database away from the main thread.
    static func loadAsync(at url: URL, query: ListeningQuery) async throws -> ListeningSummary {
        try await Task.detached(priority: .userInitiated) {
            try load(at: url, query: query)
        }.value
    }

    /// Returns the distinct song count from `activity_duration` for an inclusive date range.
    static func distinctSongsCount(at url: URL, query: ListeningQuery) throws -> Int {
        try validateRange(query)
        return try withReadOnlySession(at: url) { try $0.distinctSongsCount(query: query) }
    }

    fileprivate static func distinctSongsCount(connection: Connection, query: ListeningQuery) throws -> Int {
        let queryFilter = filter(for: query)
        let sql = """
            SELECT CAST(COUNT(DISTINCT CASE WHEN song_key IS NOT NULL
                THEN COALESCE(artist_key, '') || CHR(31) || song_key END) AS BIGINT)
            FROM activity_duration
            WHERE \(queryFilter.sql)
            """
        return Int(try scalarInt64(connection, sql, queryFilter.binds))
    }

    // MARK: - Calendar journal queries

    /// Inclusive calendar-month summaries for every month in `yearRange`.
    /// Missing months are still returned with `.none` coverage and nil totals.
    static func monthSummaries(
        at url: URL,
        yearRange: ClosedRange<Int>
    ) throws -> [ListeningMonthSummary] {
        let years = try validatedYearRange(yearRange)
        return try buildMonthSummaries(at: url, years: years)
    }

    static func monthSummaries(
        at url: URL,
        yearRange: Range<Int>
    ) throws -> [ListeningMonthSummary] {
        guard !yearRange.isEmpty else { return [] }
        return try monthSummaries(at: url, yearRange: yearRange.lowerBound...(yearRange.upperBound - 1))
    }

    static func monthSummaries(
        yearRange: ClosedRange<Int>,
        at url: URL
    ) throws -> [ListeningMonthSummary] {
        try monthSummaries(at: url, yearRange: yearRange)
    }

    static func monthSummaries(
        yearRange: Range<Int>,
        at url: URL
    ) throws -> [ListeningMonthSummary] {
        try monthSummaries(at: url, yearRange: yearRange)
    }

    /// Inclusive per-day summaries for the scrolling journal. Every day in
    /// `[startISO, endISO]` is returned; uncovered days keep nil metrics.
    static func dayRangeSummaries(
        at url: URL,
        startISO: String,
        endISO: String
    ) throws -> [ListeningDaySummary] {
        let bounds = try validatedDayBounds(startISO: startISO, endISO: endISO)
        return try withValidatedDatabase(at: url) { connection, coverage in
            let filter = QueryFilter(
                sql: "local_date >= ? AND local_date <= ?",
                binds: [startISO, endISO]
            )
            let activityTotals = try loadActivityDayTotals(
                connection: connection,
                filter: filter
            )
            let playTotals = try loadPlayDayTotals(
                connection: connection,
                filter: filter
            )
            let topTracks = try loadDailyTopTracks(
                connection: connection,
                filter: filter,
                coverage: coverage
            )
            let topArtists = try loadDailyTopArtists(
                connection: connection,
                filter: filter,
                coverage: coverage
            )

            var summaries: [ListeningDaySummary] = []
            summaries.reserveCapacity(bounds.end - bounds.start + 1)
            for dayNumber in bounds.start...bounds.end {
                let iso = CivilDate.fromDayNumber(dayNumber).isoString
                let query = ListeningQuery(startDate: iso, endDate: iso)
                let activityCoverage = coverage.activityCoverage(for: query)
                let dailyCoverage = coverage.dailyTracksCoverage(for: query)
                let activity = activityCoverage == .none ? nil : activityTotals[iso]
                let plays = dailyCoverage == .none ? nil : playTotals[iso]
                summaries.append(
                    ListeningDaySummary(
                        iso: iso,
                        milliseconds: activity?.milliseconds,
                        plays: plays?.plays,
                        skips: plays?.skips,
                        distinctArtists: activity?.distinctArtists,
                        distinctSongs: activity?.distinctSongs,
                        topTrack: topTracks[iso],
                        topArtist: topArtists[iso],
                        activityCoverage: activityCoverage,
                        dailyTracksCoverage: dailyCoverage
                    )
                )
            }
            return summaries
        }
    }

    static func dayRangeSummaries(
        startISO: String,
        endISO: String,
        at url: URL
    ) throws -> [ListeningDaySummary] {
        try dayRangeSummaries(at: url, startISO: startISO, endISO: endISO)
    }

    /// Top tracks/artists plus exact counters for one day. `plays`/`skips` and
    /// ranked play fields stay nil unless Daily Tracks covers that day.
    static func dayDetail(
        at url: URL,
        iso: String
    ) throws -> ListeningDayDetail {
        guard let civil = CivilDate.parseISO(iso), CivilDate.isSupported(civil) else {
            throw ListeningDatabaseError.invalidRange
        }
        let normalized = civil.isoString
        return try withValidatedDatabase(at: url) { connection, coverage in
            let query = ListeningQuery(startDate: normalized, endDate: normalized)
            let queryFilter = filter(for: query)
            let activityCoverage = coverage.activityCoverage(for: query)
            let dailyCoverage = coverage.dailyTracksCoverage(for: query)

            var totalMilliseconds: Int64?
            var distinctArtists: Int?
            var distinctSongs: Int?
            if activityCoverage != .none {
                let sql = """
                    SELECT
                        CAST(COALESCE(SUM(duration_ms), 0) AS BIGINT),
                        CAST(COUNT(DISTINCT artist_key) AS BIGINT),
                        CAST(COUNT(DISTINCT CASE WHEN song_key IS NOT NULL
                            THEN COALESCE(artist_key, '') || CHR(31) || song_key END) AS BIGINT)
                    FROM activity_duration
                    WHERE \(queryFilter.sql)
                    """
                let result = try statement(connection, sql, queryFilter.binds)
                if result.rowCount > 0 {
                    totalMilliseconds = result[0].cast(to: Int64.self)[0] ?? 0
                    distinctArtists = Int(result[1].cast(to: Int64.self)[0] ?? 0)
                    distinctSongs = Int(result[2].cast(to: Int64.self)[0] ?? 0)
                } else {
                    totalMilliseconds = 0
                    distinctArtists = 0
                    distinctSongs = 0
                }
            }

            var plays: Int64?
            var skips: Int64?
            if dailyCoverage != .none {
                let sql = """
                    SELECT
                        CAST(COALESCE(SUM(plays), 0) AS BIGINT),
                        CAST(COALESCE(SUM(skips), 0) AS BIGINT)
                    FROM daily_song_plays
                    WHERE \(queryFilter.sql)
                    """
                let result = try statement(connection, sql, queryFilter.binds)
                if result.rowCount > 0 {
                    plays = result[0].cast(to: Int64.self)[0] ?? 0
                    skips = result[1].cast(to: Int64.self)[0] ?? 0
                } else {
                    plays = 0
                    skips = 0
                }
            }

            let tracks = try loadTopSongs(
                connection: connection,
                filter: queryFilter,
                activityCoverage: activityCoverage,
                dailyCoverage: dailyCoverage
            )
            let artists = try loadTopArtists(
                connection: connection,
                filter: queryFilter,
                activityCoverage: activityCoverage,
                dailyCoverage: dailyCoverage
            )
            return ListeningDayDetail(
                iso: normalized,
                totalMilliseconds: totalMilliseconds,
                plays: plays,
                skips: skips,
                distinctArtists: distinctArtists,
                distinctSongs: distinctSongs,
                topTracks: tracks,
                topArtists: artists,
                activityCoverage: activityCoverage,
                dailyTracksCoverage: dailyCoverage
            )
        }
    }

    static func dayDetail(
        iso: String,
        at url: URL
    ) throws -> ListeningDayDetail {
        try dayDetail(at: url, iso: iso)
    }

    private struct DayActivityTotal {
        let milliseconds: Int64
        let distinctArtists: Int
        let distinctSongs: Int
    }

    private struct DayPlayTotal {
        let plays: Int64
        let skips: Int64
    }

    private static func validatedDayBounds(
        startISO: String,
        endISO: String
    ) throws -> (start: Int, end: Int) {
        guard let start = CivilDate.parseISO(startISO),
              let end = CivilDate.parseISO(endISO),
              CivilDate.isSupported(start),
              CivilDate.isSupported(end),
              start.dayNumber <= end.dayNumber,
              end.dayNumber - start.dayNumber < CivilDate.maximumSupportedSpanDays else {
            throw ListeningDatabaseError.invalidRange
        }
        return (start.dayNumber, end.dayNumber)
    }

    private static func validatedYearRange(_ range: ClosedRange<Int>) throws -> [Int] {
        guard range.lowerBound <= range.upperBound,
              CivilDate.supportedYears.contains(range.lowerBound),
              CivilDate.supportedYears.contains(range.upperBound) else {
            throw ListeningDatabaseError.invalidRange
        }
        let start = CivilDate(year: range.lowerBound, month: 1, day: 1)
        let end = CivilDate(year: range.upperBound, month: 12, day: 31)
        guard end.dayNumber - start.dayNumber < CivilDate.maximumSupportedSpanDays else {
            throw ListeningDatabaseError.invalidRange
        }
        return Array(range)
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        let nextYear = month == 12 ? year + 1 : year
        let nextMonth = month == 12 ? 1 : month + 1
        return CivilDate(year: nextYear, month: nextMonth, day: 1).dayNumber
            - CivilDate(year: year, month: month, day: 1).dayNumber
    }

    private static func withValidatedDatabase<T>(
        at url: URL,
        _ body: (Connection, ListeningDatabaseCoverage) throws -> T
    ) throws -> T {
        do {
            let handle = try ReadOnlyDatabaseHandleCache.shared.acquire(for: url)
            let connection = try handle.database.connect()
            let result = try body(connection, handle.coverage)
            withExtendedLifetime(connection) {}
            return result
        } catch let error as ListeningDatabaseError {
            throw error
        } catch {
            throw ListeningDatabaseError.invalidDatabase
        }
    }

    private static func buildMonthSummaries(
        at url: URL,
        years: [Int]
    ) throws -> [ListeningMonthSummary] {
        guard let firstYear = years.first, let lastYear = years.last else { return [] }
        let firstISO = CivilDate(year: firstYear, month: 1, day: 1).isoString
        let lastISO = CivilDate(year: lastYear, month: 12, day: 31).isoString
        return try withValidatedDatabase(at: url) { connection, coverage in
            let filter = QueryFilter(
                sql: "local_date >= ? AND local_date <= ?",
                binds: [firstISO, lastISO]
            )
            let activityDays = try loadActivityDayTotals(
                connection: connection,
                filter: filter
            )
            let playDays = try loadPlayDayTotals(
                connection: connection,
                filter: filter
            )

            var summaries: [ListeningMonthSummary] = []
            summaries.reserveCapacity(years.count * 12)
            for year in years {
                for month in 1...12 {
                    let dayCount = daysInMonth(year: year, month: month)
                    let firstISO = CivilDate(year: year, month: month, day: 1).isoString
                    let lastISO = CivilDate(year: year, month: month, day: dayCount).isoString
                    let monthQuery = ListeningQuery(startDate: firstISO, endDate: lastISO)
                    let activityCoverage = coverage.activityCoverage(for: monthQuery)
                    let dailyCoverage = coverage.dailyTracksCoverage(for: monthQuery)

                    var coveredDays = 0
                    var totalMilliseconds: Int64 = 0
                    var activeDays = 0
                    var peakDayISO: String?
                    var peakMilliseconds: Int64 = 0
                    if activityCoverage != .none {
                        for day in 1...dayCount {
                            let iso = CivilDate(year: year, month: month, day: day).isoString
                            guard covered(
                                iso,
                                start: coverage.activityStartDate,
                                end: coverage.activityEndDate
                            ) else { continue }
                            coveredDays += 1
                            let milliseconds = activityDays[iso]?.milliseconds ?? 0
                            totalMilliseconds += milliseconds
                            if milliseconds > 0 {
                                activeDays += 1
                                let isLaterTie = milliseconds == peakMilliseconds
                                    && (peakDayISO.map { iso > $0 } ?? true)
                                if milliseconds > peakMilliseconds || isLaterTie {
                                    peakMilliseconds = milliseconds
                                    peakDayISO = iso
                                }
                            }
                        }
                    }

                    var plays: Int64?
                    var skips: Int64?
                    if dailyCoverage != .none {
                        var playTotal: Int64 = 0
                        var skipTotal: Int64 = 0
                        for day in 1...dayCount {
                            let iso = CivilDate(year: year, month: month, day: day).isoString
                            guard covered(
                                iso,
                                start: coverage.dailyTracksStartDate,
                                end: coverage.dailyTracksThroughDate
                            ), let dayPlays = playDays[iso] else { continue }
                            playTotal += dayPlays.plays
                            skipTotal += dayPlays.skips
                        }
                        plays = playTotal
                        skips = skipTotal
                    }

                    summaries.append(
                        ListeningMonthSummary(
                            year: year,
                            month: month,
                            monthKey: String(format: "%04d-%02d", year, month),
                            dayCount: dayCount,
                            coveredDayCount: coveredDays,
                            activeDays: activeDays,
                            totalMilliseconds: activityCoverage == .none ? nil : totalMilliseconds,
                            plays: plays,
                            skips: skips,
                            peakDayISO: activityCoverage == .none ? nil : peakDayISO,
                            peakMilliseconds: activityCoverage == .none ? 0 : peakMilliseconds,
                            activityCoverage: activityCoverage,
                            dailyTracksCoverage: dailyCoverage
                        )
                    )
                }
            }
            return summaries
        }
    }

    private static func loadActivityDayTotals(
        connection: Connection,
        filter: QueryFilter
    ) throws -> [String: DayActivityTotal] {
        let sql = """
            SELECT
                local_date,
                CAST(SUM(duration_ms) AS BIGINT),
                CAST(COUNT(DISTINCT artist_key) AS BIGINT),
                CAST(COUNT(DISTINCT CASE WHEN song_key IS NOT NULL
                    THEN COALESCE(artist_key, '') || CHR(31) || song_key END) AS BIGINT)
            FROM activity_duration
            WHERE \(filter.sql)
            GROUP BY local_date
            """
        let result = try statement(connection, sql, filter.binds)
        let dates = result[0].cast(to: String.self)
        let totals = result[1].cast(to: Int64.self)
        let artists = result[2].cast(to: Int64.self)
        let songs = result[3].cast(to: Int64.self)
        var output: [String: DayActivityTotal] = [:]
        for (index, total) in totals.enumerated() {
            guard let date = dates[DBInt(index)], let total else { continue }
            output[date] = DayActivityTotal(
                milliseconds: total,
                distinctArtists: Int(artists[DBInt(index)] ?? 0),
                distinctSongs: Int(songs[DBInt(index)] ?? 0)
            )
        }
        return output
    }

    private static func loadPlayDayTotals(
        connection: Connection,
        filter: QueryFilter
    ) throws -> [String: DayPlayTotal] {
        let sql = """
            SELECT
                local_date,
                CAST(SUM(plays) AS BIGINT),
                CAST(SUM(skips) AS BIGINT)
            FROM daily_song_plays
            WHERE \(filter.sql)
            GROUP BY local_date
            """
        let result = try statement(connection, sql, filter.binds)
        let dates = result[0].cast(to: String.self)
        let plays = result[1].cast(to: Int64.self)
        let skips = result[2].cast(to: Int64.self)
        var output: [String: DayPlayTotal] = [:]
        for (index, dayPlays) in plays.enumerated() {
            guard let date = dates[DBInt(index)], let dayPlays else { continue }
            output[date] = DayPlayTotal(
                plays: dayPlays,
                skips: skips[DBInt(index)] ?? 0
            )
        }
        return output
    }

    private struct DaySongKey: Hashable {
        let date: String
        let artistKey: String?
        let songKey: String?
    }

    private struct DayArtistKey: Hashable {
        let date: String
        let artistKey: String?
    }

    private struct RawRankAggregate {
        var artistKey: String?
        var artistName: String?
        var songKey: String?
        var songTitle: String?
        var milliseconds: Int64 = 0
        var plays: Int64 = 0
        var skips: Int64 = 0
    }

    private static func loadDailyTopTracks(
        connection: Connection,
        filter: QueryFilter,
        coverage: ListeningDatabaseCoverage
    ) throws -> [String: ListeningRankItem] {
        var aggregates: [DaySongKey: RawRankAggregate] = [:]
        let activitySQL = """
            SELECT local_date, artist_key, song_key,
                   MAX(artist_name), MAX(song_title),
                   CAST(SUM(duration_ms) AS BIGINT)
            FROM activity_duration
            WHERE \(filter.sql) AND song_key IS NOT NULL
            GROUP BY local_date, artist_key, song_key
            """
        let activity = try statement(connection, activitySQL, filter.binds)
        let activityDates = activity[0].cast(to: String.self)
        let activityArtists = activity[1].cast(to: String.self)
        let activitySongs = activity[2].cast(to: String.self)
        let activityArtistNames = activity[3].cast(to: String.self)
        let activitySongTitles = activity[4].cast(to: String.self)
        let activityTotals = activity[5].cast(to: Int64.self)
        for (index, total) in activityTotals.enumerated() {
            guard let date = activityDates[DBInt(index)],
                  let total else { continue }
            let key = DaySongKey(
                date: date,
                artistKey: activityArtists[DBInt(index)],
                songKey: activitySongs[DBInt(index)]
            )
            var aggregate = aggregates[key] ?? RawRankAggregate()
            aggregate.artistKey = key.artistKey
            aggregate.songKey = key.songKey
            if let name = activityArtistNames[DBInt(index)] { aggregate.artistName = name }
            let title = activitySongTitles[DBInt(index)]
            if let title { aggregate.songTitle = title }
            aggregate.milliseconds += total
            aggregates[key] = aggregate
        }

        let playSQL = """
            SELECT local_date, artist_key, song_key,
                   MAX(artist_name), MAX(song_title),
                   CAST(SUM(plays) AS BIGINT),
                   CAST(SUM(skips) AS BIGINT)
            FROM daily_song_plays
            WHERE \(filter.sql)
            GROUP BY local_date, artist_key, song_key
            """
        let plays = try statement(connection, playSQL, filter.binds)
        let playDates = plays[0].cast(to: String.self)
        let playArtists = plays[1].cast(to: String.self)
        let playSongs = plays[2].cast(to: String.self)
        let playArtistNames = plays[3].cast(to: String.self)
        let playSongTitles = plays[4].cast(to: String.self)
        let playTotals = plays[5].cast(to: Int64.self)
        let skipTotals = plays[6].cast(to: Int64.self)
        for (index, total) in playTotals.enumerated() {
            guard let date = playDates[DBInt(index)], let total else { continue }
            let key = DaySongKey(
                date: date,
                artistKey: playArtists[DBInt(index)],
                songKey: playSongs[DBInt(index)]
            )
            var aggregate = aggregates[key] ?? RawRankAggregate()
            aggregate.artistKey = key.artistKey
            aggregate.songKey = key.songKey
            if let name = playArtistNames[DBInt(index)] { aggregate.artistName = name }
            if let title = playSongTitles[DBInt(index)] { aggregate.songTitle = title }
            aggregate.plays += total
            aggregate.skips += skipTotals[DBInt(index)] ?? 0
            aggregates[key] = aggregate
        }

        var grouped: [String: [ListeningRankItem]] = [:]
        for (key, aggregate) in aggregates {
            let query = ListeningQuery(startDate: key.date, endDate: key.date)
            let activityCoverage = coverage.activityCoverage(for: query)
            let dailyCoverage = coverage.dailyTracksCoverage(for: query)
            guard activityCoverage != .none || dailyCoverage != .none else { continue }
            let item = ListeningRankItem(
                artistKey: aggregate.artistKey,
                songKey: aggregate.songKey,
                title: aggregate.songTitle ?? aggregate.songKey ?? "",
                artist: aggregate.artistName,
                milliseconds: activityCoverage == .none ? nil : aggregate.milliseconds,
                plays: dailyCoverage == .none ? nil : aggregate.plays,
                skips: dailyCoverage == .none ? nil : aggregate.skips
            )
            grouped[key.date, default: []].append(item)
        }
        return grouped.mapValues { orderedSongRanks($0).first }
            .compactMapValues { $0 }
    }

    private static func loadDailyTopArtists(
        connection: Connection,
        filter: QueryFilter,
        coverage: ListeningDatabaseCoverage
    ) throws -> [String: ListeningRankItem] {
        var aggregates: [DayArtistKey: RawRankAggregate] = [:]
        let activitySQL = """
            SELECT local_date, artist_key, MAX(artist_name),
                   CAST(SUM(duration_ms) AS BIGINT)
            FROM activity_duration
            WHERE \(filter.sql) AND artist_key IS NOT NULL
            GROUP BY local_date, artist_key
            """
        let activity = try statement(connection, activitySQL, filter.binds)
        let activityDates = activity[0].cast(to: String.self)
        let activityArtists = activity[1].cast(to: String.self)
        let activityNames = activity[2].cast(to: String.self)
        let activityTotals = activity[3].cast(to: Int64.self)
        for (index, total) in activityTotals.enumerated() {
            guard let date = activityDates[DBInt(index)], let total else { continue }
            let key = DayArtistKey(date: date, artistKey: activityArtists[DBInt(index)])
            var aggregate = aggregates[key] ?? RawRankAggregate()
            aggregate.artistKey = key.artistKey
            if let name = activityNames[DBInt(index)] { aggregate.artistName = name }
            aggregate.milliseconds += total
            aggregates[key] = aggregate
        }

        let playSQL = """
            SELECT local_date, artist_key, MAX(artist_name),
                   CAST(SUM(plays) AS BIGINT),
                   CAST(SUM(skips) AS BIGINT)
            FROM daily_song_plays
            WHERE \(filter.sql) AND artist_key IS NOT NULL
            GROUP BY local_date, artist_key
            """
        let plays = try statement(connection, playSQL, filter.binds)
        let playDates = plays[0].cast(to: String.self)
        let playArtists = plays[1].cast(to: String.self)
        let playNames = plays[2].cast(to: String.self)
        let playTotals = plays[3].cast(to: Int64.self)
        let skipTotals = plays[4].cast(to: Int64.self)
        for (index, total) in playTotals.enumerated() {
            guard let date = playDates[DBInt(index)], let total else { continue }
            let key = DayArtistKey(date: date, artistKey: playArtists[DBInt(index)])
            var aggregate = aggregates[key] ?? RawRankAggregate()
            aggregate.artistKey = key.artistKey
            if let name = playNames[DBInt(index)] { aggregate.artistName = name }
            aggregate.plays += total
            aggregate.skips += skipTotals[DBInt(index)] ?? 0
            aggregates[key] = aggregate
        }

        var grouped: [String: [ListeningRankItem]] = [:]
        for (key, aggregate) in aggregates {
            let query = ListeningQuery(startDate: key.date, endDate: key.date)
            let activityCoverage = coverage.activityCoverage(for: query)
            let dailyCoverage = coverage.dailyTracksCoverage(for: query)
            guard activityCoverage != .none || dailyCoverage != .none else { continue }
            let item = ListeningRankItem(
                artistKey: aggregate.artistKey,
                songKey: nil,
                title: aggregate.artistName ?? aggregate.artistKey ?? "",
                artist: nil,
                milliseconds: activityCoverage == .none ? nil : aggregate.milliseconds,
                plays: dailyCoverage == .none ? nil : aggregate.plays,
                skips: dailyCoverage == .none ? nil : aggregate.skips
            )
            grouped[key.date, default: []].append(item)
        }
        return grouped.mapValues { orderedArtistRanks($0).first }
            .compactMapValues { $0 }
    }

    private static func validatedDate(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, let date = CivilDate.parseISO(raw),
              CivilDate.isSupported(date) else { return nil }
        return raw
    }

    private static func readMetadata(_ connection: Connection) throws -> [String: String] {
        let result = try connection.query("SELECT key, value FROM metadata")
        guard result.columnCount == 2 else { throw ListeningDatabaseError.invalidDatabase }
        let keys = result[0].cast(to: String.self)
        let values = result[1].cast(to: String.self)
        var metadata: [String: String] = [:]
        for (key, value) in zip(keys, values) {
            if let key, let value { metadata[key] = value }
        }
        return metadata
    }

    private struct QueryFilter {
        let sql: String
        let binds: [String?]
    }

    private static func filter(for query: ListeningQuery) -> QueryFilter {
        var conditions = ["local_date >= ?", "local_date <= ?"]
        var binds: [String?] = [query.startDate, query.endDate]
        if let artistKey = query.artistKey, !artistKey.isEmpty {
            conditions.append("artist_key = ?")
            binds.append(canonicalArtistKey(artistKey))
        }
        if let artist = query.artist, !artist.isEmpty {
            conditions.append("artist_key = ?")
            binds.append(canonicalArtistKey(artist))
        }
        return QueryFilter(sql: conditions.joined(separator: " AND "), binds: binds)
    }

    private static func statement(
        _ connection: Connection,
        _ sql: String,
        _ binds: [String?]
    ) throws -> ResultSet {
        let prepared = try PreparedStatement(connection: connection, query: sql)
        for (index, value) in binds.enumerated() {
            try prepared.bind(value as String?, at: index + 1)
        }
        return try prepared.execute()
    }

    private static func scalarInt64(
        _ connection: Connection,
        _ sql: String,
        _ binds: [String?]
    ) throws -> Int64 {
        let result = try statement(connection, sql, binds)
        guard result.rowCount > 0 else { return 0 }
        return result[0].cast(to: Int64.self)[0] ?? 0
    }

    private struct ActivityAggregates {
        var duration: Int64 = 0
        var distinctArtists = 0
        var distinctSongs = 0
        var daily: [String: Int64] = [:]
        var heatmap: ListeningHeatmap = .empty(coverage: .none)
    }

    private struct PlayAggregates {
        var plays: Int64 = 0
        var daily: [String: Int64] = [:]
    }

    /// Returns the precomputed Home rollup `period_key` (`"all"`, `"YYYY"`, or
    /// `"YYYY-MM"`) when the query is unfiltered and matches a supported window.
    /// Artist filters and arbitrary rolling/custom/YTD ranges return nil and
    /// fall back to live SQL aggregation.
    static func rollupPeriodKey(
        for query: ListeningQuery,
        coverage: ListeningDatabaseCoverage
    ) -> String? {
        guard (query.artist == nil || query.artist!.isEmpty),
              (query.artistKey == nil || query.artistKey!.isEmpty),
              let start = CivilDate.parseISO(query.startDate),
              let end = CivilDate.parseISO(query.endDate) else { return nil }

        var spanStarts: [String] = []
        var spanEnds: [String] = []
        if let s = coverage.activityStartDate, let e = coverage.activityEndDate, s <= e {
            spanStarts.append(s)
            spanEnds.append(e)
        }
        if coverage.dailyTracksAvailable,
           let s = coverage.dailyTracksStartDate, let e = coverage.dailyTracksThroughDate, s <= e {
            spanStarts.append(s)
            spanEnds.append(e)
        }
        guard let unionStart = spanStarts.min(), let unionEnd = spanEnds.max(),
              let unionStartDate = CivilDate.parseISO(unionStart),
              let unionEndDate = CivilDate.parseISO(unionEnd) else { return nil }

        if query.startDate <= unionStart && query.endDate >= unionEnd {
            return "all"
        }

        if start.year == end.year {
            let year = start.year
            let yearStart = String(format: "%04d-01-01", year)
            let yearEnd = String(format: "%04d-12-31", year)
            let startsAtBound = query.startDate == yearStart
                || (year == unionStartDate.year && query.startDate <= unionStart)
            let endsAtBound = query.endDate == yearEnd
                || (year == unionEndDate.year && query.endDate >= unionEnd)
            if startsAtBound && endsAtBound {
                return String(format: "%04d", year)
            }

            if start.month == end.month {
                let month = start.month
                let monthStart = String(format: "%04d-%02d-01", year, month)
                let nextYear = month == 12 ? year + 1 : year
                let nextMonth = month == 12 ? 1 : month + 1
                let monthDays = CivilDate(year: nextYear, month: nextMonth, day: 1).dayNumber
                    - CivilDate(year: year, month: month, day: 1).dayNumber
                let monthEnd = String(format: "%04d-%02d-%02d", year, month, monthDays)
                let startsAtMonthBound = query.startDate == monthStart
                    || (year == unionStartDate.year && month == unionStartDate.month
                        && query.startDate <= unionStart)
                let endsAtMonthBound = query.endDate == monthEnd
                    || (year == unionEndDate.year && month == unionEndDate.month
                        && query.endDate >= unionEnd)
                if startsAtMonthBound && endsAtMonthBound {
                    return String(format: "%04d-%02d", year, month)
                }
            }
        }
        return nil
    }

    private static func summarizeFromRollups(
        connection: Connection,
        query: ListeningQuery,
        periodKey: String,
        coverage: ListeningDatabaseCoverage,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage
    ) -> ListeningSummary? {
        do {
            let summaryResult = try statement(connection, """
                SELECT CAST(duration_ms AS BIGINT),
                       CAST(plays AS BIGINT),
                       CAST(distinct_artists AS BIGINT),
                       CAST(distinct_songs AS BIGINT)
                FROM home_summary
                WHERE period_key = ?
                """, [periodKey])

            var duration: Int64?
            var plays: Int64?
            var distinctArtists: Int?
            var distinctSongs: Int?
            if summaryResult.rowCount == 1 {
                let rowDuration = summaryResult[0].cast(to: Int64.self)[0]
                let rowPlays = summaryResult[1].cast(to: Int64.self)[0]
                let rowArtists = summaryResult[2].cast(to: Int64.self)[0]
                let rowSongs = summaryResult[3].cast(to: Int64.self)[0]
                guard (activityCoverage == .none) == (rowDuration == nil),
                      (activityCoverage == .none) == (rowArtists == nil),
                      (activityCoverage == .none) == (rowSongs == nil),
                      (dailyCoverage == .none) == (rowPlays == nil) else {
                    return nil
                }
                duration = rowDuration
                plays = rowPlays
                distinctArtists = rowArtists.map { Int($0) }
                distinctSongs = rowSongs.map { Int($0) }
            } else if summaryResult.rowCount == 0,
                      activityCoverage == .none && dailyCoverage == .none {
                duration = nil
                plays = nil
                distinctArtists = nil
                distinctSongs = nil
            } else {
                return nil
            }

            var activityByDate: [String: Int64] = [:]
            var playsByDate: [String: Int64] = [:]
            if activityCoverage != .none || dailyCoverage != .none {
                let dailyResult = try statement(connection, """
                    SELECT local_date, CAST(duration_ms AS BIGINT), CAST(plays AS BIGINT)
                    FROM home_daily
                    WHERE local_date >= ? AND local_date <= ?
                    """, [query.startDate, query.endDate])
                let dates = dailyResult[0].cast(to: String.self)
                let durations = dailyResult[1].cast(to: Int64.self)
                let dailyPlays = dailyResult[2].cast(to: Int64.self)
                for index in 0..<dailyResult.rowCount {
                    let i = DBInt(index)
                    guard let date = dates[i] else { continue }
                    if let value = durations[i] { activityByDate[date] = value }
                    if let value = dailyPlays[i] { playsByDate[date] = value }
                }
            }

            var heatmap = ListeningHeatmap.empty(coverage: .none)
            if activityCoverage != .none,
               let start = coverage.activityStartDate, let end = coverage.activityEndDate {
                let lower = max(query.startDate, start)
                let upper = min(query.endDate, end)
                if lower <= upper {
                    let hourlyResult = try statement(connection, """
                        SELECT local_date, CAST(local_hour AS BIGINT), CAST(duration_ms AS BIGINT)
                        FROM home_hourly
                        WHERE local_date >= ? AND local_date <= ?
                        """, [lower, upper])
                    let dates = hourlyResult[0].cast(to: String.self)
                    let hours = hourlyResult[1].cast(to: Int64.self)
                    let durations = hourlyResult[2].cast(to: Int64.self)
                    var grid = Array(repeating: Array<Int64>(repeating: 0, count: 24), count: 7)
                    for index in 0..<hourlyResult.rowCount {
                        let i = DBInt(index)
                        guard let date = dates[i], let hour = hours[i],
                              (0..<24).contains(hour), let total = durations[i],
                              let day = CivilDate.parseISO(date) else { continue }
                        let weekday = ((day.dayNumber + 3) % 7 + 7) % 7
                        grid[weekday][Int(hour)] = SafeMath.saturatingAdd(
                            grid[weekday][Int(hour)], total)
                    }
                    heatmap = ListeningHeatmap(
                        values: grid.map { $0.map { Optional($0) } },
                        coverage: activityCoverage
                    )
                }
            }

            let songResult = try statement(connection, """
                SELECT artist_key, artist_name, song_key, song_title,
                       CAST(plays AS BIGINT), CAST(skips AS BIGINT), CAST(duration_ms AS BIGINT)
                FROM home_top_songs
                WHERE period_key = ?
                ORDER BY rank ASC
                LIMIT 5
                """, [periodKey])
            var songs: [ListeningRankItem] = []
            songs.reserveCapacity(Int(songResult.rowCount))
            let sArtistKeys = songResult[0].cast(to: String.self)
            let sArtistNames = songResult[1].cast(to: String.self)
            let sSongKeys = songResult[2].cast(to: String.self)
            let sSongTitles = songResult[3].cast(to: String.self)
            let sPlays = songResult[4].cast(to: Int64.self)
            let sSkips = songResult[5].cast(to: Int64.self)
            let sDurations = songResult[6].cast(to: Int64.self)
            for index in 0..<songResult.rowCount {
                let i = DBInt(index)
                let songKey = sSongKeys[i]
                let title = sSongTitles[i] ?? songKey ?? ""
                songs.append(ListeningRankItem(
                    artistKey: sArtistKeys[i],
                    songKey: songKey,
                    title: title,
                    artist: sArtistNames[i],
                    milliseconds: sDurations[i],
                    plays: sPlays[i],
                    skips: sSkips[i]
                ))
            }

            let artistResult = try statement(connection, """
                SELECT artist_key, artist_name,
                       CAST(duration_ms AS BIGINT), CAST(plays AS BIGINT), CAST(skips AS BIGINT)
                FROM home_top_artists
                WHERE period_key = ?
                ORDER BY rank ASC
                LIMIT 5
                """, [periodKey])
            var artists: [ListeningRankItem] = []
            artists.reserveCapacity(Int(artistResult.rowCount))
            let aArtistKeys = artistResult[0].cast(to: String.self)
            let aArtistNames = artistResult[1].cast(to: String.self)
            let aDurations = artistResult[2].cast(to: Int64.self)
            let aPlays = artistResult[3].cast(to: Int64.self)
            let aSkips = artistResult[4].cast(to: Int64.self)
            for index in 0..<artistResult.rowCount {
                let i = DBInt(index)
                let key = aArtistKeys[i]
                let title = aArtistNames[i] ?? key ?? ""
                artists.append(ListeningRankItem(
                    artistKey: key,
                    songKey: nil,
                    title: title,
                    artist: nil,
                    milliseconds: aDurations[i],
                    plays: aPlays[i],
                    skips: aSkips[i]
                ))
            }

            let dailyActivity = buildDailyActivity(
                query: query,
                coverage: coverage,
                activityCoverage: activityCoverage,
                dailyCoverage: dailyCoverage,
                activityByDate: activityByDate,
                playsByDate: playsByDate
            )
            return ListeningSummary(
                query: query,
                coverage: coverage,
                activityCoverage: activityCoverage,
                dailyTracksCoverage: dailyCoverage,
                durationMilliseconds: duration,
                plays: plays,
                distinctArtists: distinctArtists,
                distinctSongs: distinctSongs,
                topSongs: songs,
                topArtists: artists,
                dailyActivity: dailyActivity,
                heatmap: heatmap
            )
        } catch {
            return nil
        }
    }

    fileprivate static func summarize(
        connection: Connection,
        query: ListeningQuery,
        metadata: [String: String],
        coverage: ListeningDatabaseCoverage
    ) throws -> ListeningSummary {
        let activityCoverage = coverage.activityCoverage(for: query)
        let dailyCoverage = coverage.dailyTracksCoverage(for: query)
        if metadata["home_rollup_version"] == "1",
           let periodKey = rollupPeriodKey(for: query, coverage: coverage),
           let rolledUp = summarizeFromRollups(
               connection: connection,
               query: query,
               periodKey: periodKey,
               coverage: coverage,
               activityCoverage: activityCoverage,
               dailyCoverage: dailyCoverage
           ) {
            return rolledUp
        }
        let queryFilter = filter(for: query)
        var duration: Int64?
        var plays: Int64?
        var distinctArtists: Int?
        var distinctSongs: Int?
        var activityByDate: [String: Int64] = [:]
        var playsByDate: [String: Int64] = [:]
        var songAccumulators: [RankKey: RankAccumulator] = [:]
        var artistAccumulators: [String: RankAccumulator] = [:]
        var heatmap = ListeningHeatmap.empty(coverage: .none)

        if activityCoverage != .none {
            let aggregates = try loadActivityAggregates(
                connection: connection,
                query: query,
                filter: queryFilter,
                coverage: coverage,
                activityCoverage: activityCoverage,
                dailyCoverage: dailyCoverage,
                songAccumulators: &songAccumulators,
                artistAccumulators: &artistAccumulators
            )
            duration = aggregates.duration
            distinctArtists = aggregates.distinctArtists
            distinctSongs = aggregates.distinctSongs
            activityByDate = aggregates.daily
            heatmap = aggregates.heatmap
        }
        if dailyCoverage != .none {
            let aggregates = try loadPlayAggregates(
                connection: connection,
                filter: queryFilter,
                activityCoverage: activityCoverage,
                dailyCoverage: dailyCoverage,
                songAccumulators: &songAccumulators,
                artistAccumulators: &artistAccumulators
            )
            plays = aggregates.plays
            playsByDate = aggregates.daily
        }

        let songs = Array(songRankItems(songAccumulators).prefix(5))
        let artists = Array(artistRankItems(artistAccumulators).prefix(5))
        let dailyActivity = buildDailyActivity(
            query: query,
            coverage: coverage,
            activityCoverage: activityCoverage,
            dailyCoverage: dailyCoverage,
            activityByDate: activityByDate,
            playsByDate: playsByDate
        )

        _ = metadata
        return ListeningSummary(
            query: query,
            coverage: coverage,
            activityCoverage: activityCoverage,
            dailyTracksCoverage: dailyCoverage,
            durationMilliseconds: duration,
            plays: plays,
            distinctArtists: distinctArtists,
            distinctSongs: distinctSongs,
            topSongs: songs,
            topArtists: artists,
            dailyActivity: dailyActivity,
            heatmap: heatmap
        )
    }

    /// One grouping-sets scan returns daily totals, heatmap buckets, top song
    /// and artist aggregates, and the grand scalar totals/distinct counts.
    private static func loadActivityAggregates(
        connection: Connection,
        query: ListeningQuery,
        filter: QueryFilter,
        coverage: ListeningDatabaseCoverage,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage,
        songAccumulators: inout [RankKey: RankAccumulator],
        artistAccumulators: inout [String: RankAccumulator]
    ) throws -> ActivityAggregates {
        let sql = """
            SELECT
                local_date,
                CAST(local_hour AS BIGINT),
                artist_key,
                song_key,
                MAX(artist_name),
                MAX(song_title),
                CAST(SUM(duration_ms) AS BIGINT),
                CAST(COUNT(DISTINCT artist_key) AS BIGINT),
                CAST(COUNT(DISTINCT CASE WHEN song_key IS NOT NULL
                    THEN COALESCE(artist_key, '') || CHR(31) || song_key END) AS BIGINT),
                CAST(GROUPING(local_date) AS BIGINT),
                CAST(GROUPING(local_hour) AS BIGINT),
                CAST(GROUPING(artist_key) AS BIGINT),
                CAST(GROUPING(song_key) AS BIGINT)
            FROM activity_duration
            WHERE \(filter.sql)
            GROUP BY GROUPING SETS (
                (local_date, local_hour),
                (local_date),
                (artist_key, song_key),
                (artist_key),
                ()
            )
            """
        let result = try statement(connection, sql, filter.binds)
        let dates = result[0].cast(to: String.self)
        let hours = result[1].cast(to: Int64.self)
        let artistKeys = result[2].cast(to: String.self)
        let songKeys = result[3].cast(to: String.self)
        let artistNames = result[4].cast(to: String.self)
        let songTitles = result[5].cast(to: String.self)
        let totals = result[6].cast(to: Int64.self)
        let distinctArtistCounts = result[7].cast(to: Int64.self)
        let distinctSongCounts = result[8].cast(to: Int64.self)
        let groupDate = result[9].cast(to: Int64.self)
        let groupHour = result[10].cast(to: Int64.self)
        let groupArtist = result[11].cast(to: Int64.self)
        let groupSong = result[12].cast(to: Int64.self)

        var output = ActivityAggregates()
        var heatmapGrid = Array(repeating: Array<Int64>(repeating: 0, count: 24), count: 7)
        var heatmapBounds: ClosedRange<String>?
        if let start = coverage.activityStartDate, let end = coverage.activityEndDate {
            let lower = max(query.startDate, start)
            let upper = min(query.endDate, end)
            if lower <= upper { heatmapBounds = lower...upper }
        }

        for index in 0..<result.rowCount {
            let i = DBInt(index)
            guard let gd = groupDate[i], let gh = groupHour[i],
                  let ga = groupArtist[i], let gs = groupSong[i] else { continue }
            let total = totals[i]
            if gd == 0 && gh == 0 && ga == 1 && gs == 1 {
                guard let bounds = heatmapBounds, let date = dates[i],
                      let hour = hours[i], (0..<24).contains(hour),
                      date >= bounds.lowerBound, date <= bounds.upperBound,
                      let day = CivilDate.parseISO(date), let total else { continue }
                let weekday = ((day.dayNumber + 3) % 7 + 7) % 7
                heatmapGrid[weekday][Int(hour)] = SafeMath.saturatingAdd(
                    heatmapGrid[weekday][Int(hour)], total)
            } else if gd == 0 && gh == 1 && ga == 1 && gs == 1 {
                if let date = dates[i], let total { output.daily[date] = total }
            } else if gd == 1 && gh == 1 && ga == 1 && gs == 1 {
                output.duration = total ?? 0
                output.distinctArtists = Int(distinctArtistCounts[i] ?? 0)
                output.distinctSongs = Int(distinctSongCounts[i] ?? 0)
            } else if gd == 1 && gh == 1 && ga == 0 && gs == 0 {
                if let songKey = songKeys[i] {
                    mergeSongRank(
                        into: &songAccumulators,
                        artistKey: artistKeys[i],
                        artistName: artistNames[i],
                        songKey: songKey,
                        songTitle: songTitles[i],
                        milliseconds: total,
                        plays: nil,
                        skips: nil,
                        activityCoverage: activityCoverage,
                        dailyCoverage: dailyCoverage
                    )
                }
            } else if gd == 1 && gh == 1 && ga == 0 && gs == 1 {
                if let artistKey = artistKeys[i] {
                    mergeArtistRank(
                        into: &artistAccumulators,
                        artistKey: artistKey,
                        artistName: artistNames[i],
                        milliseconds: total,
                        plays: nil,
                        skips: nil,
                        activityCoverage: activityCoverage,
                        dailyCoverage: dailyCoverage
                    )
                }
            }
        }
        if let _ = heatmapBounds {
            output.heatmap = ListeningHeatmap(
                values: heatmapGrid.map { $0.map { Optional($0) } },
                coverage: activityCoverage
            )
        }
        return output
    }

    /// One grouping-sets scan returns daily play totals, top song/artist play
    /// aggregates, and the grand play total for Daily Tracks.
    private static func loadPlayAggregates(
        connection: Connection,
        filter: QueryFilter,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage,
        songAccumulators: inout [RankKey: RankAccumulator],
        artistAccumulators: inout [String: RankAccumulator]
    ) throws -> PlayAggregates {
        let sql = """
            SELECT
                local_date,
                artist_key,
                song_key,
                MAX(artist_name),
                MAX(song_title),
                CAST(SUM(plays) AS BIGINT),
                CAST(SUM(skips) AS BIGINT),
                CAST(GROUPING(local_date) AS BIGINT),
                CAST(GROUPING(artist_key) AS BIGINT),
                CAST(GROUPING(song_key) AS BIGINT)
            FROM daily_song_plays
            WHERE \(filter.sql)
            GROUP BY GROUPING SETS (
                (local_date),
                (artist_key, song_key),
                (artist_key),
                ()
            )
            """
        let result = try statement(connection, sql, filter.binds)
        let dates = result[0].cast(to: String.self)
        let artistKeys = result[1].cast(to: String.self)
        let songKeys = result[2].cast(to: String.self)
        let artistNames = result[3].cast(to: String.self)
        let songTitles = result[4].cast(to: String.self)
        let totals = result[5].cast(to: Int64.self)
        let skipTotals = result[6].cast(to: Int64.self)
        let groupDate = result[7].cast(to: Int64.self)
        let groupArtist = result[8].cast(to: Int64.self)
        let groupSong = result[9].cast(to: Int64.self)

        var output = PlayAggregates()
        for index in 0..<result.rowCount {
            let i = DBInt(index)
            guard let gd = groupDate[i], let ga = groupArtist[i], let gs = groupSong[i] else { continue }
            if gd == 0 && ga == 1 && gs == 1 {
                if let date = dates[i], let total = totals[i] {
                    output.daily[date] = total
                }
            } else if gd == 1 && ga == 1 && gs == 1 {
                output.plays = totals[i] ?? 0
            } else if gd == 1 && ga == 0 && gs == 0 {
                mergeSongRank(
                    into: &songAccumulators,
                    artistKey: artistKeys[i],
                    artistName: artistNames[i],
                    songKey: songKeys[i],
                    songTitle: songTitles[i],
                    milliseconds: nil,
                    plays: totals[i],
                    skips: skipTotals[i],
                    activityCoverage: activityCoverage,
                    dailyCoverage: dailyCoverage
                )
            } else if gd == 1 && ga == 0 && gs == 1 {
                if let artistKey = artistKeys[i] {
                    mergeArtistRank(
                        into: &artistAccumulators,
                        artistKey: artistKey,
                        artistName: artistNames[i],
                        milliseconds: nil,
                        plays: totals[i],
                        skips: skipTotals[i],
                        activityCoverage: activityCoverage,
                        dailyCoverage: dailyCoverage
                    )
                }
            }
        }
        return output
    }

    private static func buildDailyActivity(
        query: ListeningQuery,
        coverage: ListeningDatabaseCoverage,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage,
        activityByDate: [String: Int64],
        playsByDate: [String: Int64]
    ) -> [ListeningDayActivity] {
        let startDay = CivilDate.parseISO(query.startDate)!.dayNumber
        let endDay = CivilDate.parseISO(query.endDate)!.dayNumber
        var days: [ListeningDayActivity] = []
        days.reserveCapacity(endDay - startDay + 1)
        for dayNumber in startDay...endDay {
            let iso = CivilDate.fromDayNumber(dayNumber).isoString
            let activity: Int64?
            if activityCoverage == .none ||
                !covered(iso, start: coverage.activityStartDate, end: coverage.activityEndDate) {
                activity = nil
            } else {
                activity = activityByDate[iso] ?? 0
            }
            let plays: Int64?
            if dailyCoverage == .none ||
                !covered(iso, start: coverage.dailyTracksStartDate, end: coverage.dailyTracksThroughDate) {
                plays = nil
            } else {
                plays = playsByDate[iso] ?? 0
            }
            days.append(ListeningDayActivity(date: iso, milliseconds: activity, plays: plays))
        }
        return days
    }

    private static func covered(_ day: String, start: String?, end: String?) -> Bool {
        guard let start, let end, !start.isEmpty, !end.isEmpty else { return false }
        return day >= start && day <= end
    }

    private static func loadHeatmap(
        connection: Connection,
        filter: QueryFilter,
        coverage: ListeningDatabaseCoverage,
        activityCoverage: ListeningMetricCoverage
    ) throws -> ListeningHeatmap {
        guard activityCoverage != .none,
              let start = coverage.activityStartDate,
              let end = coverage.activityEndDate else {
            return .empty(coverage: .none)
        }
        var values = Array(repeating: Array<Int64>(repeating: 0, count: 24), count: 7)
        let startBound = max(filter.binds[0] ?? start, start)
        let endBound = min(filter.binds[1] ?? end, end)
        guard startBound <= endBound else { return .empty(coverage: .none) }
        var conditions = ["local_date >= ?", "local_date <= ?"]
        var heatmapBinds: [String?] = [startBound, endBound]
        let baseFilter = "local_date >= ? AND local_date <= ?"
        if filter.sql.count > baseFilter.count {
            let suffix = String(filter.sql.dropFirst(baseFilter.count))
            let joiner = " AND "
            conditions.append(String(suffix.dropFirst(joiner.count)))
            heatmapBinds.append(contentsOf: filter.binds.dropFirst(2))
        }
        let sql = """
            SELECT local_date, CAST(local_hour AS BIGINT), CAST(SUM(duration_ms) AS BIGINT)
            FROM activity_duration
            WHERE \(conditions.joined(separator: " AND "))
            GROUP BY local_date, local_hour
            """
        let result = try statement(connection, sql, heatmapBinds)
        let dates = result[0].cast(to: String.self)
        let hours = result[1].cast(to: Int64.self)
        let totals = result[2].cast(to: Int64.self)
        for ((date, hour), total) in zip(zip(dates, hours), totals) {
            guard let date, let day = CivilDate.parseISO(date),
                  let hour, (0..<24).contains(hour),
                  let total else { continue }
            let weekday = ((day.dayNumber + 3) % 7 + 7) % 7
            values[weekday][Int(hour)] += total
        }
        return ListeningHeatmap(
            values: values.map { $0.map { Optional($0) } },
            coverage: activityCoverage
        )
    }

    private struct RankKey: Hashable {
        let artistKey: String
        let songKey: String
    }

    private struct RankAccumulator {
        var artistKey: String?
        var artistName: String?
        var songKey: String?
        var songTitle: String?
        var milliseconds: Int64?
        var plays: Int64?
        var skips: Int64?
    }

    private static func orderedSongRanks(_ items: [ListeningRankItem]) -> [ListeningRankItem] {
        items.sorted { lhs, rhs in
            let lPlays = lhs.plays ?? Int64.min
            let rPlays = rhs.plays ?? Int64.min
            if lPlays != rPlays { return lPlays > rPlays }
            let lMs = lhs.milliseconds ?? Int64.min
            let rMs = rhs.milliseconds ?? Int64.min
            if lMs != rMs { return lMs > rMs }
            if lhs.title != rhs.title { return lhs.title < rhs.title }
            return (lhs.artist ?? "") < (rhs.artist ?? "")
        }
    }

    private static func orderedArtistRanks(_ items: [ListeningRankItem]) -> [ListeningRankItem] {
        items.sorted { lhs, rhs in
            let lMs = lhs.milliseconds ?? Int64.min
            let rMs = rhs.milliseconds ?? Int64.min
            if lMs != rMs { return lMs > rMs }
            let lPlays = lhs.plays ?? Int64.min
            let rPlays = rhs.plays ?? Int64.min
            if lPlays != rPlays { return lPlays > rPlays }
            return lhs.title < rhs.title
        }
    }

    private static func mergeSongRank(
        into accumulators: inout [RankKey: RankAccumulator],
        artistKey: String?,
        artistName: String?,
        songKey: String?,
        songTitle: String?,
        milliseconds: Int64?,
        plays: Int64?,
        skips: Int64?,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage
    ) {
        guard songKey != nil || songTitle != nil else { return }
        let key = RankKey(artistKey: artistKey ?? "", songKey: songKey ?? songTitle ?? "")
        var item = accumulators[key] ?? RankAccumulator(
            artistKey: artistKey,
            artistName: artistName,
            songKey: songKey,
            songTitle: songTitle,
            milliseconds: activityCoverage == .none ? nil : 0,
            plays: dailyCoverage == .none ? nil : 0,
            skips: dailyCoverage == .none ? nil : 0
        )
        if let artistName { item.artistName = artistName }
        if let songTitle { item.songTitle = songTitle }
        if let milliseconds {
            item.milliseconds = SafeMath.saturatingAdd(item.milliseconds ?? 0, milliseconds)
        }
        if let plays {
            item.plays = SafeMath.saturatingAdd(item.plays ?? 0, plays)
        }
        if let skips {
            item.skips = SafeMath.saturatingAdd(item.skips ?? 0, skips)
        }
        accumulators[key] = item
    }

    private static func mergeArtistRank(
        into accumulators: inout [String: RankAccumulator],
        artistKey: String,
        artistName: String?,
        milliseconds: Int64?,
        plays: Int64?,
        skips: Int64?,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage
    ) {
        var item = accumulators[artistKey] ?? RankAccumulator(
            artistKey: artistKey,
            artistName: artistName,
            songKey: nil,
            songTitle: nil,
            milliseconds: activityCoverage == .none ? nil : 0,
            plays: dailyCoverage == .none ? nil : 0,
            skips: dailyCoverage == .none ? nil : 0
        )
        if let artistName { item.artistName = artistName }
        if let milliseconds {
            item.milliseconds = SafeMath.saturatingAdd(item.milliseconds ?? 0, milliseconds)
        }
        if let plays {
            item.plays = SafeMath.saturatingAdd(item.plays ?? 0, plays)
        }
        if let skips {
            item.skips = SafeMath.saturatingAdd(item.skips ?? 0, skips)
        }
        accumulators[artistKey] = item
    }

    private static func songRankItems(
        _ accumulators: [RankKey: RankAccumulator]
    ) -> [ListeningRankItem] {
        let items = accumulators.values.map { item in
            ListeningRankItem(
                artistKey: item.artistKey,
                songKey: item.songKey,
                title: item.songTitle ?? item.songKey ?? "",
                artist: item.artistName,
                milliseconds: item.milliseconds,
                plays: item.plays,
                skips: item.skips
            )
        }
        return orderedSongRanks(items)
    }

    private static func artistRankItems(
        _ accumulators: [String: RankAccumulator]
    ) -> [ListeningRankItem] {
        let items = accumulators.values.map { item in
            ListeningRankItem(
                artistKey: item.artistKey,
                songKey: nil,
                title: item.artistName ?? item.artistKey ?? "",
                artist: nil,
                milliseconds: item.milliseconds,
                plays: item.plays,
                skips: item.skips
            )
        }
        return orderedArtistRanks(items)
    }

    private static func loadTopSongs(
        connection: Connection,
        filter: QueryFilter,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage
    ) throws -> [ListeningRankItem] {
        var accumulators: [RankKey: RankAccumulator] = [:]
        if activityCoverage != .none {
            let sql = """
                SELECT artist_key, song_key, MAX(artist_name), MAX(song_title),
                       CAST(SUM(duration_ms) AS BIGINT)
                FROM activity_duration
                WHERE \(filter.sql) AND song_key IS NOT NULL
                GROUP BY artist_key, song_key
                """
            let result = try statement(connection, sql, filter.binds)
            let artistKeys = result[0].cast(to: String.self)
            let songKeys = result[1].cast(to: String.self)
            let artistNames = result[2].cast(to: String.self)
            let songTitles = result[3].cast(to: String.self)
            let totals = result[4].cast(to: Int64.self)
            for (index, _) in totals.enumerated() {
                mergeSongRank(
                    into: &accumulators,
                    artistKey: artistKeys[DBInt(index)],
                    artistName: artistNames[DBInt(index)],
                    songKey: songKeys[DBInt(index)],
                    songTitle: songTitles[DBInt(index)],
                    milliseconds: totals[DBInt(index)],
                    plays: nil,
                    skips: nil,
                    activityCoverage: activityCoverage,
                    dailyCoverage: dailyCoverage
                )
            }
        }
        if dailyCoverage != .none {
            let sql = """
                SELECT artist_key, song_key, MAX(artist_name), MAX(song_title),
                       CAST(SUM(plays) AS BIGINT), CAST(SUM(skips) AS BIGINT)
                FROM daily_song_plays
                WHERE \(filter.sql)
                GROUP BY artist_key, song_key
                """
            let result = try statement(connection, sql, filter.binds)
            let artistKeys = result[0].cast(to: String.self)
            let songKeys = result[1].cast(to: String.self)
            let artistNames = result[2].cast(to: String.self)
            let songTitles = result[3].cast(to: String.self)
            let totals = result[4].cast(to: Int64.self)
            let skipTotals = result[5].cast(to: Int64.self)
            for (index, _) in totals.enumerated() {
                mergeSongRank(
                    into: &accumulators,
                    artistKey: artistKeys[DBInt(index)],
                    artistName: artistNames[DBInt(index)],
                    songKey: songKeys[DBInt(index)],
                    songTitle: songTitles[DBInt(index)],
                    milliseconds: nil,
                    plays: totals[DBInt(index)],
                    skips: skipTotals[DBInt(index)],
                    activityCoverage: activityCoverage,
                    dailyCoverage: dailyCoverage
                )
            }
        }
        return Array(songRankItems(accumulators).prefix(5))
    }

    private static func loadTopArtists(
        connection: Connection,
        filter: QueryFilter,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage
    ) throws -> [ListeningRankItem] {
        var accumulators: [String: RankAccumulator] = [:]
        if activityCoverage != .none {
            let sql = """
                SELECT artist_key, MAX(artist_name), CAST(SUM(duration_ms) AS BIGINT)
                FROM activity_duration
                WHERE \(filter.sql) AND artist_key IS NOT NULL
                GROUP BY artist_key
                """
            let result = try statement(connection, sql, filter.binds)
            let keys = result[0].cast(to: String.self)
            let names = result[1].cast(to: String.self)
            let totals = result[2].cast(to: Int64.self)
            for (index, _) in totals.enumerated() {
                if let key = keys[DBInt(index)] {
                    mergeArtistRank(
                        into: &accumulators,
                        artistKey: key,
                        artistName: names[DBInt(index)],
                        milliseconds: totals[DBInt(index)],
                        plays: nil,
                        skips: nil,
                        activityCoverage: activityCoverage,
                        dailyCoverage: dailyCoverage
                    )
                }
            }
        }
        if dailyCoverage != .none {
            let sql = """
                SELECT artist_key, MAX(artist_name), CAST(SUM(plays) AS BIGINT),
                       CAST(SUM(skips) AS BIGINT)
                FROM daily_song_plays
                WHERE \(filter.sql) AND artist_key IS NOT NULL
                GROUP BY artist_key
                """
            let result = try statement(connection, sql, filter.binds)
            let keys = result[0].cast(to: String.self)
            let names = result[1].cast(to: String.self)
            let totals = result[2].cast(to: Int64.self)
            let skipTotals = result[3].cast(to: Int64.self)
            for (index, _) in totals.enumerated() {
                if let key = keys[DBInt(index)] {
                    mergeArtistRank(
                        into: &accumulators,
                        artistKey: key,
                        artistName: names[DBInt(index)],
                        milliseconds: nil,
                        plays: totals[DBInt(index)],
                        skips: skipTotals[DBInt(index)],
                        activityCoverage: activityCoverage,
                        dailyCoverage: dailyCoverage
                    )
                }
            }
        }
        return Array(artistRankItems(accumulators).prefix(5))
    }
}
