import DuckDB
import Foundation

struct ReplayArchive: Decodable, Equatable, Sendable {
    struct Daily: Decodable, Equatable, Sendable {
        let date: String
        let milliseconds, plays: Int64
    }

    struct Rank: Decodable, Equatable, Sendable {
        let id: String?
        let name: String
        let milliseconds: Int64
        let plays, albumContextMilliseconds, unknownContextMilliseconds: Int64?
    }

    struct Period: Decodable, Equatable, Sendable {
        let key, firstDay, lastDay: String
        let partial: Bool
        let milliseconds, plays, skips: Int64
        let activeDays, artistCount, songCount, streakDays: Int32
        let streakStart, streakEnd: String?
        let genreMilliseconds: Int64
        let daily: [Daily]
        let artists, songs, albums, genres: [Rank]
    }

    let schemaVersion: Int
    let through: String?
    let periods: [Period]

    private static let invalid = ImportFailure.validationFailed("Invalid Replay snapshot.")

    /// Compare both representations before hashing the unpublished generation.
    /// Legacy generations are never rewritten or required to contain these tables.
    static func validateStaged(database: URL) throws {
        do {
            let report = database.deletingLastPathComponent().appendingPathComponent("replay.json")
            let expected = try JSONDecoder().decode(Self.self, from: Data(contentsOf: report))
            guard try read(database: database) == expected else { throw invalid }
        } catch {
            throw invalid
        }
    }

    static func read(database: URL) throws -> Self {
        let config = Database.Configuration()
        try config.setValue("READ_ONLY", forKey: "access_mode")
        let db = try Database(store: .file(at: database), configuration: config)
        let connection = try db.connect()
        let metadata = try connection.query("SELECT schema_version, through::VARCHAR FROM replay_metadata")
        guard metadata.rowCount == 1, metadata[0].cast(to: Int32.self)[0] == 1 else { throw invalid }

        func grouped<T>(_ sql: String, decode: (ResultSet, DBInt) throws -> T) throws -> [String: [T]] {
            let rows = try connection.query(sql + " ORDER BY period_key, position")
            var groups: [String: [T]] = [:]
            for i in 0..<rows.rowCount {
                guard let key = rows[0].cast(to: String.self)[i],
                      let position = rows[1].cast(to: Int32.self)[i],
                      Int(position) == (groups[key]?.count ?? 0) + 1 else { throw invalid }
                groups[key, default: []].append(try decode(rows, i))
            }
            return groups
        }

        var daily = try grouped("""
            SELECT period_key, position, date::VARCHAR, milliseconds, plays FROM replay_daily
            """) { rows, i in
            guard let date = rows[2].cast(to: String.self)[i],
                  let ms = rows[3].cast(to: Int64.self)[i],
                  let plays = rows[4].cast(to: Int64.self)[i] else { throw invalid }
            return Daily(date: date, milliseconds: ms, plays: plays)
        }

        func rankings(_ kind: String) throws -> [String: [Rank]] {
            let extra = kind == "album" ? ", album_context_milliseconds, unknown_context_milliseconds" : ""
            return try grouped("""
                SELECT period_key, position, item_id, name, milliseconds, plays\(extra)
                FROM replay_\(kind)_rankings
                """) { rows, i in
                guard let name = rows[3].cast(to: String.self)[i],
                      let ms = rows[4].cast(to: Int64.self)[i] else { throw invalid }
                return Rank(id: rows[2].cast(to: String.self)[i], name: name, milliseconds: ms,
                            plays: rows[5].cast(to: Int64.self)[i],
                            albumContextMilliseconds: kind == "album" ? rows[6].cast(to: Int64.self)[i] : nil,
                            unknownContextMilliseconds: kind == "album" ? rows[7].cast(to: Int64.self)[i] : nil)
            }
        }

        var artists = try rankings("artist"), songs = try rankings("song")
        var albums = try rankings("album"), genres = try rankings("genre")
        let rows = try connection.query("""
            SELECT period_key, first_day::VARCHAR, last_day::VARCHAR, partial,
                   milliseconds, plays, skips, active_days, artist_count, song_count, streak_days,
                   streak_start::VARCHAR, streak_end::VARCHAR, genre_milliseconds
            FROM replay_periods ORDER BY period_key
            """)
        var periods: [Period] = []
        for i in 0..<rows.rowCount {
            guard let key = rows[0].cast(to: String.self)[i],
                  let first = rows[1].cast(to: String.self)[i],
                  let last = rows[2].cast(to: String.self)[i],
                  let partial = rows[3].cast(to: Bool.self)[i],
                  let ms = rows[4].cast(to: Int64.self)[i],
                  let plays = rows[5].cast(to: Int64.self)[i],
                  let skips = rows[6].cast(to: Int64.self)[i],
                  let active = rows[7].cast(to: Int32.self)[i],
                  let artistCount = rows[8].cast(to: Int32.self)[i],
                  let songCount = rows[9].cast(to: Int32.self)[i],
                  let streak = rows[10].cast(to: Int32.self)[i],
                  let genreMS = rows[13].cast(to: Int64.self)[i] else { throw invalid }
            periods.append(Period(
                key: key, firstDay: first, lastDay: last, partial: partial,
                milliseconds: ms, plays: plays, skips: skips, activeDays: active,
                artistCount: artistCount, songCount: songCount, streakDays: streak,
                streakStart: rows[11].cast(to: String.self)[i], streakEnd: rows[12].cast(to: String.self)[i],
                genreMilliseconds: genreMS, daily: daily.removeValue(forKey: key) ?? [],
                artists: artists.removeValue(forKey: key) ?? [], songs: songs.removeValue(forKey: key) ?? [],
                albums: albums.removeValue(forKey: key) ?? [], genres: genres.removeValue(forKey: key) ?? []))
        }
        guard daily.isEmpty, artists.isEmpty, songs.isEmpty, albums.isEmpty, genres.isEmpty else { throw invalid }
        return Self(schemaVersion: 1, through: metadata[1].cast(to: String.self)[0], periods: periods)
    }
}
