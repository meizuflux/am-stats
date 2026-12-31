import DuckDB
import Foundation

extension ListeningDatabase {
    static func summarize(
        connection: Connection,
        query: ListeningQuery,
        metadata: [String: String],
        coverage: ListeningDatabaseCoverage
    ) throws -> ListeningSummary {
        _ = metadata
        let activityCoverage = coverage.activityCoverage(for: query)
        let dailyCoverage = coverage.dailyTracksCoverage(for: query)
        let artistScope = try resolveArtistScope(connection: connection, for: query)

        var duration: Int64?
        var plays: Int64?
        var distinctArtists: Int?
        var distinctSongs: Int?
        var activityByDate: [String: Int64] = [:]
        var playsByDate: [String: Int64] = [:]
        var observedActivityDays = Set<String>()
        var observedDailyDays = Set<String>()
        var heatmap = ListeningHeatmap.empty(coverage: .none)

        if activityCoverage != .none {
            let obsAct = try loadObservedActivityDays(connection: connection, query: query)
            observedActivityDays = obsAct.days
            if !artistScope.isFiltered {
                activityByDate = obsAct.totals
                if obsAct.totals.isEmpty {
                    duration = nil
                    distinctArtists = nil
                    distinctSongs = nil
                } else {
                    duration = obsAct.totals.values.reduce(0, SafeMath.saturatingAdd)
                    let counts = try statement(connection, """
                        SELECT CAST(COUNT(DISTINCT fa.artist_id) AS BIGINT),
                               CAST(COUNT(DISTINCT CASE
                                   WHEN a.recording_id IS NOT NULL THEN 'recording:' || CAST(a.recording_id AS VARCHAR)
                                   WHEN a.track_id IS NOT NULL THEN 'track:' || CAST(a.track_id AS VARCHAR)
                               END) AS BIGINT)
                        FROM v_activity a
                        LEFT JOIN v_fact_artists fa ON fa.row_id = a.event_id
                        WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                        """, [query.startDate, query.endDate])
                    if counts.rowCount == 1 {
                        distinctArtists = Int(counts[0].cast(to: Int64.self)[0] ?? 0)
                        distinctSongs = Int(counts[1].cast(to: Int64.self)[0] ?? 0)
                    } else {
                        distinctArtists = 0
                        distinctSongs = 0
                    }
                }
            } else {
                let scoped = try loadScopedActivityAggregates(
                    connection: connection,
                    query: query,
                    artistScope: artistScope
                )
                activityByDate = scoped.daily
                duration = observedActivityDays.isEmpty ? nil : scoped.duration
                distinctArtists = observedActivityDays.isEmpty ? nil : scoped.distinctArtists
                distinctSongs = observedActivityDays.isEmpty ? nil : scoped.distinctSongs
            }
            heatmap = try loadHeatmap(
                connection: connection,
                query: query,
                artistScope: artistScope,
                activityCoverage: activityCoverage
            )
        }

        if dailyCoverage != .none {
            let obsCounts = try loadObservedCountDays(connection: connection, query: query)
            observedDailyDays = obsCounts.days
            if !artistScope.isFiltered {
                playsByDate = obsCounts.totals
                plays = obsCounts.totals.isEmpty
                    ? nil
                    : obsCounts.totals.values.reduce(0, SafeMath.saturatingAdd)
            } else {
                let scopedPlays = try loadScopedPlayDaily(
                    connection: connection,
                    query: query,
                    artistScope: artistScope
                )
                playsByDate = scopedPlays
                if observedDailyDays.isEmpty {
                    plays = nil
                } else {
                    plays = scopedPlays.values.reduce(0, SafeMath.saturatingAdd)
                }
            }
        }

        // Never mix source_day (Daily Tracks) and local_day (Play Activity) in one ListeningRankItem.
        // When Daily Tracks covers under half the window, plays would rank a few days
        // against the whole range, so rank by listening time instead.
        let playsTooSparse = activityCoverage != .none && playsCoverageIsSparse(
            coveredDays: coverage.dailyTracksDayCount(in: query),
            windowDays: ListeningDatabaseCoverage.dayCount(query.startDate, query.endDate))
        let songs = try loadTopSongs(
            connection: connection,
            query: query,
            artistScope: artistScope,
            activityCoverage: activityCoverage,
            dailyCoverage: playsTooSparse ? .none : dailyCoverage
        )
        let artists = try loadTopArtists(
            connection: connection,
            query: query,
            artistScope: artistScope,
            activityCoverage: activityCoverage,
            dailyCoverage: dailyCoverage
        )

        let dailyActivity = buildDailyActivity(
            query: query,
            artistIsFiltered: artistScope.isFiltered,
            activityCoverage: activityCoverage,
            dailyCoverage: dailyCoverage,
            observedActivityDays: observedActivityDays,
            observedDailyDays: observedDailyDays,
            activityByDate: activityByDate,
            playsByDate: playsByDate
        )

        return ListeningSummary(
            query: query,
            coverage: coverage,
            activityCoverage: activityCoverage,
            dailyTracksCoverage: dailyCoverage,
            durationMilliseconds: duration,
            plays: plays,
            distinctArtists: distinctArtists,
            distinctSongs: distinctSongs,
            topSongs: songs,
            topArtists: artists,
            dailyActivity: dailyActivity,
            heatmap: heatmap
        )
    }

