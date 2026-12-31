import DuckDB
import Foundation

/// On-demand day detail rows plus Daily Tracks coverage read from v2
/// `listening.duckdb` views (`v_day_detail_events` + `v_day_play_coverage`).
/// Events remain 1:1 with `activity_events` with no lossy row-level play
/// replication; plays/skips stay `nil` on individual event rows.
struct DayDetailDatabaseDay: Sendable, Equatable {
    let rows: [DayDetailRow]
    let coverage: DayPlayCoverage?
}

enum DayDetailDatabaseReader {
    static func readDay(at url: URL, isoDay: String) throws -> DayDetailDatabaseDay? {
        let normalized: String
        if let civil = CivilDate.parseISO(isoDay), CivilDate.isSupported(civil) {
            normalized = civil.isoString
        } else {
            normalized = isoDay
        }
        return try withConnection(at: url) { connection in
            guard try hasViews(in: connection) else { return nil }
            let scopeStart: String? = (try? ListeningDatabase.coverage(at: url))
                .flatMap { SubscriptionScope.activeFirstDay($0) }
            let whereClause: String
            let binds: [String?]
            if let scopeStart {
                whereClause = "WHERE e.local_day = CAST(? AS DATE) AND e.local_day >= CAST(? AS DATE)"
                binds = [normalized, scopeStart]
            } else {
                whereClause = "WHERE e.local_day = CAST(? AS DATE)"
                binds = [normalized]
            }
            let rows = try loadRows(
                connection: connection,
                whereClause: whereClause,
                binds: binds
            )
            let coverage = try loadCoverage(connection: connection)
            return DayDetailDatabaseDay(rows: rows, coverage: coverage)
        }
    }

    static func readAll(at url: URL) throws -> DayDetailArchive? {
        try withConnection(at: url) { connection in
            guard try hasViews(in: connection) else { return nil }
            // Subscription-era scope (nil when off or nothing is hidden).
            let scopeStart: String? = (try? ListeningDatabase.coverage(at: url))
                .flatMap { SubscriptionScope.activeFirstDay($0) }
            let artistMap = try loadEventArtists(
                connection: connection,
                whereClause: scopeStart == nil ? "" : "WHERE e.local_day >= CAST(? AS DATE)",
                binds: scopeStart.map { [$0] } ?? []
            )
            let result = try ListeningDatabase.statement(connection, """
                SELECT CAST(e.local_day AS VARCHAR),
                       e.event_id,
                       e.title,
                       e.album,
                       e.artist,
                       e.resolved_genre,
                       e.end_reason,
                       e.match_reason,
                       e.duration_ms,
                       e.recording_id,
                       e.track_id
                FROM v_day_detail_events e
                \(scopeStart == nil ? "" : "WHERE e.local_day >= CAST(? AS DATE)")
                ORDER BY e.local_day, e.local_start, e.event_id
                """, scopeStart.map { [$0] } ?? [])
            let dates = result[0].cast(to: String.self)
            let eventIDs = result[1].cast(to: Int64.self)
            let titles = result[2].cast(to: String.self)
            let albums = result[3].cast(to: String.self)
            let artists = result[4].cast(to: String.self)
            let genres = result[5].cast(to: String.self)
            let endReasons = result[6].cast(to: String.self)
            let matchReasons = result[7].cast(to: String.self)
            let milliseconds = result[8].cast(to: Int64.self)
            let recIDs = result[9].cast(to: Int64.self)
            let trackIDs = result[10].cast(to: Int64.self)

            var days: [String: [DayDetailRow]] = [:]
            for index in 0..<result.rowCount {
                let i = DBInt(index)
                guard let date = dates[i], let ms = milliseconds[i] else {
                    throw ListeningDatabaseError.invalidDatabase
                }
                let eventID = eventIDs[i]
                let eventArtists = eventID.flatMap { artistMap[$0] }
                let row = DayDetailRow(
                    title: titles[i],
                    album: albums[i],
                    artist: artists[i],
                    genre: genres[i],
                    reason: matchReasons[i] ?? endReasons[i],
                    milliseconds: ms,
                    plays: nil,
                    skips: nil,
                    playSource: nil,
                    recordingID: recIDs[i],
                    trackID: trackIDs[i],
                    artistIDs: eventArtists?.ids,
                    artistNames: eventArtists?.names
                )
                days[date, default: []].append(row)
            }
            let coverage = try loadCoverage(connection: connection)
            return DayDetailArchive(days: days, playCoverage: coverage)
        }
    }

    private static func withConnection<T>(
        at url: URL,
        _ body: (Connection) throws -> T
    ) throws -> T {
        do {
            let database = try ListeningDatabase.readOnlyDatabase(at: url)
            let connection = try database.connect()
            let metadata = try connection.query(
                "SELECT value FROM metadata WHERE key = 'schema_version'"
            )
            guard metadata.rowCount == 1,
                  let rawVersion = metadata[0].cast(to: String.self)[0],
                  Int(rawVersion) == ListeningDatabase.schemaVersion else {
                throw ListeningDatabaseError.invalidDatabase
            }
            let result = try body(connection)
            withExtendedLifetime(connection) {}
            return result
        } catch let error as ListeningDatabaseError {
            throw error
        } catch {
            throw ListeningDatabaseError.invalidDatabase
        }
    }

