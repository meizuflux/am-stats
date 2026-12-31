import DuckDB
import Foundation

enum ListeningDatabase {
    static let schemaVersion = 2

    /// `field_evidence.rule_code` values written by `activity_credits.py` when
    /// actual artist disagreement prevents safe credit recovery. Excludes pure
    /// duration outliers and version/spread mismatches.
    static let artistConflictRuleCodesSQL = """
        ('daily_artist_conflict', 'daily_strong_conflict', 'daily_raw_alias_conflict', 'play_history_strong_conflict', 'meta_td_conflict', 'meta_td_strong_conflict', 'catalog_ta_conflict', 'catalog_ta_strong_conflict')
        """

    enum ArtistScope: Equatable, Sendable {
        case all
        case unknown
        case ids([Int64])
        case unmatched

        var isFiltered: Bool {
            if case .all = self { return false }
            return true
        }
    }

    static func canonicalArtistKey(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        let folded = raw.unicodeScalars.allSatisfy(\.isASCII)
            ? raw.lowercased()
            : raw.precomposedStringWithCanonicalMapping
                .folding(options: [.caseInsensitive], locale: nil)
        return folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func canonicalSongKey(recordingID: Int64?, trackID: Int64?) -> String? {
        if let recordingID { return "recording:\(recordingID)" }
        if let trackID { return "track:\(trackID)" }
        return nil
    }

    static func resolveArtistScope(
        connection: Connection,
        artistID: Int64? = nil,
        artist: String? = nil,
        artistKey: String? = nil,
        artistIsUnknown: Bool = false
    ) throws -> ArtistScope {
        if artistIsUnknown { return .unknown }
        if let artistID { return .ids([artistID]) }
        let raw = (artistKey?.isEmpty == false ? artistKey : nil)
            ?? (artist?.isEmpty == false ? artist : nil)
        guard let raw else { return .all }
        let target = canonicalArtistKey(raw)
        guard !target.isEmpty else { return .all }
        let result = try connection.query("SELECT artist_id, name FROM artists")
        let ids = result[0].cast(to: Int64.self)
        let names = result[1].cast(to: String.self)
        var matched: [Int64] = []
        for index in 0..<result.rowCount {
            let i = DBInt(index)
            guard let id = ids[i], let name = names[i] else { continue }
            if canonicalArtistKey(name) == target {
                matched.append(id)
            }
        }
        return matched.isEmpty ? .unmatched : .ids(matched.sorted())
    }

    static func resolveArtistScope(
        connection: Connection,
        for query: ListeningQuery
    ) throws -> ArtistScope {
        try resolveArtistScope(
            connection: connection,
            artistID: query.artistID,
            artist: query.artist,
            artistKey: query.artistKey,
            artistIsUnknown: query.artistIsUnknown
        )
    }

    static func idListSQL(_ ids: [Int64]) -> String {
        ids.map(String.init).joined(separator: ", ")
    }

    static func artistJoinClause(
        for scope: ArtistScope,
        rowIDColumn: String,
        obsJoinAlias: String? = nil
    ) -> String {
        switch scope {
        case .all:
            return ""
        case .ids(let ids):
            return " AND EXISTS (SELECT 1 FROM v_fact_artists fa WHERE fa.row_id = \(rowIDColumn) AND fa.artist_id IN (\(idListSQL(ids))))"
        case .unknown:
            let artistEmpty: String
            if let obsJoinAlias {
                artistEmpty = " AND coalesce(trim(\(obsJoinAlias).artist), '') = ''"
            } else {
                artistEmpty = ""
            }
            return " AND NOT EXISTS (SELECT 1 FROM v_fact_artists fa WHERE fa.row_id = \(rowIDColumn))\(artistEmpty)"
        case .unmatched:
            return " AND 1 = 0"
        }
    }

    static func validateRange(_ query: ListeningQuery) throws {
        guard let start = CivilDate.parseISO(query.startDate),
              let end = CivilDate.parseISO(query.endDate),
              CivilDate.isSupported(start),
              CivilDate.isSupported(end),
              start.dayNumber <= end.dayNumber,
              end.dayNumber - start.dayNumber < CivilDate.maximumSupportedSpanDays else {
            throw ListeningDatabaseError.invalidRange
        }
    }

    struct Session: Sendable {
        let connection: Connection
        let metadata: [String: String]
        let coverage: ListeningDatabaseCoverage

        func playlists(query: ListeningQuery) throws -> [HomePlaylist]? {
            try ListeningDatabase.validateRange(query)
            let artistScope = try ListeningDatabase.resolveArtistScope(connection: connection, for: query)
            let artistSQL = ListeningDatabase.artistJoinClause(
                for: artistScope,
                rowIDColumn: "a.event_id",
                obsJoinAlias: artistScope == .unknown ? "o" : nil
            )
            let obsJoin = artistScope == .unknown ? "LEFT JOIN observations o ON o.row_id = a.event_id" : ""
            let result = try ListeningDatabase.statement(connection, """
                SELECT CASE WHEN a.playlist_id IS NOT NULL THEN 'id:' || CAST(a.playlist_id AS VARCHAR)
                            ELSE 'ref:' || a.playlist_ref END AS playlist_key,
                       COALESCE(
                           min(p.title),
                           (array_agg(a.playlist_title ORDER BY a.start_utc DESC, a.event_id DESC)
                              FILTER (WHERE a.playlist_title IS NOT NULL))[1],
                           'Untitled playlist'
                       ) AS title,
                       CAST(SUM(a.duration_ms) AS BIGINT) AS total,
                       CAST(max(pc.n) AS BIGINT) AS track_count,
                       CAST(CAST(min(p.added_at) FILTER (
                           WHERE p.added_at IS NOT NULL AND p.added_at > TIMESTAMP '1970-01-02'
                       ) AS DATE) AS VARCHAR) AS created
                FROM v_activity a
                LEFT JOIN playlists p ON p.playlist_id = a.playlist_id
                LEFT JOIN (SELECT playlist_id, count(*) AS n FROM playlist_items GROUP BY 1) pc
                       ON pc.playlist_id = a.playlist_id
                \(obsJoin)
                WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                  AND (a.playlist_id IS NOT NULL OR a.playlist_ref IS NOT NULL)
                  \(artistSQL)
                GROUP BY 1
                ORDER BY total DESC, 1
                LIMIT 6
                """, [query.startDate, query.endDate])
            let keys = result[0].cast(to: String.self)
            let titles = result[1].cast(to: String.self)
            let totals = result[2].cast(to: Int64.self)
            let trackCounts = result[3].cast(to: Int64.self)
            let created = result[4].cast(to: String.self)
            return try (0..<result.rowCount).map { index in
                let i = DBInt(index)
                guard let title = titles[i], let ms = totals[i] else {
                    throw ListeningDatabaseError.invalidDatabase
                }
                return HomePlaylist(
                    title: title, listenedMs: ms, key: keys[i],
                    trackCount: trackCounts[i].map { Int($0) }, createdISO: created[i]
                )
            }
        }

        func dashboardRows(startDate: String, endDate: String) throws -> [DashboardRow]? {
            let range = ListeningQuery(startDate: startDate, endDate: endDate)
            try ListeningDatabase.validateRange(range)
            do {
                let result = try ListeningDatabase.statement(connection, """
                    SELECT CAST(local_day AS VARCHAR), artist, resolved_genre,
                           CAST(SUM(duration_ms) AS BIGINT)
                    FROM v_day_detail_events
                    WHERE local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                      AND duration_ms > 0
                    GROUP BY 1, 2, 3
                    ORDER BY 1, 2, 3
                    """, [startDate, endDate])
                return try HomeDashboardReader.decode(result)
            } catch {
                throw ListeningDatabaseError.invalidDatabase
            }
        }

        func dashboardRows() throws -> [DashboardRow] {
            do {
                var whereClause = "WHERE duration_ms > 0"
                var binds: [String?] = []
                if let start = coverage.activityStartDate,
                   let end = coverage.activityEndDate,
                   start <= end {
                    whereClause += " AND local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)"
                    binds = [start, end]
                }
                let result = try ListeningDatabase.statement(connection, """
                    SELECT CAST(local_day AS VARCHAR), artist, resolved_genre,
                           CAST(SUM(duration_ms) AS BIGINT) AS total
                    FROM v_day_detail_events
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

        func unattributedSummary() throws -> [(matchReason: String?, itemType: String?, milliseconds: Int64)] {
            let result: ResultSet
            if let first = SubscriptionScope.activeFirstDay(coverage) {
                // The summary view is not day-addressable; recompute it from the
                // same predicate, starting at the subscription-era first day.
                result = try ListeningDatabase.statement(connection, """
                    SELECT match_reason, item_type, CAST(SUM(duration_ms) AS BIGINT)
                    FROM v_activity
                    WHERE ((track_id IS NULL AND recording_id IS NULL)
                           OR recording_reason = 'activity_only')
                      AND local_day >= CAST(? AS DATE)
                    GROUP BY match_reason, item_type
                    """, [first])
            } else {
                result = try connection.query("""
                    SELECT match_reason, item_type, CAST(SUM(activity_ms) AS BIGINT)
                    FROM v_home_unattributed_summary
                    WHERE basis = 'local'
                    GROUP BY match_reason, item_type
                    """)
            }
            let reasons = result[0].cast(to: String.self)
            let itemTypes = result[1].cast(to: String.self)
            let totals = result[2].cast(to: Int64.self)
            var output: [(matchReason: String?, itemType: String?, milliseconds: Int64)] = []
            for index in 0..<result.rowCount {
                let i = DBInt(index)
                guard let ms = totals[i], ms > 0 else { continue }
                output.append((reasons[i], itemTypes[i], ms))
            }
            return output
        }

        func dayCoverageMap(
            startDate: String? = nil,
            endDate: String? = nil
        ) throws -> [Int: CalendarDayCoverage] {
            let sql: String
            let binds: [String?]
            if let startDate, let endDate {
                sql = """
                    SELECT CAST(day AS VARCHAR), amount, state, reason
                    FROM v_day_measures
                    WHERE basis = 'local' AND measure = 'activity_ms'
                      AND day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                    """
                binds = [startDate, endDate]
            } else {
                sql = """
                    SELECT CAST(day AS VARCHAR), amount, state, reason
                    FROM v_day_measures
                    WHERE basis = 'local' AND measure = 'activity_ms'
                    """
                binds = []
            }
            let result = try ListeningDatabase.statement(connection, sql, binds)
            let days = result[0].cast(to: String.self)
            let amounts = result[1].cast(to: Int64.self)
            let states = result[2].cast(to: String.self)
            let reasons = result[3].cast(to: String.self)
            var map: [Int: CalendarDayCoverage] = [:]
            for index in 0..<result.rowCount {
                let i = DBInt(index)
                guard let iso = days[i], let civil = CivilDate.parseISO(iso) else { continue }
                let amount = amounts[i]
                let state = states[i]
                let reason = reasons[i]
                if let amount, amount > 0 {
                    map[civil.dayNumber] = .observed
                } else if state == "complete" && amount == 0 {
                    map[civil.dayNumber] = .confirmedZero
                } else if reason == "unverified_gap" {
                    map[civil.dayNumber] = .unverifiedGap
                } else if reason == "outside_observed_range" {
                    map[civil.dayNumber] = .outsideObservedRange
                } else {
                    map[civil.dayNumber] = .unknown
                }
            }
            return map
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

        func distinctSongsCount(
            days: [String],
            artist: String? = nil,
            artistKey: String? = nil,
            artistID: Int64? = nil,
            artistIsUnknown: Bool = false
        ) throws -> Int {
            try ListeningDatabase.distinctSongsCount(
                connection: connection,
                days: days,
                artist: artist,
                artistKey: artistKey,
                artistID: artistID,
                artistIsUnknown: artistIsUnknown
            )
        }
    }

    /// Shared read-only database for sibling readers that validate their own
    /// schema capability. Backed by the same single-entry handle cache.
    static func readOnlyDatabase(at url: URL) throws -> Database {
        try ReadOnlyDatabaseHandleCache.shared.acquireDatabase(for: url)
    }

    static func withReadOnlySession<T>(at url: URL, _ body: (Session) throws -> T) throws -> T {
        let session: Session
        do {
            let handle = try ReadOnlyDatabaseHandleCache.shared.acquire(for: url)
            let connection = try handle.database.connect()
            session = Session(
                connection: connection,
                metadata: handle.metadata,
                coverage: handle.coverage.applyingSubscriptionScope())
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

    static func distinctSongsCount(at url: URL, query: ListeningQuery) throws -> Int {
        try validateRange(query)
        return try withReadOnlySession(at: url) { try $0.distinctSongsCount(query: query) }
    }

    static func allTimeDistinctSongs(at url: URL) throws -> Int? {
        try withReadOnlySession(at: url) { session in
            guard let start = session.coverage.activityStartDate,
                  let end = session.coverage.activityEndDate else {
                return nil
            }
            return try session.distinctSongsCount(
                query: ListeningQuery(startDate: start, endDate: end)
            )
        }
    }

    /// Distinct credited `artist_id`s heard in the range; the same definition the
    /// Overview Artists tile uses, so sidebar and tile agree for the same scope.
    static func distinctArtistsCount(at url: URL, startDate: String, endDate: String) throws -> Int {
        let query = ListeningQuery(startDate: startDate, endDate: endDate)
        try validateRange(query)
        return try withReadOnlySession(at: url) { session in
            Int(try scalarInt64(session.connection, """
                SELECT CAST(COUNT(DISTINCT fa.artist_id) AS BIGINT)
                FROM v_activity a
                LEFT JOIN v_fact_artists fa ON fa.row_id = a.event_id
                WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                """, [startDate, endDate]))
        }
    }

    static func distinctSongsCount(
        connection: Connection,
        query: ListeningQuery
    ) throws -> Int {
        let artistScope = try resolveArtistScope(connection: connection, for: query)
        let artistSQL = artistJoinClause(
            for: artistScope,
            rowIDColumn: "a.event_id",
            obsJoinAlias: artistScope == .unknown ? "o" : nil
        )
        let obsJoin = artistScope == .unknown ? "LEFT JOIN observations o ON o.row_id = a.event_id" : ""
        let sql = """
            SELECT CAST(COUNT(DISTINCT CASE
                WHEN a.recording_id IS NOT NULL THEN 'recording:' || CAST(a.recording_id AS VARCHAR)
                WHEN a.track_id IS NOT NULL THEN 'track:' || CAST(a.track_id AS VARCHAR)
            END) AS BIGINT)
            FROM v_activity a
            \(obsJoin)
            WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
              \(artistSQL)
            """
        return Int(try scalarInt64(connection, sql, [query.startDate, query.endDate]))
    }

    static func distinctSongsCount(
        connection: Connection,
        days: [String],
        artist: String? = nil,
        artistKey: String? = nil,
        artistID: Int64? = nil,
        artistIsUnknown: Bool = false
    ) throws -> Int {
        let validDays = days.compactMap { iso -> String? in
            guard let parsed = CivilDate.parseISO(iso), CivilDate.isSupported(parsed) else { return nil }
            return parsed.isoString
        }
        guard !validDays.isEmpty else { return 0 }
        let artistScope = try resolveArtistScope(
            connection: connection,
            artistID: artistID,
            artist: artist,
            artistKey: artistKey,
            artistIsUnknown: artistIsUnknown
        )
        let artistSQL = artistJoinClause(
            for: artistScope,
            rowIDColumn: "a.event_id",
            obsJoinAlias: artistScope == .unknown ? "o" : nil
        )
        let obsJoin = artistScope == .unknown ? "LEFT JOIN observations o ON o.row_id = a.event_id" : ""
        let placeholders = Array(repeating: "CAST(? AS DATE)", count: validDays.count).joined(separator: ", ")
        let sql = """
            SELECT CAST(COUNT(DISTINCT CASE
                WHEN a.recording_id IS NOT NULL THEN 'recording:' || CAST(a.recording_id AS VARCHAR)
                WHEN a.track_id IS NOT NULL THEN 'track:' || CAST(a.track_id AS VARCHAR)
            END) AS BIGINT)
            FROM v_activity a
            \(obsJoin)
            WHERE a.local_day IN (\(placeholders))
              \(artistSQL)
            """
        return Int(try scalarInt64(connection, sql, validDays.map { Optional($0) }))
    }

    struct QueryFilter {
        let sql: String
        let binds: [String?]
    }

    static func filter(for query: ListeningQuery) -> QueryFilter {
        QueryFilter(
            sql: "local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)",
            binds: [query.startDate, query.endDate]
        )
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

}