    /// True when the Daily Tracks bounds cover some, but fewer than half, of the window's days.
    static func playsCoverageIsSparse(coveredDays: Int, windowDays: Int) -> Bool {
        coveredDays > 0 && windowDays > 0 && coveredDays * 2 < windowDays
    }

    private static func loadObservedActivityDays(
        connection: Connection,
        query: ListeningQuery
    ) throws -> (days: Set<String>, totals: [String: Int64]) {
        let result = try statement(connection, """
            SELECT CAST(day AS VARCHAR), CAST(activity_ms AS BIGINT)
            FROM v_home_daily_activity
            WHERE day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
              AND activity_ms IS NOT NULL
            """, [query.startDate, query.endDate])
        let dates = result[0].cast(to: String.self)
        let amounts = result[1].cast(to: Int64.self)
        var days = Set<String>()
        var totals: [String: Int64] = [:]
        for index in 0..<result.rowCount {
            let i = DBInt(index)
            guard let date = dates[i], let amount = amounts[i] else { continue }
            days.insert(date)
            totals[date] = amount
        }
        return (days, totals)
    }

    private static func loadObservedCountDays(
        connection: Connection,
        query: ListeningQuery
    ) throws -> (days: Set<String>, totals: [String: Int64]) {
        let result = try statement(connection, """
            SELECT CAST(day AS VARCHAR), CAST(plays AS BIGINT)
            FROM v_home_daily_counts
            WHERE day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
              AND plays IS NOT NULL
            """, [query.startDate, query.endDate])
        let dates = result[0].cast(to: String.self)
        let amounts = result[1].cast(to: Int64.self)
        var days = Set<String>()
        var totals: [String: Int64] = [:]
        for index in 0..<result.rowCount {
            let i = DBInt(index)
            guard let date = dates[i], let amount = amounts[i] else { continue }
            days.insert(date)
            totals[date] = amount
        }
        return (days, totals)
    }

