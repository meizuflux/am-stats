import DuckDB
import Foundation

enum SongsDatabaseReader {
    /// Returns `nil` when the songs tables are absent. A present but invalid
    /// report must not be replaced by stale sibling data.
    static func read(_ database: URL) throws -> SongsArchive? {
        let db = try ListeningDatabase.readOnlyDatabase(at: database)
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

        // Older schema 1 catalogs may predate the nullable metadata columns.
        // Project each optional column only when it exists; missing columns are
        // read as NULL and never filled from a sibling JSON file.
        let columnRows = try connection.query("""
            SELECT column_name FROM information_schema.columns
            WHERE table_schema = 'main' AND table_name = 'songs_catalog'
            """)
        let catalogColumns = Set(columnRows[0].cast(to: String.self).compactMap { $0?.lowercased() })
        func optionalColumn(_ name: String, cast: String) -> String {
            catalogColumns.contains(name) ? "c.\(name)" : "CAST(NULL AS \(cast))"
        }
        let recordingKeyExpr = optionalColumn("recording_key", cast: "VARCHAR")
        let isrcExpr = optionalColumn("isrc", cast: "VARCHAR")
        let albumTitleExpr = optionalColumn("album_title", cast: "VARCHAR")
        let genreExpr = optionalColumn("genre", cast: "VARCHAR")
        let durationMSExpr = optionalColumn("duration_ms", cast: "BIGINT")
        let catalogIDExpr = optionalColumn("catalog_id", cast: "VARCHAR")
        let identityStatusExpr = optionalColumn("identity_status", cast: "VARCHAR")
        let metadataSourceExpr = optionalColumn("metadata_source", cast: "VARCHAR")

        // FULL JOIN exposes orphan months for validation and retains songs
        // without reported months. No matching by display name or title.
        let rows = try connection.query("""
            SELECT c.position, c.id, c.title, c.artist, m.position, m.month,
                   m.plays, m.skips, m.milliseconds,
                   \(recordingKeyExpr), \(isrcExpr), \(albumTitleExpr), \(genreExpr),
                   \(durationMSExpr), \(catalogIDExpr), \(identityStatusExpr), \(metadataSourceExpr)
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
        let recordingKeys = rows[9].cast(to: String.self)
        let isrcs = rows[10].cast(to: String.self)
        let albumTitles = rows[11].cast(to: String.self)
        let genres = rows[12].cast(to: String.self)
        let mediaDurations = rows[13].cast(to: Int64.self)
        let catalogIDs = rows[14].cast(to: String.self)
        let identityStatuses = rows[15].cast(to: String.self)
        let metadataSources = rows[16].cast(to: String.self)
        var songs: [SongRecord] = []
        var i: DBInt = 0
        while i < rows.rowCount {
            try Task.checkCancellation()
            guard let position = positions[i], position == songs.count,
                  let id = ids[i], let title = titles[i] else {
                throw ListeningDatabaseError.invalidDatabase
            }
            let artist = artists[i]
            let recordingKey = recordingKeys[i]
            let isrc = isrcs[i]
            let albumTitle = albumTitles[i]
            let genre = genres[i]
            let durationMS = mediaDurations[i]
            let catalogID = catalogIDs[i]
            let identityStatus = identityStatuses[i]
            let metadataSource = metadataSources[i]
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
            songs.append(SongRecord(
                id: id,
                title: title,
                artist: artist,
                months: history,
                recordingKey: recordingKey,
                isrc: isrc,
                albumTitle: albumTitle,
                genre: genre,
                durationMS: durationMS,
                catalogID: catalogID,
                identityStatus: identityStatus,
                metadataSource: metadataSource
            ))
        }
        let archive = SongsArchive(schemaVersion: 2, through: through, songs: songs)
        guard let normalized = SongsArchive.normalized(archive, checkCancellation: true) else {
            throw ListeningDatabaseError.invalidDatabase
        }
        return normalized
    }
}
