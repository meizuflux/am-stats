import DuckDB
import Foundation
@testable import ListeningHistory

/// Synthetic v2 `listening.duckdb` writer for feature regression tests. No private
/// exports, real library data or home paths are used.
enum FeatureDatabaseTestSupport {
    static func sql(_ value: String?) -> String {
        DuckDBTestFixture.sqlString(value)
    }

    static func sql(_ value: Int?) -> String {
        DuckDBTestFixture.sqlInt(value)
    }

    static func sql(_ value: Bool?) -> String {
        DuckDBTestFixture.sqlBool(value)
    }

    static func makeDatabase(
        at url: URL,
        dashboard: DashboardDocument? = nil,
        songs: SongsArchive? = nil,
        days: DayDetailArchive? = nil,
        includeDayTables: Bool? = nil,
        includeSongsTables: Bool? = nil
    ) throws {
        var activityRows: [V2ActivityRow] = []
        if let days {
            for date in days.days.keys.sorted() {
                for row in days.days[date] ?? [] {
                    activityRows.append(V2ActivityRow(
                        date: date,
                        artist: row.artist,
                        title: row.title,
                        album: row.album,
                        genre: row.genre,
                        milliseconds: row.milliseconds,
                        matchReason: row.reason ?? "release_match",
                        recordingID: row.recordingID,
                        trackID: row.trackID
                    ))
                }
            }
        } else if let dashboard {
            for row in dashboard.rows {
                activityRows.append(V2ActivityRow(
                    date: row.date,
                    artist: row.artist,
                    genre: row.genre,
                    milliseconds: row.milliseconds
                ))
            }
        }

        let createSongs = includeSongsTables ?? (songs != nil)
        let createDays = includeDayTables ?? (days != nil)
        let includeViews = createSongs && createDays
        let dailyAvailability: String? = (days?.playCoverage?.available == true || songs?.through != nil)
            ? "available"
            : "missing"
        try DuckDBTestFixture.writeV2Database(
            to: url,
            activityRows: activityRows,
            songs: createSongs ? songs.map { (through: $0.through, records: $0.songs) } : nil,
            dailyAvailability: dailyAvailability,
            includeViews: includeViews,
            includeSongActivityEvents: days == nil
        )
        if !includeViews {
            // Re-run only requested subsets so tests simulating missing views behave cleanly.
            let db = try Database(store: .file(at: url))
            let con = try db.connect()
            try DuckDBTestFixture.executeV2Views(on: con)
            if !createSongs {
                try con.execute("""
                    DROP VIEW IF EXISTS v_songs_catalog;
                    DROP VIEW IF EXISTS v_song_months;
                    DROP VIEW IF EXISTS v_song_activity_months;
                    DROP VIEW IF EXISTS v_songs_through;
                    """)
            }
            if !createDays {
                try con.execute("""
                    DROP VIEW IF EXISTS v_day_detail_events;
                    DROP VIEW IF EXISTS v_day_play_coverage;
                    """)
            }
            try con.execute("CHECKPOINT")
            withExtendedLifetime(con) {}
            withExtendedLifetime(db) {}
        }
    }
}