    private static func loadScopedActivityAggregates(
        connection: Connection,
        query: ListeningQuery,
        artistScope: ArtistScope
    ) throws -> (duration: Int64, distinctArtists: Int, distinctSongs: Int, daily: [String: Int64]) {
        let artistSQL = artistJoinClause(
            for: artistScope,
            rowIDColumn: "a.event_id",
            obsJoinAlias: artistScope == .unknown ? "o" : nil
        )
        let obsJoin = artistScope == .unknown ? "LEFT JOIN observations o ON o.row_id = a.event_id" : ""
        let dailyResult = try statement(connection, """
            SELECT CAST(a.local_day AS VARCHAR), CAST(SUM(a.duration_ms) AS BIGINT)
            FROM v_activity a
            \(obsJoin)
            WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
              \(artistSQL)
            GROUP BY a.local_day
            """, [query.startDate, query.endDate])
        let dates = dailyResult[0].cast(to: String.self)
        let amounts = dailyResult[1].cast(to: Int64.self)
        var daily: [String: Int64] = [:]
        var duration: Int64 = 0
        for index in 0..<dailyResult.rowCount {
            let i = DBInt(index)
            guard let date = dates[i], let ms = amounts[i] else { continue }
            daily[date] = ms
            duration = SafeMath.saturatingAdd(duration, ms)
        }
        let distinctSongs = try distinctSongsCount(connection: connection, query: query)
        let distinctArtists: Int
        switch artistScope {
        case .unknown, .unmatched:
            distinctArtists = 0
        case .ids(let ids):
            let res = try statement(connection, """
                SELECT CAST(COUNT(DISTINCT fa.artist_id) AS BIGINT)
                FROM v_activity a
                JOIN v_fact_artists fa ON fa.row_id = a.event_id
                WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                  AND fa.artist_id IN (\(idListSQL(ids)))
                """, [query.startDate, query.endDate])
            distinctArtists = res.rowCount == 1 ? Int(res[0].cast(to: Int64.self)[0] ?? 0) : 0
        case .all:
            distinctArtists = 0
        }
        return (duration, distinctArtists, distinctSongs, daily)
    }

    private static func loadScopedPlayDaily(
        connection: Connection,
        query: ListeningQuery,
        artistScope: ArtistScope
    ) throws -> [String: Int64] {
        let artistSQL = artistJoinClause(
            for: artistScope,
            rowIDColumn: "d.count_id",
            obsJoinAlias: artistScope == .unknown ? "o" : nil
        )
        let obsJoin = artistScope == .unknown ? "LEFT JOIN observations o ON o.row_id = d.count_id" : ""
        let result = try statement(connection, """
            SELECT CAST(d.source_day AS VARCHAR), CAST(SUM(d.plays) AS BIGINT)
            FROM v_counts d
            \(obsJoin)
            WHERE d.source_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
              AND d.plays IS NOT NULL
              \(artistSQL)
            GROUP BY d.source_day
            """, [query.startDate, query.endDate])
        let dates = result[0].cast(to: String.self)
        let counts = result[1].cast(to: Int64.self)
        var output: [String: Int64] = [:]
        for index in 0..<result.rowCount {
            let i = DBInt(index)
            guard let date = dates[i], let count = counts[i] else { continue }
            output[date] = count
        }
        return output
    }

    private static func buildDailyActivity(
        query: ListeningQuery,
        artistIsFiltered: Bool,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage,
        observedActivityDays: Set<String>,
        observedDailyDays: Set<String>,
        activityByDate: [String: Int64],
        playsByDate: [String: Int64]
    ) -> [ListeningDayActivity] {
        guard let start = CivilDate.parseISO(query.startDate),
              let end = CivilDate.parseISO(query.endDate) else { return [] }
        var days: [ListeningDayActivity] = []
        days.reserveCapacity(end.dayNumber - start.dayNumber + 1)
        for dayNumber in start.dayNumber...end.dayNumber {
            let iso = CivilDate.fromDayNumber(dayNumber).isoString
            let activity: Int64?
            if activityCoverage == .none || !observedActivityDays.contains(iso) {
                activity = nil
            } else {
                activity = activityByDate[iso] ?? (artistIsFiltered ? 0 : nil)
            }
            let plays: Int64?
            if dailyCoverage == .none || !observedDailyDays.contains(iso) {
                plays = nil
            } else {
                plays = playsByDate[iso] ?? (artistIsFiltered ? 0 : nil)
            }
            days.append(ListeningDayActivity(date: iso, milliseconds: activity, plays: plays))
        }
        return days
    }

