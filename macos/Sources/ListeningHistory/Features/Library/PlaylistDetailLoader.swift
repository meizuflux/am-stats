import DuckDB
import Foundation

/// Identity of a playlist as it appears in Play Activity: `id:<playlist_id>` when
/// the export links the play to a library playlist, else `ref:<playlist_ref>`.
/// Titles are not unique, so everything keys off this.
struct PlaylistDetailRequest: Equatable, Sendable {
    let key: String
    let title: String
    let startDate: String
    let endDate: String
    let periodLabel: String
    /// Artist filter active in the Overview when this row was clicked.
    var artist: String? = nil
    var artistKey: String? = nil
    var artistIsUnknown: Bool = false
}

struct PlaylistDetailSong: Equatable, Sendable, Identifiable {
    let rank: Int
    let title: String
    let artist: String?
    let milliseconds: Int64
    var id: Int { rank }
}

struct PlaylistDetailData: Equatable, Sendable {
    let title: String
    let createdISO: String?
    let trackCount: Int?
    let listenedMs: Int64
    let songsHeard: Int
    let activeDays: Int
    let topSongs: [PlaylistDetailSong]
}

enum PlaylistDetailLoader {
    /// Reads one playlist's listening for the Overview period straight from
    /// `listening.duckdb` (`playlists`, `playlist_items`, Play Activity events).
    /// No plays are inferred from durations; the panel reports time only.
    static func load(at url: URL, request: PlaylistDetailRequest) throws -> PlaylistDetailData {
        try ListeningDatabase.withReadOnlySession(at: url) { session in
            let connection = session.connection
            let isID = request.key.hasPrefix("id:")
            let value = String(request.key.dropFirst(request.key.hasPrefix("id:") ? 3 : 4))
            let filter = isID
                ? "e.playlist_id = CAST(? AS BIGINT)"
                : "e.playlist_id IS NULL AND e.playlist_ref = ?"
            let range = "e.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)"
            let binds: [String?] = [value, request.startDate, request.endDate]
            let artistScope = try ListeningDatabase.resolveArtistScope(
                connection: connection,
                artist: request.artist,
                artistKey: request.artistKey,
                artistIsUnknown: request.artistIsUnknown
            )
            let artistSQL = ListeningDatabase.artistJoinClause(
                for: artistScope,
                rowIDColumn: "e.event_id",
                obsJoinAlias: artistScope == .unknown ? "o" : nil
            )
            let obsJoin = artistScope == .unknown ? "LEFT JOIN observations o ON o.row_id = e.event_id" : ""

            var title = request.title
            var created: String?
            var trackCount: Int?
            if isID {
                let head = try ListeningDatabase.statement(connection, """
                    SELECT p.title,
                           CASE WHEN p.added_at > TIMESTAMP '1970-01-02'
                                THEN CAST(CAST(p.added_at AS DATE) AS VARCHAR) END,
                           CAST((SELECT count(*) FROM playlist_items i WHERE i.playlist_id = p.playlist_id) AS BIGINT)
                    FROM playlists p WHERE p.playlist_id = CAST(? AS BIGINT)
                    """, [value])
                if head.rowCount > 0 {
                    let i = DBInt(0)
                    if let t = head[0].cast(to: String.self)[i], !t.isEmpty { title = t }
                    created = head[1].cast(to: String.self)[i]
                    trackCount = head[2].cast(to: Int64.self)[i].map { Int($0) }
                }
            }

            let totals = try ListeningDatabase.statement(connection, """
                SELECT CAST(COALESCE(SUM(e.duration_ms), 0) AS BIGINT),
                       CAST(COUNT(DISTINCT coalesce(CAST(e.recording_id AS VARCHAR), CAST(e.track_id AS VARCHAR), e.title)) AS BIGINT),
                       CAST(COUNT(DISTINCT e.local_day) AS BIGINT)
                FROM v_day_detail_events e
                \(obsJoin)
                WHERE \(filter) AND \(range)
                  \(artistSQL)
                """, binds)
            var listened: Int64 = 0
            var songsHeard = 0
            var days = 0
            if totals.rowCount > 0 {
                let i = DBInt(0)
                listened = totals[0].cast(to: Int64.self)[i] ?? 0
                songsHeard = Int(totals[1].cast(to: Int64.self)[i] ?? 0)
                days = Int(totals[2].cast(to: Int64.self)[i] ?? 0)
            }

            let top = try ListeningDatabase.statement(connection, """
                SELECT any_value(e.title), any_value(e.artist), CAST(SUM(e.duration_ms) AS BIGINT) AS ms
                FROM v_day_detail_events e
                \(obsJoin)
                WHERE \(filter) AND \(range) AND e.title IS NOT NULL
                  \(artistSQL)
                GROUP BY coalesce(CAST(e.recording_id AS VARCHAR), CAST(e.track_id AS VARCHAR), e.title)
                ORDER BY ms DESC, 1
                LIMIT 10
                """, binds)
            let titles = top[0].cast(to: String.self)
            let artists = top[1].cast(to: String.self)
            let ms = top[2].cast(to: Int64.self)
            var songs: [PlaylistDetailSong] = []
            for index in 0..<top.rowCount {
                let i = DBInt(index)
                guard let songTitle = titles[i], let total = ms[i] else { continue }
                songs.append(PlaylistDetailSong(rank: songs.count + 1, title: songTitle, artist: artists[i], milliseconds: total))
            }
            return PlaylistDetailData(
                title: title, createdISO: created, trackCount: trackCount,
                listenedMs: listened, songsHeard: songsHeard, activeDays: days, topSongs: songs
            )
        }
    }
}
