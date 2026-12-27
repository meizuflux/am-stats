import DuckDB
import Foundation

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

        /// Aggregated dashboard rows for the store bootstrap, restricted to the
        /// Play Activity archive boundaries when metadata provides them. Uses
        /// the same cached read-only handle as Home and Calendar queries.
        func dashboardRows() throws -> [DashboardRow] {
            do {
                let columnRows = try connection.query("""
                    SELECT column_name FROM information_schema.columns
                    WHERE table_schema = 'main' AND table_name = 'activity_duration'
                    """)
                let names = columnRows[0].cast(to: String.self)
                var columns = Set<String>()
                for index in 0..<columnRows.rowCount {
                    if let name = names[DBInt(index)] { columns.insert(name) }
                }
                guard columns.contains("local_date"), columns.contains("duration_ms") else {
                    throw ListeningDatabaseError.invalidDatabase
                }
                let artistExpression = columns.contains("artist_name") ? "artist_name" : "NULL"
                let genreExpression = columns.contains("genre") ? "genre" : "NULL"
                var whereClause = ""
                var binds: [String?] = []
                if let start = coverage.activityStartDate,
                   let end = coverage.activityEndDate,
                   start <= end {
                    whereClause = "WHERE local_date >= ? AND local_date <= ?"
                    binds = [start, end]
                }
                let result = try ListeningDatabase.statement(connection, """
                    SELECT local_date, \(artistExpression), \(genreExpression),
                           CAST(SUM(duration_ms) AS BIGINT) AS total
                    FROM activity_duration
                    \(whereClause)
                    GROUP BY 1, 2, 3
                    HAVING SUM(duration_ms) > 0
                    ORDER BY 1, 2, 3
                    """, binds)
                return try HomeDashboardReader.decode(result)
            } catch let error as ListeningDatabaseError {
                throw error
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

    static func withReadOnlySessionAsync<T: Sendable>(
        at url: URL, _ body: @escaping @Sendable (Session) throws -> T
    ) async throws -> T {
        try await Task.detached(priority: .userInitiated) {
            try withReadOnlySession(at: url, body)
        }.value
    }

    static func coverage(at url: URL) throws -> ListeningDatabaseCoverage {
        try withReadOnlySession(at: url) { $0.coverage }
    }

    static func dashboardSnapshot(
        at url: URL
    ) throws -> (rows: [DashboardRow], coverage: ListeningDatabaseCoverage) {
        try withReadOnlySession(at: url) { session in
            (rows: try session.dashboardRows(), coverage: session.coverage)
        }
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

    struct QueryFilter {
        let sql: String
        let binds: [String?]
    }

    static func filter(for query: ListeningQuery) -> QueryFilter {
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

    static func statement(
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

    static func covered(_ day: String, start: String?, end: String?) -> Bool {
        guard let start, let end, !start.isEmpty, !end.isEmpty else { return false }
        return day >= start && day <= end
    }

    static func orderedSongRanks(_ items: [ListeningRankItem]) -> [ListeningRankItem] {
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

    static func orderedArtistRanks(_ items: [ListeningRankItem]) -> [ListeningRankItem] {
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

}
