import DuckDB
import Foundation

enum SongsDatabaseReader {
    /// A missing capability permits legacy JSON. A present but invalid report
    /// must not be replaced by stale sibling data.
    static func read(_ database: URL) throws -> SongsArchive? {
        let config = Database.Configuration()
        try config.setValue("READ_ONLY", forKey: "access_mode")
        let db = try Database(store: .file(at: database), configuration: config)
        let connection = try db.connect()
        let tables = try connection.query("""
            SELECT table_name FROM information_schema.tables
            WHERE table_schema = 'main' AND table_name = 'songs_metadata'
            """)
        guard tables.rowCount != 0 else { return nil }
        let metadata = try connection.query("SELECT schema_version, through::VARCHAR FROM songs_metadata WHERE id = 1")
        guard metadata.rowCount == 1, metadata[0].cast(to: Int32.self)[0] == 1,
              let through = metadata[1].cast(to: String.self)[0],
              HandoffContract.throughCompatibleWithDashboard(through, inDirectoryOf: database) else {
            throw ListeningDatabaseError.invalidDatabase
        }

        // FULL JOIN exposes orphan months for validation and retains songs
        // without reported months. No matching by display name or title.
        let rows = try connection.query("""
            SELECT c.position, c.id, c.title, c.artist, m.position, m.month,
                   m.plays, m.skips, m.milliseconds
            FROM songs_catalog c FULL JOIN songs_monthly m ON c.id = m.song_id
            ORDER BY c.position, m.position
            """)
        let positions = rows[0].cast(to: Int.self)
        let ids = rows[1].cast(to: String.self)
        let titles = rows[2].cast(to: String.self)
        let artists = rows[3].cast(to: String.self)
        let monthPositions = rows[4].cast(to: Int.self)
        let months = rows[5].cast(to: String.self)
        let plays = rows[6].cast(to: Int.self)
        let skips = rows[7].cast(to: Int.self)
        let durations = rows[8].cast(to: Int64.self)
        var songs: [SongRecord] = []
        var i: DBInt = 0
        while i < rows.rowCount {
            try Task.checkCancellation()
            guard let position = positions[i], position == songs.count,
                  let id = ids[i], let title = titles[i] else {
                throw ListeningDatabaseError.invalidDatabase
            }
            let artist = artists[i]
            var history: [SongMonth] = []
            repeat {
                guard ids[i] == id else { throw ListeningDatabaseError.invalidDatabase }
                if let monthPosition = monthPositions[i] {
                    guard monthPosition == history.count, let month = months[i],
                          let playCount = plays[i], let skipCount = skips[i], let ms = durations[i] else {
                        throw ListeningDatabaseError.invalidDatabase
                    }
                    history.append(SongMonth(month: month, plays: playCount, skips: skipCount, milliseconds: ms))
                }
                i += 1
            } while i < rows.rowCount && positions[i] == position
            songs.append(SongRecord(id: id, title: title, artist: artist, months: history))
        }
        let archive = SongsArchive(schemaVersion: 1, through: through, songs: songs)
        guard let normalized = SongsArchive.normalized(archive, checkCancellation: true) else {
            throw ListeningDatabaseError.invalidDatabase
        }
        return normalized
    }
}