    private static func loadHeatmap(
        connection: Connection,
        query: ListeningQuery,
        artistScope: ArtistScope,
        activityCoverage: ListeningMetricCoverage
    ) throws -> ListeningHeatmap {
        guard activityCoverage != .none else { return .empty(coverage: .none) }
        let sql: String
        switch artistScope {
        case .all:
            sql = """
                SELECT CAST(day AS VARCHAR), CAST(hour AS BIGINT), CAST(activity_ms AS BIGINT)
                FROM v_home_hourly
                WHERE day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                """
        case .ids(let ids):
            if ids.count == 1 {
                sql = """
                    SELECT CAST(day AS VARCHAR), CAST(hour AS BIGINT), CAST(SUM(activity_ms) AS BIGINT)
                    FROM v_home_artist_hourly
                    WHERE day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                      AND artist_id IN (\(idListSQL(ids)))
                    GROUP BY day, hour
                    """
            } else {
                sql = """
                    SELECT CAST(a.local_day AS VARCHAR),
                           CAST(hour(a.local_start) AS BIGINT),
                           CAST(SUM(a.duration_ms) AS BIGINT)
                    FROM v_activity a
                    WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                      \(artistJoinClause(for: .ids(ids), rowIDColumn: "a.event_id"))
                    GROUP BY a.local_day, hour(a.local_start)
                    """
            }
        case .unknown:
            sql = """
                SELECT CAST(a.local_day AS VARCHAR),
                       CAST(hour(a.local_start) AS BIGINT),
                       CAST(SUM(a.duration_ms) AS BIGINT)
                FROM v_activity a
                LEFT JOIN observations o ON o.row_id = a.event_id
                WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                  \(artistJoinClause(for: .unknown, rowIDColumn: "a.event_id", obsJoinAlias: "o"))
                GROUP BY a.local_day, hour(a.local_start)
                """
        case .unmatched:
            return ListeningHeatmap(
                values: Array(repeating: Array<Int64?>(repeating: 0, count: 24), count: 7),
                coverage: activityCoverage
            )
        }
        let result = try statement(connection, sql, [query.startDate, query.endDate])
        var values = Array(repeating: Array<Int64>(repeating: 0, count: 24), count: 7)
        let dates = result[0].cast(to: String.self)
        let hours = result[1].cast(to: Int64.self)
        let totals = result[2].cast(to: Int64.self)
        for index in 0..<result.rowCount {
            let i = DBInt(index)
            guard let date = dates[i], let day = CivilDate.parseISO(date),
                  let hour = hours[i], (0..<24).contains(hour),
                  let total = totals[i] else { continue }
            let weekday = ((day.dayNumber + 3) % 7 + 7) % 7
            values[weekday][Int(hour)] = SafeMath.saturatingAdd(values[weekday][Int(hour)], total)
        }
        return ListeningHeatmap(
            values: values.map { $0.map { Optional($0) } },
            coverage: activityCoverage
        )
    }

