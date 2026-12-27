import DuckDB
import Foundation

/// On-demand day detail rows plus Daily Tracks coverage read from
/// `listening.duckdb`. A missing table returns `nil` so callers can distinguish
/// a database without day-detail data from a covered empty day.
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
            let tables = try tables(in: connection)
            guard tables.contains("day_detail") else { return nil }
            let rows = try loadRows(
                connection: connection,
                sql: """
                    SELECT title, album, artist, genre, reason, milliseconds,
                           plays, skips, play_source
                    FROM day_detail
                    WHERE local_date = ?
                    ORDER BY position
                    """,
                binds: [normalized]
            )
            let coverage = tables.contains("day_play_coverage")
                ? try loadCoverage(connection: connection)
                : nil
            return DayDetailDatabaseDay(rows: rows, coverage: coverage)
        }
    }

    /// Loads every day-detail row for all-history detail indexes. Returns nil
    /// when the database has no `day_detail` table.
    static func readAll(at url: URL) throws -> DayDetailArchive? {
        try withConnection(at: url) { connection in
            let tables = try tables(in: connection)
            guard tables.contains("day_detail") else { return nil }
            let result = try connection.query("""
                SELECT local_date, title, album, artist, genre, reason, milliseconds,
                       plays, skips, play_source
                FROM day_detail
                ORDER BY local_date, position
                """)
            let dates = result[0].cast(to: String.self)
            let titles = result[1].cast(to: String.self)
            let albums = result[2].cast(to: String.self)
            let artists = result[3].cast(to: String.self)
            let genres = result[4].cast(to: String.self)
            let reasons = result[5].cast(to: String.self)
            let milliseconds = result[6].cast(to: Int64.self)
            let plays = result[7].cast(to: Int64.self)
            let skips = result[8].cast(to: Int64.self)
            let playSources = result[9].cast(to: String.self)

            var days: [String: [DayDetailRow]] = [:]
            for index in 0..<result.rowCount {
                let i = DBInt(index)
                guard let date = dates[i], let ms = milliseconds[i] else {
                    throw ListeningDatabaseError.invalidDatabase
                }
                let row = DayDetailRow(
                    title: titles[i],
                    album: albums[i],
                    artist: artists[i],
                    genre: genres[i],
                    reason: reasons[i],
                    milliseconds: ms,
                    plays: plays[i].map { Int($0) },
                    skips: skips[i].map { Int($0) },
                    playSource: playSources[i]
                )
                days[date, default: []].append(row)
            }
            let coverage = tables.contains("day_play_coverage")
                ? try loadCoverage(connection: connection)
                : nil
            return DayDetailArchive(days: days, playCoverage: coverage)
        }
    }

    static func readCoverage(at url: URL) throws -> DayPlayCoverage? {
        try withConnection(at: url) { connection in
            let tables = try tables(in: connection)
            guard tables.contains("day_play_coverage") else { return nil }
            return try loadCoverage(connection: connection)
        }
    }

    // MARK: - Private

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

    private static func tables(in connection: Connection) throws -> Set<String> {
        let result = try connection.query("""
            SELECT table_name FROM information_schema.tables
            WHERE table_schema = 'main'
              AND table_name IN ('day_detail', 'day_play_coverage')
            """)
        let names = result[0].cast(to: String.self)
        var output = Set<String>()
        for index in 0..<result.rowCount {
            if let name = names[DBInt(index)] { output.insert(name) }
        }
        return output
    }

    private static func loadRows(
        connection: Connection,
        sql: String,
        binds: [String?]
    ) throws -> [DayDetailRow] {
        let result = try ListeningDatabase.statement(connection, sql, binds)
        let titles = result[0].cast(to: String.self)
        let albums = result[1].cast(to: String.self)
        let artists = result[2].cast(to: String.self)
        let genres = result[3].cast(to: String.self)
        let reasons = result[4].cast(to: String.self)
        let milliseconds = result[5].cast(to: Int64.self)
        let plays = result[6].cast(to: Int64.self)
        let skips = result[7].cast(to: Int64.self)
        let playSources = result[8].cast(to: String.self)
        var rows: [DayDetailRow] = []
        rows.reserveCapacity(Int(result.rowCount))
        for index in 0..<result.rowCount {
            let i = DBInt(index)
            guard let ms = milliseconds[i] else {
                throw ListeningDatabaseError.invalidDatabase
            }
            rows.append(DayDetailRow(
                title: titles[i],
                album: albums[i],
                artist: artists[i],
                genre: genres[i],
                reason: reasons[i],
                milliseconds: ms,
                plays: plays[i].map { Int($0) },
                skips: skips[i].map { Int($0) },
                playSource: playSources[i]
            ))
        }
        return rows
    }

    private static func loadCoverage(connection: Connection) throws -> DayPlayCoverage? {
        let result = try connection.query("""
            SELECT available, through, matched_day_rows, unmatched_day_rows,
                   ambiguous_keys, unavailable_reason
            FROM day_play_coverage
            """)
        guard result.rowCount > 0 else { return nil }
        guard result.rowCount == 1 else { throw ListeningDatabaseError.invalidDatabase }
        let available = result[0].cast(to: Bool.self)[0]
        let through = result[1].cast(to: String.self)[0]
        let matched = result[2].cast(to: Int64.self)[0].map { Int($0) }
        let unmatched = result[3].cast(to: Int64.self)[0].map { Int($0) }
        let ambiguous = result[4].cast(to: Int64.self)[0].map { Int($0) }
        let reason = result[5].cast(to: String.self)[0]
        return DayPlayCoverage(
            available: available,
            through: through,
            matchedDayRows: matched,
            unmatchedDayRows: unmatched,
            ambiguousKeys: ambiguous,
            unavailableReason: reason
        )
    }
}
