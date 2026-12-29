import DuckDB
import Foundation
@testable import ListeningHistory

/// Synthetic `listening.duckdb` writer for feature regression tests. No private
/// exports, real library data or home paths are used.
enum FeatureDatabaseTestSupport {
    static func sql(_ value: String?) -> String {
        guard let value else { return "NULL" }
        return "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }

    static func sql(_ value: Int?) -> String {
        value.map(String.init) ?? "NULL"
    }

    static func sql(_ value: Bool?) -> String {
        guard let value else { return "NULL" }
        return value ? "TRUE" : "FALSE"
    }

    static func makeDatabase(
        at url: URL,
        dashboard: DashboardDocument? = nil,
        songs: SongsArchive? = nil,
        days: DayDetailArchive? = nil,
        includeDayTables: Bool? = nil,
        includeSongsTables: Bool? = nil
    ) throws {
        try? FileManager.default.removeItem(at: url)
        let database = try Database(store: .file(at: url))
        let con = try database.connect()
        try con.execute("CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL)")
        try con.execute("INSERT INTO metadata VALUES ('schema_version', '1')")
        if let endDate = dashboard?.endDate ?? songs?.through ?? days?.days.keys.max() {
            try con.execute("INSERT INTO metadata VALUES ('activity_end_date', \(sql(endDate)))")
        }
        try con.execute("""
            CREATE TABLE activity_duration (
                local_date VARCHAR NOT NULL, local_hour TINYINT NOT NULL,
                artist_key VARCHAR, artist_name VARCHAR, song_key VARCHAR, song_title VARCHAR,
                duration_ms BIGINT NOT NULL, genre VARCHAR, playlist_id VARCHAR,
                playlist_title VARCHAR, album_title VARCHAR)
            """)
        if let dashboard {
            for row in dashboard.rows {
                let artistKey = row.artist.map(ListeningDatabase.canonicalArtistKey)
                try con.execute("""
                    INSERT INTO activity_duration VALUES (
                        \(sql(row.date)), 0, \(sql(artistKey)), \(sql(row.artist)),
                        NULL, NULL, \(row.milliseconds), \(sql(row.genre)), NULL, NULL, NULL)
                    """)
            }
        }

        let createSongs = includeSongsTables ?? (songs != nil)
        if createSongs {
            try con.execute("""
                CREATE TABLE songs_metadata(id INTEGER PRIMARY KEY, schema_version INTEGER, through DATE);
                CREATE TABLE songs_catalog(id VARCHAR PRIMARY KEY, position INTEGER, title VARCHAR, artist VARCHAR);
                CREATE TABLE songs_monthly(song_id VARCHAR, position INTEGER, month VARCHAR,
                    plays BIGINT, skips BIGINT, milliseconds BIGINT)
                """)
            if let songs {
                try con.execute("INSERT INTO songs_metadata VALUES (1, 1, \(sql(songs.through)))")
                for (index, song) in songs.songs.enumerated() {
                    try con.execute("""
                        INSERT INTO songs_catalog VALUES (
                            \(sql(song.id)), \(index), \(sql(song.title)), \(sql(song.artist)))
                        """)
                    let months = song.months.sorted { $0.month < $1.month }
                    for (monthIndex, month) in months.enumerated() {
                        try con.execute("""
                            INSERT INTO songs_monthly VALUES (
                                \(sql(song.id)), \(monthIndex), \(sql(month.month)),
                                \(month.plays), \(month.skips), \(month.milliseconds))
                            """)
                    }
                }
            }
        }

        let createDays = includeDayTables ?? (days != nil)
        if createDays {
            try con.execute("""
                CREATE TABLE day_detail (
                    local_date VARCHAR NOT NULL, position BIGINT NOT NULL,
                    title VARCHAR, album VARCHAR, artist VARCHAR, genre VARCHAR,
                    reason VARCHAR, milliseconds BIGINT NOT NULL, plays BIGINT,
                    skips BIGINT, play_source VARCHAR, PRIMARY KEY (local_date, position));
                CREATE TABLE day_play_coverage (
                    available BOOLEAN, through VARCHAR, matched_day_rows BIGINT,
                    unmatched_day_rows BIGINT, ambiguous_keys BIGINT,
                    unavailable_reason VARCHAR)
                """)
            if let days {
                for date in days.days.keys.sorted() {
                    let rows = days.days[date] ?? []
                    for (position, row) in rows.enumerated() {
                        try con.execute("""
                            INSERT INTO day_detail VALUES (
                                \(sql(date)), \(position), \(sql(row.title)), \(sql(row.album)),
                                \(sql(row.artist)), \(sql(row.genre)), \(sql(row.reason)),
                                \(row.milliseconds), \(sql(row.plays)), \(sql(row.skips)),
                                \(sql(row.playSource)))
                            """)
                    }
                }
                if let coverage = days.playCoverage {
                    try con.execute("""
                        INSERT INTO day_play_coverage VALUES (
                            \(sql(coverage.available)), \(sql(coverage.through)),
                            \(sql(coverage.matchedDayRows)), \(sql(coverage.unmatchedDayRows)),
                            \(sql(coverage.ambiguousKeys)), \(sql(coverage.unavailableReason)))
                        """)
                }
            }
        }
        withExtendedLifetime(con) {}
        withExtendedLifetime(database) {}
    }
}