    static func loadTopSongs(
        connection: Connection,
        query: ListeningQuery,
        artistScope: ArtistScope,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage
    ) throws -> [ListeningRankItem] {
        // Source-day plays take precedence when Daily Tracks covers the range;
        // local-day duration is used otherwise. Never mix both bases in one item.
        if dailyCoverage != .none {
            let artistSQL = artistJoinClause(
                for: artistScope,
                rowIDColumn: "d.count_id",
                obsJoinAlias: artistScope == .unknown ? "o" : nil
            )
            let sql = """
                SELECT d.recording_id,
                       CASE WHEN d.recording_id IS NULL THEN d.track_id END AS standalone_track_id,
                       CASE WHEN COUNT(DISTINCT d.artist_id) = 1 THEN MIN(d.artist_id) END AS artist_id,
                       MAX(coalesce(t.title, r.title, o.title)) AS title,
                       MAX(coalesce(ar.name, o.artist)) AS artist,
                       CAST(SUM(d.plays) AS BIGINT) AS plays,
                       CAST(SUM(d.skips) AS BIGINT) AS skips
                FROM v_counts d
                LEFT JOIN observations o ON o.row_id = d.count_id
                LEFT JOIN tracks t ON t.track_id = d.track_id
                LEFT JOIN recordings r ON r.recording_id = d.recording_id
                LEFT JOIN artists ar ON ar.artist_id = d.artist_id
                WHERE d.source_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                  AND (d.recording_id IS NOT NULL OR d.track_id IS NOT NULL)
                  AND d.plays IS NOT NULL
                  \(artistSQL)
                GROUP BY 1, 2
                ORDER BY plays DESC NULLS LAST, title ASC, artist ASC
                LIMIT 5
                """
            let result = try statement(connection, sql, [query.startDate, query.endDate])
            return decodeSongRankRows(result, mode: .plays)
        }
        guard activityCoverage != .none else { return [] }
        let artistSQL = artistJoinClause(
            for: artistScope,
            rowIDColumn: "a.event_id",
            obsJoinAlias: artistScope == .unknown ? "o" : nil
        )
        let sql = """
            SELECT a.recording_id,
                   CASE WHEN a.recording_id IS NULL THEN a.track_id END AS standalone_track_id,
                   CASE WHEN COUNT(DISTINCT a.artist_id) = 1 THEN MIN(a.artist_id) END AS artist_id,
                   MAX(coalesce(t.title, r.title, o.title)) AS title,
                   MAX(coalesce(ar.name, a.resolved_artist, o.artist)) AS artist,
                   CAST(SUM(a.duration_ms) AS BIGINT) AS ms
            FROM v_activity a
            LEFT JOIN observations o ON o.row_id = a.event_id
            LEFT JOIN tracks t ON t.track_id = a.track_id
            LEFT JOIN recordings r ON r.recording_id = a.recording_id
            LEFT JOIN artists ar ON ar.artist_id = a.artist_id
            WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
              AND (a.recording_id IS NOT NULL OR a.track_id IS NOT NULL)
              \(artistSQL)
            GROUP BY 1, 2
            ORDER BY ms DESC NULLS LAST, title ASC, artist ASC
            LIMIT 5
            """
        let result = try statement(connection, sql, [query.startDate, query.endDate])
        return decodeSongRankRows(result, mode: .milliseconds)
    }

    static func loadTopArtists(
        connection: Connection,
        query: ListeningQuery,
        artistScope: ArtistScope,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage
    ) throws -> [ListeningRankItem] {
        if case .unknown = artistScope { return [] }
        if activityCoverage != .none {
            let scopeClause: String
            switch artistScope {
            case .all: scopeClause = ""
            case .ids(let ids): scopeClause = " AND fa.artist_id IN (\(idListSQL(ids)))"
            case .unknown, .unmatched: return []
            }
            let sql = """
                SELECT fa.artist_id,
                       MAX(ar.name) AS artist_name,
                       CAST(SUM(a.duration_ms) AS BIGINT) AS ms
                FROM v_activity a
                JOIN v_fact_artists fa ON fa.row_id = a.event_id
                LEFT JOIN artists ar ON ar.artist_id = fa.artist_id
                WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                  \(scopeClause)
                GROUP BY fa.artist_id
                ORDER BY ms DESC NULLS LAST, artist_name ASC
                LIMIT 5
                """
            let result = try statement(connection, sql, [query.startDate, query.endDate])
            return decodeArtistRankRows(result, mode: .milliseconds)
        }
        guard dailyCoverage != .none else { return [] }
        let scopeClause: String
        switch artistScope {
        case .all: scopeClause = ""
        case .ids(let ids): scopeClause = " AND fa.artist_id IN (\(idListSQL(ids)))"
        case .unknown, .unmatched: return []
        }
        let sql = """
            SELECT fa.artist_id,
                   MAX(ar.name) AS artist_name,
                   CAST(SUM(d.plays) AS BIGINT) AS plays,
                   CAST(SUM(d.skips) AS BIGINT) AS skips
            FROM v_counts d
            JOIN v_fact_artists fa ON fa.row_id = d.count_id
            LEFT JOIN artists ar ON ar.artist_id = fa.artist_id
            WHERE d.source_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
              AND d.plays IS NOT NULL
              \(scopeClause)
            GROUP BY fa.artist_id
            ORDER BY plays DESC NULLS LAST, artist_name ASC
            LIMIT 5
            """
        let result = try statement(connection, sql, [query.startDate, query.endDate])
        return decodeArtistRankRows(result, mode: .plays)
    }

