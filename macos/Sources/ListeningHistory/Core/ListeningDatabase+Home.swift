import DuckDB
import Foundation

extension ListeningDatabase {
    private struct ActivityAggregates {
        var duration: Int64 = 0
        var distinctArtists = 0
        var distinctSongs = 0
        var daily: [String: Int64] = [:]
        var heatmap: ListeningHeatmap = .empty(coverage: .none)
    }

    private struct PlayAggregates {
        var plays: Int64 = 0
        var daily: [String: Int64] = [:]
    }

    /// Returns the precomputed Home rollup `period_key` (`"all"`, `"YYYY"`, or
    /// `"YYYY-MM"`) when the query is unfiltered and matches a supported window.
    /// Artist filters and arbitrary rolling/custom/YTD ranges return nil and
    /// fall back to live SQL aggregation.
    static func rollupPeriodKey(
        for query: ListeningQuery,
        coverage: ListeningDatabaseCoverage
    ) -> String? {
        guard (query.artist == nil || query.artist!.isEmpty),
              (query.artistKey == nil || query.artistKey!.isEmpty),
              let start = CivilDate.parseISO(query.startDate),
              let end = CivilDate.parseISO(query.endDate) else { return nil }

        var spanStarts: [String] = []
        var spanEnds: [String] = []
        if let s = coverage.activityStartDate, let e = coverage.activityEndDate, s <= e {
            spanStarts.append(s)
            spanEnds.append(e)
        }
        if coverage.dailyTracksAvailable,
           let s = coverage.dailyTracksStartDate, let e = coverage.dailyTracksThroughDate, s <= e {
            spanStarts.append(s)
            spanEnds.append(e)
        }
        guard let unionStart = spanStarts.min(), let unionEnd = spanEnds.max(),
              let unionStartDate = CivilDate.parseISO(unionStart),
              let unionEndDate = CivilDate.parseISO(unionEnd) else { return nil }

        if query.startDate <= unionStart && query.endDate >= unionEnd {
            return "all"
        }

        if start.year == end.year {
            let year = start.year
            let yearStart = String(format: "%04d-01-01", year)
            let yearEnd = String(format: "%04d-12-31", year)
            let startsAtBound = query.startDate == yearStart
                || (year == unionStartDate.year && query.startDate <= unionStart)
            let endsAtBound = query.endDate == yearEnd
                || (year == unionEndDate.year && query.endDate >= unionEnd)
            if startsAtBound && endsAtBound {
                return String(format: "%04d", year)
            }

            if start.month == end.month {
                let month = start.month
                let monthStart = String(format: "%04d-%02d-01", year, month)
                let nextYear = month == 12 ? year + 1 : year
                let nextMonth = month == 12 ? 1 : month + 1
                let monthDays = CivilDate(year: nextYear, month: nextMonth, day: 1).dayNumber
                    - CivilDate(year: year, month: month, day: 1).dayNumber
                let monthEnd = String(format: "%04d-%02d-%02d", year, month, monthDays)
                let startsAtMonthBound = query.startDate == monthStart
                    || (year == unionStartDate.year && month == unionStartDate.month
                        && query.startDate <= unionStart)
                let endsAtMonthBound = query.endDate == monthEnd
                    || (year == unionEndDate.year && month == unionEndDate.month
                        && query.endDate >= unionEnd)
                if startsAtMonthBound && endsAtMonthBound {
                    return String(format: "%04d-%02d", year, month)
                }
            }
        }
        return nil
    }

