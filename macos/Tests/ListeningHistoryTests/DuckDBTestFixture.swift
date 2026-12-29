import DuckDB
import Foundation
@testable import ListeningHistory

enum DuckDBTestFixture {
    private static func sqlString(_ value: String?) -> String {
        guard let value else { return "NULL" }
        let escaped = value.replacingOccurrences(of: "'", with: "''")
        return "'\(escaped)'"
    }

    static func writeDashboardDatabase(
        to url: URL,
        endDate: String,
        rows: [DashboardRow],
        startDate: String? = nil,
        songs: (through: String, records: [SongRecord])? = nil
    ) throws {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let db = try Database(store: .file(at: url))
        let con = try db.connect()
        try con.execute("""
            CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL);
            CREATE TABLE activity_duration (
                local_date VARCHAR NOT NULL,
                local_hour TINYINT NOT NULL,
                artist_key VARCHAR,
                artist_name VARCHAR,
                song_key VARCHAR,
                song_title VARCHAR,
                duration_ms BIGINT NOT NULL,
                genre VARCHAR
            );
            CREATE TABLE daily_song_plays (
                local_date VARCHAR NOT NULL,
                artist_key VARCHAR NOT NULL,
                artist_name VARCHAR NOT NULL,
                song_key VARCHAR NOT NULL,
                song_title VARCHAR NOT NULL,
                plays BIGINT NOT NULL,
                skips BIGINT NOT NULL,
                source VARCHAR NOT NULL
            );
            """)
        let firstDate = startDate ?? rows.map(\.date).min() ?? endDate
        let meta: [(String, String)] = [
            ("schema_version", "1"),
            ("activity_start_date", firstDate),
            ("activity_end_date", endDate),
            ("daily_tracks_through_date", endDate),
        ]
        for (key, value) in meta {
            try con.execute("INSERT INTO metadata VALUES (\(sqlString(key)), \(sqlString(value)))")
        }
        for row in rows {
            let artistKey = row.artist.map(ListeningDatabase.canonicalArtistKey)
            try con.execute("""
                INSERT INTO activity_duration
                    (local_date, local_hour, artist_key, artist_name, song_key, song_title, duration_ms, genre)
                VALUES (\(sqlString(row.date)), 0, \(sqlString(artistKey)), \(sqlString(row.artist)),
                        NULL, NULL, \(row.milliseconds), \(sqlString(row.genre)))
                """)
        }
        if let songs {
            try writeSongsTables(on: con, through: songs.through, records: songs.records)
        }
        try con.execute("CHECKPOINT")
        withExtendedLifetime(con) {}
        withExtendedLifetime(db) {}
    }

    static func writeSongsTables(
        on con: Connection,
        through: String,
        records: [SongRecord]
    ) throws {
        try con.execute("""
            CREATE TABLE IF NOT EXISTS songs_metadata (
                id INTEGER PRIMARY KEY, schema_version INTEGER, through DATE
            );
            CREATE TABLE IF NOT EXISTS songs_catalog (
                id VARCHAR PRIMARY KEY, position INTEGER, title VARCHAR, artist VARCHAR,
                recording_key VARCHAR, isrc VARCHAR, album_title VARCHAR, genre VARCHAR,
                duration_ms BIGINT, catalog_id VARCHAR, identity_status VARCHAR, metadata_source VARCHAR
            );
            CREATE TABLE IF NOT EXISTS songs_monthly (
                song_id VARCHAR, position INTEGER, month VARCHAR,
                plays BIGINT, skips BIGINT, milliseconds BIGINT
            );
            DELETE FROM songs_metadata;
            DELETE FROM songs_catalog;
            DELETE FROM songs_monthly;
            INSERT INTO songs_metadata VALUES (1, 1, DATE \(sqlString(through)));
            """)
        for (pos, song) in records.enumerated() {
            try con.execute("""
                INSERT INTO songs_catalog VALUES (
                    \(sqlString(song.id)), \(pos), \(sqlString(song.title)), \(sqlString(song.artist)),
                    \(sqlString(song.recordingKey)), \(sqlString(song.isrc)), \(sqlString(song.albumTitle)),
                    \(sqlString(song.genre)), \(song.durationMS.map(String.init) ?? "NULL"),
                    \(sqlString(song.catalogID)), \(sqlString(song.identityStatus)),
                    \(sqlString(song.metadataSource))
                )
                """)
            for (mPos, month) in song.months.enumerated() {
                try con.execute("""
                    INSERT INTO songs_monthly VALUES (
                        \(sqlString(song.id)), \(mPos), \(sqlString(month.month)),
                        \(month.plays), \(month.skips), \(month.milliseconds)
                    )
                    """)
            }
        }
    }

    static func writeDatabaseFromSnapshotJSON(_ fixtureURL: URL, to databaseURL: URL) throws {
        let data = try Data(contentsOf: fixtureURL)
        let doc = try JSONDecoder().decode(DashboardDocument.self, from: data)
        try writeDashboardDatabase(to: databaseURL, endDate: doc.endDate, rows: doc.rows)
    }

    static func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ListeningHistoryTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // repo root
    }

    static func executeV2Schema(on con: Connection) throws {
        let schemaURL = repoRoot().appendingPathComponent("analysis/amstats/storage/schema.sql")
        let sql = try String(contentsOf: schemaURL, encoding: .utf8)
        try con.execute(sql)
    }

    static func executeV2Views(on con: Connection) throws {
        let viewsURL = repoRoot().appendingPathComponent("analysis/amstats/storage/views.sql")
        let sql = try String(contentsOf: viewsURL, encoding: .utf8)
        try con.execute(sql)
    }

    static func temporaryDatabaseURL(prefix: String = "listening-test") -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(ListeningDatabaseLocation.fileName)
    }
}