    private static func hasViews(in connection: Connection) throws -> Bool {
        let result = try connection.query("""
            SELECT table_name FROM information_schema.tables
            WHERE table_schema = 'main'
              AND table_name IN ('v_day_detail_events', 'v_day_play_coverage')
            """)
        let names = result[0].cast(to: String.self)
        var found = Set<String>()
        for index in 0..<result.rowCount {
            if let name = names[DBInt(index)] { found.insert(name) }
        }
        return found.contains("v_day_detail_events") && found.contains("v_day_play_coverage")
    }

    private static func loadEventArtists(
        connection: Connection,
        whereClause: String,
        binds: [String?]
    ) throws -> [Int64: (ids: [Int64], names: [String])] {
        let sql = """
            SELECT fa.row_id, fa.artist_id, ar.name
            FROM v_day_detail_events e
            JOIN v_fact_artists fa ON fa.row_id = e.event_id
            LEFT JOIN artists ar ON ar.artist_id = fa.artist_id
            \(whereClause)
            ORDER BY fa.row_id, fa.artist_id
            """
        let result = try ListeningDatabase.statement(connection, sql, binds)
        let rowIDs = result[0].cast(to: Int64.self)
        let artistIDs = result[1].cast(to: Int64.self)
        let artistNames = result[2].cast(to: String.self)
        var map: [Int64: (ids: [Int64], names: [String])] = [:]
        for index in 0..<result.rowCount {
            let i = DBInt(index)
            guard let rowID = rowIDs[i], let artistID = artistIDs[i] else { continue }
            var entry = map[rowID] ?? (ids: [], names: [])
            entry.ids.append(artistID)
            if let name = artistNames[i], !name.isEmpty {
                entry.names.append(name)
            }
            map[rowID] = entry
        }
        return map
    }

    private static func loadRows(
        connection: Connection,
        whereClause: String,
        binds: [String?]
    ) throws -> [DayDetailRow] {
        let artistMap = try loadEventArtists(connection: connection, whereClause: whereClause, binds: binds)
        let sql = """
            SELECT e.event_id,
                   e.title,
                   e.album,
                   e.artist,
                   e.resolved_genre,
                   e.end_reason,
                   e.match_reason,
                   e.duration_ms,
                   e.recording_id,
                   e.track_id
            FROM v_day_detail_events e
            \(whereClause)
            ORDER BY e.local_start, e.event_id
            """
        let result = try ListeningDatabase.statement(connection, sql, binds)
        let eventIDs = result[0].cast(to: Int64.self)
        let titles = result[1].cast(to: String.self)
        let albums = result[2].cast(to: String.self)
        let artists = result[3].cast(to: String.self)
        let genres = result[4].cast(to: String.self)
        let endReasons = result[5].cast(to: String.self)
        let matchReasons = result[6].cast(to: String.self)
        let milliseconds = result[7].cast(to: Int64.self)
        let recIDs = result[8].cast(to: Int64.self)
        let trackIDs = result[9].cast(to: Int64.self)
        var rows: [DayDetailRow] = []
        rows.reserveCapacity(Int(result.rowCount))
        for index in 0..<result.rowCount {
            let i = DBInt(index)
            guard let ms = milliseconds[i] else {
                throw ListeningDatabaseError.invalidDatabase
            }
            let eventArtists = eventIDs[i].flatMap { artistMap[$0] }
            rows.append(DayDetailRow(
                title: titles[i],
                album: albums[i],
                artist: artists[i],
                genre: genres[i],
                reason: matchReasons[i] ?? endReasons[i],
                milliseconds: ms,
                plays: nil,
                skips: nil,
                playSource: nil,
                recordingID: recIDs[i],
                trackID: trackIDs[i],
                artistIDs: eventArtists?.ids,
                artistNames: eventArtists?.names
            ))
        }
        return rows
    }

    private static func loadCoverage(connection: Connection) throws -> DayPlayCoverage? {
        let bounds = try connection.query("""
            SELECT CAST(daily_available AS INTEGER),
                   CAST(daily_through_day AS VARCHAR),
                   daily_source_availability
            FROM v_coverage_bounds
            LIMIT 1
            """)
        guard bounds.rowCount == 1 else { return nil }
        let available = (bounds[0].cast(to: Int32.self)[0] ?? 0) != 0
        let through = bounds[1].cast(to: String.self)[0]
        let availability = bounds[2].cast(to: String.self)[0]
        let counts = try connection.query("""
            SELECT CAST(COUNT(*) FILTER (WHERE local_day IS NOT NULL) AS BIGINT),
                   CAST(COUNT(*) FILTER (WHERE day_status IN ('unmatched', 'unsupported')) AS BIGINT),
                   CAST(COUNT(*) FILTER (WHERE day_status = 'ambiguous') AS BIGINT)
            FROM daily_track_counts
            """)
        let matched = counts.rowCount == 1 ? counts[0].cast(to: Int64.self)[0].map { Int($0) } : nil
        let unmatched = counts.rowCount == 1 ? counts[1].cast(to: Int64.self)[0].map { Int($0) } : nil
        let ambiguous = counts.rowCount == 1 ? counts[2].cast(to: Int64.self)[0].map { Int($0) } : nil
        return DayPlayCoverage(
            available: available,
            through: through,
            matchedDayRows: matched,
            unmatchedDayRows: unmatched,
            ambiguousKeys: ambiguous,
            unavailableReason: available ? nil : availability
        )
    }
}