    private enum RankMode { case plays, milliseconds }

    private static func decodeSongRankRows(_ result: ResultSet, mode: RankMode) -> [ListeningRankItem] {
        let recIDs = result[0].cast(to: Int64.self)
        let trackIDs = result[1].cast(to: Int64.self)
        let artistIDs = result[2].cast(to: Int64.self)
        let titles = result[3].cast(to: String.self)
        let artists = result[4].cast(to: String.self)
        var items: [ListeningRankItem] = []
        items.reserveCapacity(Int(result.rowCount))
        switch mode {
        case .plays:
            let playsCol = result[5].cast(to: Int64.self)
            let skipsCol = result[6].cast(to: Int64.self)
            for index in 0..<result.rowCount {
                let i = DBInt(index)
                let recID = recIDs[i]
                let trackID = trackIDs[i]
                let songKey = canonicalSongKey(recordingID: recID, trackID: trackID)
                let title = titles[i] ?? songKey ?? ""
                let artist = artists[i]
                let artistID = artistIDs[i]
                items.append(ListeningRankItem(
                    artistKey: artistID.map(String.init) ?? artist.map(canonicalArtistKey),
                    songKey: songKey,
                    title: title,
                    artist: artist,
                    milliseconds: nil,
                    plays: playsCol[i],
                    skips: skipsCol[i],
                    recordingID: recID,
                    trackID: trackID,
                    artistID: artistID
                ))
            }
        case .milliseconds:
            let msCol = result[5].cast(to: Int64.self)
            for index in 0..<result.rowCount {
                let i = DBInt(index)
                let recID = recIDs[i]
                let trackID = trackIDs[i]
                let songKey = canonicalSongKey(recordingID: recID, trackID: trackID)
                let title = titles[i] ?? songKey ?? ""
                let artist = artists[i]
                let artistID = artistIDs[i]
                items.append(ListeningRankItem(
                    artistKey: artistID.map(String.init) ?? artist.map(canonicalArtistKey),
                    songKey: songKey,
                    title: title,
                    artist: artist,
                    milliseconds: msCol[i],
                    plays: nil,
                    skips: nil,
                    recordingID: recID,
                    trackID: trackID,
                    artistID: artistID
                ))
            }
        }
        return items
    }

    private static func decodeArtistRankRows(_ result: ResultSet, mode: RankMode) -> [ListeningRankItem] {
        let artistIDs = result[0].cast(to: Int64.self)
        let names = result[1].cast(to: String.self)
        var items: [ListeningRankItem] = []
        items.reserveCapacity(Int(result.rowCount))
        switch mode {
        case .milliseconds:
            let msCol = result[2].cast(to: Int64.self)
            for index in 0..<result.rowCount {
                let i = DBInt(index)
                let artistID = artistIDs[i]
                let name = names[i] ?? artistID.map { "Artist \($0)" } ?? ""
                items.append(ListeningRankItem(
                    artistKey: artistID.map(String.init),
                    songKey: nil,
                    title: name,
                    artist: nil,
                    milliseconds: msCol[i],
                    plays: nil,
                    skips: nil,
                    recordingID: nil,
                    trackID: nil,
                    artistID: artistID
                ))
            }
        case .plays:
            let playsCol = result[2].cast(to: Int64.self)
            let skipsCol = result[3].cast(to: Int64.self)
            for index in 0..<result.rowCount {
                let i = DBInt(index)
                let artistID = artistIDs[i]
                let name = names[i] ?? artistID.map { "Artist \($0)" } ?? ""
                items.append(ListeningRankItem(
                    artistKey: artistID.map(String.init),
                    songKey: nil,
                    title: name,
                    artist: nil,
                    milliseconds: nil,
                    plays: playsCol[i],
                    skips: skipsCol[i],
                    recordingID: nil,
                    trackID: nil,
                    artistID: artistID
                ))
            }
        }
        return items
    }
}