    private static func summarizeFromRollups(
        connection: Connection,
        query: ListeningQuery,
        periodKey: String,
        coverage: ListeningDatabaseCoverage,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage
    ) -> ListeningSummary? {
        do {
            let summaryResult = try statement(connection, """
                SELECT CAST(duration_ms AS BIGINT),
                       CAST(plays AS BIGINT),
                       CAST(distinct_artists AS BIGINT),
                       CAST(distinct_songs AS BIGINT)
                FROM home_summary
                WHERE period_key = ?
                """, [periodKey])

            var duration: Int64?
            var plays: Int64?
            var distinctArtists: Int?
            var distinctSongs: Int?
            if summaryResult.rowCount == 1 {
                let rowDuration = summaryResult[0].cast(to: Int64.self)[0]
                let rowPlays = summaryResult[1].cast(to: Int64.self)[0]
                let rowArtists = summaryResult[2].cast(to: Int64.self)[0]
                let rowSongs = summaryResult[3].cast(to: Int64.self)[0]
                guard (activityCoverage == .none) == (rowDuration == nil),
                      (activityCoverage == .none) == (rowArtists == nil),
                      (activityCoverage == .none) == (rowSongs == nil),
                      (dailyCoverage == .none) == (rowPlays == nil) else {
                    return nil
                }
                duration = rowDuration
                plays = rowPlays
                distinctArtists = rowArtists.map { Int($0) }
                distinctSongs = rowSongs.map { Int($0) }
            } else if summaryResult.rowCount == 0,
                      activityCoverage == .none && dailyCoverage == .none {
                duration = nil
                plays = nil
                distinctArtists = nil
                distinctSongs = nil
            } else {
                return nil
            }

            var activityByDate: [String: Int64] = [:]
            var playsByDate: [String: Int64] = [:]
            if activityCoverage != .none || dailyCoverage != .none {
                let dailyResult = try statement(connection, """
                    SELECT local_date, CAST(duration_ms AS BIGINT), CAST(plays AS BIGINT)
                    FROM home_daily
                    WHERE local_date >= ? AND local_date <= ?
                    """, [query.startDate, query.endDate])
                let dates = dailyResult[0].cast(to: String.self)
                let durations = dailyResult[1].cast(to: Int64.self)
                let dailyPlays = dailyResult[2].cast(to: Int64.self)
                for index in 0..<dailyResult.rowCount {
                    let i = DBInt(index)
                    guard let date = dates[i] else { continue }
                    if let value = durations[i] { activityByDate[date] = value }
                    if let value = dailyPlays[i] { playsByDate[date] = value }
                }
            }

            var heatmap = ListeningHeatmap.empty(coverage: .none)
            if activityCoverage != .none,
               let start = coverage.activityStartDate, let end = coverage.activityEndDate {
                let lower = max(query.startDate, start)
                let upper = min(query.endDate, end)
                if lower <= upper {
                    let hourlyResult = try statement(connection, """
                        SELECT local_date, CAST(local_hour AS BIGINT), CAST(duration_ms AS BIGINT)
                        FROM home_hourly
                        WHERE local_date >= ? AND local_date <= ?
                        """, [lower, upper])
                    let dates = hourlyResult[0].cast(to: String.self)
                    let hours = hourlyResult[1].cast(to: Int64.self)
                    let durations = hourlyResult[2].cast(to: Int64.self)
                    var grid = Array(repeating: Array<Int64>(repeating: 0, count: 24), count: 7)
                    for index in 0..<hourlyResult.rowCount {
                        let i = DBInt(index)
                        guard let date = dates[i], let hour = hours[i],
                              (0..<24).contains(hour), let total = durations[i],
                              let day = CivilDate.parseISO(date) else { continue }
                        let weekday = ((day.dayNumber + 3) % 7 + 7) % 7
                        grid[weekday][Int(hour)] = SafeMath.saturatingAdd(
                            grid[weekday][Int(hour)], total)
                    }
                    heatmap = ListeningHeatmap(
                        values: grid.map { $0.map { Optional($0) } },
                        coverage: activityCoverage
                    )
                }
            }

            let songResult = try statement(connection, """
                SELECT artist_key, artist_name, song_key, song_title,
                       CAST(plays AS BIGINT), CAST(skips AS BIGINT), CAST(duration_ms AS BIGINT)
                FROM home_top_songs
                WHERE period_key = ?
                ORDER BY rank ASC
                LIMIT 5
                """, [periodKey])
            var songs: [ListeningRankItem] = []
            songs.reserveCapacity(Int(songResult.rowCount))
            let sArtistKeys = songResult[0].cast(to: String.self)
            let sArtistNames = songResult[1].cast(to: String.self)
            let sSongKeys = songResult[2].cast(to: String.self)
            let sSongTitles = songResult[3].cast(to: String.self)
            let sPlays = songResult[4].cast(to: Int64.self)
            let sSkips = songResult[5].cast(to: Int64.self)
            let sDurations = songResult[6].cast(to: Int64.self)
            for index in 0..<songResult.rowCount {
                let i = DBInt(index)
                let songKey = sSongKeys[i]
                let title = sSongTitles[i] ?? songKey ?? ""
                songs.append(ListeningRankItem(
                    artistKey: sArtistKeys[i],
                    songKey: songKey,
                    title: title,
                    artist: sArtistNames[i],
                    milliseconds: sDurations[i],
                    plays: sPlays[i],
                    skips: sSkips[i]
                ))
            }

            let artistResult = try statement(connection, """
                SELECT artist_key, artist_name,
                       CAST(duration_ms AS BIGINT), CAST(plays AS BIGINT), CAST(skips AS BIGINT)
                FROM home_top_artists
                WHERE period_key = ?
                ORDER BY rank ASC
                LIMIT 5
                """, [periodKey])
            var artists: [ListeningRankItem] = []
            artists.reserveCapacity(Int(artistResult.rowCount))
            let aArtistKeys = artistResult[0].cast(to: String.self)
            let aArtistNames = artistResult[1].cast(to: String.self)
            let aDurations = artistResult[2].cast(to: Int64.self)
            let aPlays = artistResult[3].cast(to: Int64.self)
            let aSkips = artistResult[4].cast(to: Int64.self)
            for index in 0..<artistResult.rowCount {
                let i = DBInt(index)
                let key = aArtistKeys[i]
                let title = aArtistNames[i] ?? key ?? ""
                artists.append(ListeningRankItem(
                    artistKey: key,
                    songKey: nil,
                    title: title,
                    artist: nil,
                    milliseconds: aDurations[i],
                    plays: aPlays[i],
                    skips: aSkips[i]
                ))
            }

            let dailyActivity = buildDailyActivity(
                query: query,
                coverage: coverage,
                activityCoverage: activityCoverage,
                dailyCoverage: dailyCoverage,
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
        } catch {
            return nil
        }
    }

    static func summarize(
        connection: Connection,
        query: ListeningQuery,
        metadata: [String: String],
        coverage: ListeningDatabaseCoverage
    ) throws -> ListeningSummary {
        let activityCoverage = coverage.activityCoverage(for: query)
        let dailyCoverage = coverage.dailyTracksCoverage(for: query)
        if metadata["home_rollup_version"] == "1",
           let periodKey = rollupPeriodKey(for: query, coverage: coverage),
           let rolledUp = summarizeFromRollups(
               connection: connection,
               query: query,
               periodKey: periodKey,
               coverage: coverage,
               activityCoverage: activityCoverage,
               dailyCoverage: dailyCoverage
           ) {
            return rolledUp
        }
        let queryFilter = filter(for: query)
        var duration: Int64?
        var plays: Int64?
        var distinctArtists: Int?
        var distinctSongs: Int?
        var activityByDate: [String: Int64] = [:]
        var playsByDate: [String: Int64] = [:]
        var songAccumulators: [RankKey: RankAccumulator] = [:]
        var artistAccumulators: [String: RankAccumulator] = [:]
        var heatmap = ListeningHeatmap.empty(coverage: .none)

        if activityCoverage != .none {
            let aggregates = try loadActivityAggregates(
                connection: connection,
                query: query,
                filter: queryFilter,
                coverage: coverage,
                activityCoverage: activityCoverage,
                dailyCoverage: dailyCoverage,
                songAccumulators: &songAccumulators,
                artistAccumulators: &artistAccumulators
            )
            duration = aggregates.duration
            distinctArtists = aggregates.distinctArtists
            distinctSongs = aggregates.distinctSongs
            activityByDate = aggregates.daily
            heatmap = aggregates.heatmap
        }
        if dailyCoverage != .none {
            let aggregates = try loadPlayAggregates(
                connection: connection,
                filter: queryFilter,
                activityCoverage: activityCoverage,
                dailyCoverage: dailyCoverage,
                songAccumulators: &songAccumulators,
                artistAccumulators: &artistAccumulators
            )
            plays = aggregates.plays
            playsByDate = aggregates.daily
        }

        let songs = Array(songRankItems(songAccumulators).prefix(5))
        let artists = Array(artistRankItems(artistAccumulators).prefix(5))
        let dailyActivity = buildDailyActivity(
            query: query,
            coverage: coverage,
            activityCoverage: activityCoverage,
            dailyCoverage: dailyCoverage,
            activityByDate: activityByDate,
            playsByDate: playsByDate
        )

        _ = metadata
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

    /// One grouping-sets scan returns daily totals, heatmap buckets, top song
    /// and artist aggregates, and the grand scalar totals/distinct counts.
    private static func loadActivityAggregates(
        connection: Connection,
        query: ListeningQuery,
        filter: QueryFilter,
        coverage: ListeningDatabaseCoverage,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage,
        songAccumulators: inout [RankKey: RankAccumulator],
        artistAccumulators: inout [String: RankAccumulator]
    ) throws -> ActivityAggregates {
        let sql = """
            SELECT
                local_date,
                CAST(local_hour AS BIGINT),
                artist_key,
                song_key,
                MAX(artist_name),
                MAX(song_title),
                CAST(SUM(duration_ms) AS BIGINT),
                CAST(COUNT(DISTINCT artist_key) AS BIGINT),
                CAST(COUNT(DISTINCT CASE WHEN song_key IS NOT NULL
                    THEN COALESCE(artist_key, '') || CHR(31) || song_key END) AS BIGINT),
                CAST(GROUPING(local_date) AS BIGINT),
                CAST(GROUPING(local_hour) AS BIGINT),
                CAST(GROUPING(artist_key) AS BIGINT),
                CAST(GROUPING(song_key) AS BIGINT)
            FROM activity_duration
            WHERE \(filter.sql)
            GROUP BY GROUPING SETS (
                (local_date, local_hour),
                (local_date),
                (artist_key, song_key),
                (artist_key),
                ()
            )
            """
        let result = try statement(connection, sql, filter.binds)
        let dates = result[0].cast(to: String.self)
        let hours = result[1].cast(to: Int64.self)
        let artistKeys = result[2].cast(to: String.self)
        let songKeys = result[3].cast(to: String.self)
        let artistNames = result[4].cast(to: String.self)
        let songTitles = result[5].cast(to: String.self)
        let totals = result[6].cast(to: Int64.self)
        let distinctArtistCounts = result[7].cast(to: Int64.self)
        let distinctSongCounts = result[8].cast(to: Int64.self)
        let groupDate = result[9].cast(to: Int64.self)
        let groupHour = result[10].cast(to: Int64.self)
        let groupArtist = result[11].cast(to: Int64.self)
        let groupSong = result[12].cast(to: Int64.self)

        var output = ActivityAggregates()
        var heatmapGrid = Array(repeating: Array<Int64>(repeating: 0, count: 24), count: 7)
        var heatmapBounds: ClosedRange<String>?
        if let start = coverage.activityStartDate, let end = coverage.activityEndDate {
            let lower = max(query.startDate, start)
            let upper = min(query.endDate, end)
            if lower <= upper { heatmapBounds = lower...upper }
        }

        for index in 0..<result.rowCount {
            let i = DBInt(index)
            guard let gd = groupDate[i], let gh = groupHour[i],
                  let ga = groupArtist[i], let gs = groupSong[i] else { continue }
            let total = totals[i]
            if gd == 0 && gh == 0 && ga == 1 && gs == 1 {
                guard let bounds = heatmapBounds, let date = dates[i],
                      let hour = hours[i], (0..<24).contains(hour),
                      date >= bounds.lowerBound, date <= bounds.upperBound,
                      let day = CivilDate.parseISO(date), let total else { continue }
                let weekday = ((day.dayNumber + 3) % 7 + 7) % 7
                heatmapGrid[weekday][Int(hour)] = SafeMath.saturatingAdd(
                    heatmapGrid[weekday][Int(hour)], total)
            } else if gd == 0 && gh == 1 && ga == 1 && gs == 1 {
                if let date = dates[i], let total { output.daily[date] = total }
            } else if gd == 1 && gh == 1 && ga == 1 && gs == 1 {
                output.duration = total ?? 0
                output.distinctArtists = Int(distinctArtistCounts[i] ?? 0)
                output.distinctSongs = Int(distinctSongCounts[i] ?? 0)
            } else if gd == 1 && gh == 1 && ga == 0 && gs == 0 {
                if let songKey = songKeys[i] {
                    mergeSongRank(
                        into: &songAccumulators,
                        artistKey: artistKeys[i],
                        artistName: artistNames[i],
                        songKey: songKey,
                        songTitle: songTitles[i],
                        milliseconds: total,
                        plays: nil,
                        skips: nil,
                        activityCoverage: activityCoverage,
                        dailyCoverage: dailyCoverage
                    )
                }
            } else if gd == 1 && gh == 1 && ga == 0 && gs == 1 {
                if let artistKey = artistKeys[i] {
                    mergeArtistRank(
                        into: &artistAccumulators,
                        artistKey: artistKey,
                        artistName: artistNames[i],
                        milliseconds: total,
                        plays: nil,
                        skips: nil,
                        activityCoverage: activityCoverage,
                        dailyCoverage: dailyCoverage
                    )
                }
            }
        }
        if let _ = heatmapBounds {
            output.heatmap = ListeningHeatmap(
                values: heatmapGrid.map { $0.map { Optional($0) } },
                coverage: activityCoverage
            )
        }
        return output
    }

    /// One grouping-sets scan returns daily play totals, top song/artist play
    /// aggregates, and the grand play total for Daily Tracks.
    private static func loadPlayAggregates(
        connection: Connection,
        filter: QueryFilter,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage,
        songAccumulators: inout [RankKey: RankAccumulator],
        artistAccumulators: inout [String: RankAccumulator]
    ) throws -> PlayAggregates {
        let sql = """
            SELECT
                local_date,
                artist_key,
                song_key,
                MAX(artist_name),
                MAX(song_title),
                CAST(SUM(plays) AS BIGINT),
                CAST(SUM(skips) AS BIGINT),
                CAST(GROUPING(local_date) AS BIGINT),
                CAST(GROUPING(artist_key) AS BIGINT),
                CAST(GROUPING(song_key) AS BIGINT)
            FROM daily_song_plays
            WHERE \(filter.sql)
            GROUP BY GROUPING SETS (
                (local_date),
                (artist_key, song_key),
                (artist_key),
                ()
            )
            """
        let result = try statement(connection, sql, filter.binds)
        let dates = result[0].cast(to: String.self)
        let artistKeys = result[1].cast(to: String.self)
        let songKeys = result[2].cast(to: String.self)
        let artistNames = result[3].cast(to: String.self)
        let songTitles = result[4].cast(to: String.self)
        let totals = result[5].cast(to: Int64.self)
        let skipTotals = result[6].cast(to: Int64.self)
        let groupDate = result[7].cast(to: Int64.self)
        let groupArtist = result[8].cast(to: Int64.self)
        let groupSong = result[9].cast(to: Int64.self)

        var output = PlayAggregates()
        for index in 0..<result.rowCount {
            let i = DBInt(index)
            guard let gd = groupDate[i], let ga = groupArtist[i], let gs = groupSong[i] else { continue }
            if gd == 0 && ga == 1 && gs == 1 {
                if let date = dates[i], let total = totals[i] {
                    output.daily[date] = total
                }
            } else if gd == 1 && ga == 1 && gs == 1 {
                output.plays = totals[i] ?? 0
            } else if gd == 1 && ga == 0 && gs == 0 {
                mergeSongRank(
                    into: &songAccumulators,
                    artistKey: artistKeys[i],
                    artistName: artistNames[i],
                    songKey: songKeys[i],
                    songTitle: songTitles[i],
                    milliseconds: nil,
                    plays: totals[i],
                    skips: skipTotals[i],
                    activityCoverage: activityCoverage,
                    dailyCoverage: dailyCoverage
                )
            } else if gd == 1 && ga == 0 && gs == 1 {
                if let artistKey = artistKeys[i] {
                    mergeArtistRank(
                        into: &artistAccumulators,
                        artistKey: artistKey,
                        artistName: artistNames[i],
                        milliseconds: nil,
                        plays: totals[i],
                        skips: skipTotals[i],
                        activityCoverage: activityCoverage,
                        dailyCoverage: dailyCoverage
                    )
                }
            }
        }
        return output
    }

    private static func buildDailyActivity(
        query: ListeningQuery,
        coverage: ListeningDatabaseCoverage,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage,
        activityByDate: [String: Int64],
        playsByDate: [String: Int64]
    ) -> [ListeningDayActivity] {
        let startDay = CivilDate.parseISO(query.startDate)!.dayNumber
        let endDay = CivilDate.parseISO(query.endDate)!.dayNumber
        var days: [ListeningDayActivity] = []
        days.reserveCapacity(endDay - startDay + 1)
        for dayNumber in startDay...endDay {
            let iso = CivilDate.fromDayNumber(dayNumber).isoString
            let activity: Int64?
            if activityCoverage == .none ||
                !covered(iso, start: coverage.activityStartDate, end: coverage.activityEndDate) {
                activity = nil
            } else {
                activity = activityByDate[iso] ?? 0
            }
            let plays: Int64?
            if dailyCoverage == .none ||
                !covered(iso, start: coverage.dailyTracksStartDate, end: coverage.dailyTracksThroughDate) {
                plays = nil
            } else {
                plays = playsByDate[iso] ?? 0
            }
            days.append(ListeningDayActivity(date: iso, milliseconds: activity, plays: plays))
        }
        return days
    }

    private static func loadHeatmap(
        connection: Connection,
        filter: QueryFilter,
        coverage: ListeningDatabaseCoverage,
        activityCoverage: ListeningMetricCoverage
    ) throws -> ListeningHeatmap {
        guard activityCoverage != .none,
              let start = coverage.activityStartDate,
              let end = coverage.activityEndDate else {
            return .empty(coverage: .none)
        }
        var values = Array(repeating: Array<Int64>(repeating: 0, count: 24), count: 7)
        let startBound = max(filter.binds[0] ?? start, start)
        let endBound = min(filter.binds[1] ?? end, end)
        guard startBound <= endBound else { return .empty(coverage: .none) }
        var conditions = ["local_date >= ?", "local_date <= ?"]
        var heatmapBinds: [String?] = [startBound, endBound]
        let baseFilter = "local_date >= ? AND local_date <= ?"
        if filter.sql.count > baseFilter.count {
            let suffix = String(filter.sql.dropFirst(baseFilter.count))
            let joiner = " AND "
            conditions.append(String(suffix.dropFirst(joiner.count)))
            heatmapBinds.append(contentsOf: filter.binds.dropFirst(2))
        }
        let sql = """
            SELECT local_date, CAST(local_hour AS BIGINT), CAST(SUM(duration_ms) AS BIGINT)
            FROM activity_duration
            WHERE \(conditions.joined(separator: " AND "))
            GROUP BY local_date, local_hour
            """
        let result = try statement(connection, sql, heatmapBinds)
        let dates = result[0].cast(to: String.self)
        let hours = result[1].cast(to: Int64.self)
        let totals = result[2].cast(to: Int64.self)
        for ((date, hour), total) in zip(zip(dates, hours), totals) {
            guard let date, let day = CivilDate.parseISO(date),
                  let hour, (0..<24).contains(hour),
                  let total else { continue }
            let weekday = ((day.dayNumber + 3) % 7 + 7) % 7
            values[weekday][Int(hour)] += total
        }
        return ListeningHeatmap(
            values: values.map { $0.map { Optional($0) } },
            coverage: activityCoverage
        )
    }

    private struct RankKey: Hashable {
        let artistKey: String
        let songKey: String
    }

    private struct RankAccumulator {
        var artistKey: String?
        var artistName: String?
        var songKey: String?
        var songTitle: String?
        var milliseconds: Int64?
        var plays: Int64?
        var skips: Int64?
    }

    private static func mergeSongRank(
        into accumulators: inout [RankKey: RankAccumulator],
        artistKey: String?,
        artistName: String?,
        songKey: String?,
        songTitle: String?,
        milliseconds: Int64?,
        plays: Int64?,
        skips: Int64?,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage
    ) {
        guard songKey != nil || songTitle != nil else { return }
        let key = RankKey(artistKey: artistKey ?? "", songKey: songKey ?? songTitle ?? "")
        var item = accumulators[key] ?? RankAccumulator(
            artistKey: artistKey,
            artistName: artistName,
            songKey: songKey,
            songTitle: songTitle,
            milliseconds: activityCoverage == .none ? nil : 0,
            plays: dailyCoverage == .none ? nil : 0,
            skips: dailyCoverage == .none ? nil : 0
        )
        if let artistName { item.artistName = artistName }
        if let songTitle { item.songTitle = songTitle }
        if let milliseconds {
            item.milliseconds = SafeMath.saturatingAdd(item.milliseconds ?? 0, milliseconds)
        }
        if let plays {
            item.plays = SafeMath.saturatingAdd(item.plays ?? 0, plays)
        }
        if let skips {
            item.skips = SafeMath.saturatingAdd(item.skips ?? 0, skips)
        }
        accumulators[key] = item
    }

    private static func mergeArtistRank(
        into accumulators: inout [String: RankAccumulator],
        artistKey: String,
        artistName: String?,
        milliseconds: Int64?,
        plays: Int64?,
        skips: Int64?,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage
    ) {
        var item = accumulators[artistKey] ?? RankAccumulator(
            artistKey: artistKey,
            artistName: artistName,
            songKey: nil,
            songTitle: nil,
            milliseconds: activityCoverage == .none ? nil : 0,
            plays: dailyCoverage == .none ? nil : 0,
            skips: dailyCoverage == .none ? nil : 0
        )
        if let artistName { item.artistName = artistName }
        if let milliseconds {
            item.milliseconds = SafeMath.saturatingAdd(item.milliseconds ?? 0, milliseconds)
        }
        if let plays {
            item.plays = SafeMath.saturatingAdd(item.plays ?? 0, plays)
        }
        if let skips {
            item.skips = SafeMath.saturatingAdd(item.skips ?? 0, skips)
        }
        accumulators[artistKey] = item
    }

    private static func songRankItems(
        _ accumulators: [RankKey: RankAccumulator]
    ) -> [ListeningRankItem] {
        let items = accumulators.values.map { item in
            ListeningRankItem(
                artistKey: item.artistKey,
                songKey: item.songKey,
                title: item.songTitle ?? item.songKey ?? "",
                artist: item.artistName,
                milliseconds: item.milliseconds,
                plays: item.plays,
                skips: item.skips
            )
        }
        return orderedSongRanks(items)
    }

    private static func artistRankItems(
        _ accumulators: [String: RankAccumulator]
    ) -> [ListeningRankItem] {
        let items = accumulators.values.map { item in
            ListeningRankItem(
                artistKey: item.artistKey,
                songKey: nil,
                title: item.artistName ?? item.artistKey ?? "",
                artist: nil,
                milliseconds: item.milliseconds,
                plays: item.plays,
                skips: item.skips
            )
        }
        return orderedArtistRanks(items)
    }

    static func loadTopSongs(
        connection: Connection,
        filter: QueryFilter,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage
    ) throws -> [ListeningRankItem] {
        var accumulators: [RankKey: RankAccumulator] = [:]
        if activityCoverage != .none {
            let sql = """
                SELECT artist_key, song_key, MAX(artist_name), MAX(song_title),
                       CAST(SUM(duration_ms) AS BIGINT)
                FROM activity_duration
                WHERE \(filter.sql) AND song_key IS NOT NULL
                GROUP BY artist_key, song_key
                """
            let result = try statement(connection, sql, filter.binds)
            let artistKeys = result[0].cast(to: String.self)
            let songKeys = result[1].cast(to: String.self)
            let artistNames = result[2].cast(to: String.self)
            let songTitles = result[3].cast(to: String.self)
            let totals = result[4].cast(to: Int64.self)
            for (index, _) in totals.enumerated() {
                mergeSongRank(
                    into: &accumulators,
                    artistKey: artistKeys[DBInt(index)],
                    artistName: artistNames[DBInt(index)],
                    songKey: songKeys[DBInt(index)],
                    songTitle: songTitles[DBInt(index)],
                    milliseconds: totals[DBInt(index)],
                    plays: nil,
                    skips: nil,
                    activityCoverage: activityCoverage,
                    dailyCoverage: dailyCoverage
                )
            }
        }
        if dailyCoverage != .none {
            let sql = """
                SELECT artist_key, song_key, MAX(artist_name), MAX(song_title),
                       CAST(SUM(plays) AS BIGINT), CAST(SUM(skips) AS BIGINT)
                FROM daily_song_plays
                WHERE \(filter.sql)
                GROUP BY artist_key, song_key
                """
            let result = try statement(connection, sql, filter.binds)
            let artistKeys = result[0].cast(to: String.self)
            let songKeys = result[1].cast(to: String.self)
            let artistNames = result[2].cast(to: String.self)
            let songTitles = result[3].cast(to: String.self)
            let totals = result[4].cast(to: Int64.self)
            let skipTotals = result[5].cast(to: Int64.self)
            for (index, _) in totals.enumerated() {
                mergeSongRank(
                    into: &accumulators,
                    artistKey: artistKeys[DBInt(index)],
                    artistName: artistNames[DBInt(index)],
                    songKey: songKeys[DBInt(index)],
                    songTitle: songTitles[DBInt(index)],
                    milliseconds: nil,
                    plays: totals[DBInt(index)],
                    skips: skipTotals[DBInt(index)],
                    activityCoverage: activityCoverage,
                    dailyCoverage: dailyCoverage
                )
            }
        }
        return Array(songRankItems(accumulators).prefix(5))
    }

    static func loadTopArtists(
        connection: Connection,
        filter: QueryFilter,
        activityCoverage: ListeningMetricCoverage,
        dailyCoverage: ListeningMetricCoverage
    ) throws -> [ListeningRankItem] {
        var accumulators: [String: RankAccumulator] = [:]
        if activityCoverage != .none {
            let sql = """
                SELECT artist_key, MAX(artist_name), CAST(SUM(duration_ms) AS BIGINT)
                FROM activity_duration
                WHERE \(filter.sql) AND artist_key IS NOT NULL
                GROUP BY artist_key
                """
            let result = try statement(connection, sql, filter.binds)
            let keys = result[0].cast(to: String.self)
            let names = result[1].cast(to: String.self)
            let totals = result[2].cast(to: Int64.self)
            for (index, _) in totals.enumerated() {
                if let key = keys[DBInt(index)] {
                    mergeArtistRank(
                        into: &accumulators,
                        artistKey: key,
                        artistName: names[DBInt(index)],
                        milliseconds: totals[DBInt(index)],
                        plays: nil,
                        skips: nil,
                        activityCoverage: activityCoverage,
                        dailyCoverage: dailyCoverage
                    )
                }
            }
        }
        if dailyCoverage != .none {
            let sql = """
                SELECT artist_key, MAX(artist_name), CAST(SUM(plays) AS BIGINT),
                       CAST(SUM(skips) AS BIGINT)
                FROM daily_song_plays
                WHERE \(filter.sql) AND artist_key IS NOT NULL
                GROUP BY artist_key
                """
            let result = try statement(connection, sql, filter.binds)
            let keys = result[0].cast(to: String.self)
            let names = result[1].cast(to: String.self)
            let totals = result[2].cast(to: Int64.self)
            let skipTotals = result[3].cast(to: Int64.self)
            for (index, _) in totals.enumerated() {
                if let key = keys[DBInt(index)] {
                    mergeArtistRank(
                        into: &accumulators,
                        artistKey: key,
                        artistName: names[DBInt(index)],
                        milliseconds: nil,
                        plays: totals[DBInt(index)],
                        skips: skipTotals[DBInt(index)],
                        activityCoverage: activityCoverage,
                        dailyCoverage: dailyCoverage
                    )
                }
            }
        }
        return Array(artistRankItems(accumulators).prefix(5))
    }
}
