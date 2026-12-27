import DuckDB
import Foundation

extension ListeningDatabase {
    // MARK: - Calendar journal queries

    /// Inclusive calendar-month summaries for every month in `yearRange`.
    /// Missing months are still returned with `.none` coverage and nil totals.
    static func monthSummaries(
        at url: URL,
        yearRange: ClosedRange<Int>
    ) throws -> [ListeningMonthSummary] {
        let years = try validatedYearRange(yearRange)
        return try buildMonthSummaries(at: url, years: years)
    }

    static func monthSummaries(
        at url: URL,
        yearRange: Range<Int>
    ) throws -> [ListeningMonthSummary] {
        guard !yearRange.isEmpty else { return [] }
        return try monthSummaries(at: url, yearRange: yearRange.lowerBound...(yearRange.upperBound - 1))
    }

    static func monthSummaries(
        yearRange: ClosedRange<Int>,
        at url: URL
    ) throws -> [ListeningMonthSummary] {
        try monthSummaries(at: url, yearRange: yearRange)
    }

    static func monthSummaries(
        yearRange: Range<Int>,
        at url: URL
    ) throws -> [ListeningMonthSummary] {
        try monthSummaries(at: url, yearRange: yearRange)
    }

    /// Inclusive per-day summaries for the scrolling journal. Every day in
    /// `[startISO, endISO]` is returned; uncovered days keep nil metrics.
    static func dayRangeSummaries(
        at url: URL,
        startISO: String,
        endISO: String
    ) throws -> [ListeningDaySummary] {
        let bounds = try validatedDayBounds(startISO: startISO, endISO: endISO)
        return try withValidatedDatabase(at: url) { connection, coverage in
            let filter = QueryFilter(
                sql: "local_date >= ? AND local_date <= ?",
                binds: [startISO, endISO]
            )
            let activityTotals = try loadActivityDayTotals(
                connection: connection,
                filter: filter
            )
            let playTotals = try loadPlayDayTotals(
                connection: connection,
                filter: filter
            )
            let topTracks = try loadDailyTopTracks(
                connection: connection,
                filter: filter,
                coverage: coverage
            )
            let topArtists = try loadDailyTopArtists(
                connection: connection,
                filter: filter,
                coverage: coverage
            )

            var summaries: [ListeningDaySummary] = []
            summaries.reserveCapacity(bounds.end - bounds.start + 1)
            for dayNumber in bounds.start...bounds.end {
                let iso = CivilDate.fromDayNumber(dayNumber).isoString
                let query = ListeningQuery(startDate: iso, endDate: iso)
                let activityCoverage = coverage.activityCoverage(for: query)
                let dailyCoverage = coverage.dailyTracksCoverage(for: query)
                let activity = activityCoverage == .none ? nil : activityTotals[iso]
                let plays = dailyCoverage == .none ? nil : playTotals[iso]
                summaries.append(
                    ListeningDaySummary(
                        iso: iso,
                        milliseconds: activity?.milliseconds,
                        plays: plays?.plays,
                        skips: plays?.skips,
                        distinctArtists: activity?.distinctArtists,
                        distinctSongs: activity?.distinctSongs,
                        topTrack: topTracks[iso],
                        topArtist: topArtists[iso],
                        activityCoverage: activityCoverage,
                        dailyTracksCoverage: dailyCoverage
                    )
                )
            }
            return summaries
        }
    }

    static func dayRangeSummaries(
        startISO: String,
        endISO: String,
        at url: URL
    ) throws -> [ListeningDaySummary] {
        try dayRangeSummaries(at: url, startISO: startISO, endISO: endISO)
    }

    /// Top tracks/artists plus exact counters for one day. `plays`/`skips` and
    /// ranked play fields stay nil unless Daily Tracks covers that day.
    static func dayDetail(
        at url: URL,
        iso: String
    ) throws -> ListeningDayDetail {
        guard let civil = CivilDate.parseISO(iso), CivilDate.isSupported(civil) else {
            throw ListeningDatabaseError.invalidRange
        }
        let normalized = civil.isoString
        return try withValidatedDatabase(at: url) { connection, coverage in
            let query = ListeningQuery(startDate: normalized, endDate: normalized)
            let queryFilter = filter(for: query)
            let activityCoverage = coverage.activityCoverage(for: query)
            let dailyCoverage = coverage.dailyTracksCoverage(for: query)

            var totalMilliseconds: Int64?
            var distinctArtists: Int?
            var distinctSongs: Int?
            if activityCoverage != .none {
                let sql = """
                    SELECT
                        CAST(COALESCE(SUM(duration_ms), 0) AS BIGINT),
                        CAST(COUNT(DISTINCT artist_key) AS BIGINT),
                        CAST(COUNT(DISTINCT CASE WHEN song_key IS NOT NULL
                            THEN COALESCE(artist_key, '') || CHR(31) || song_key END) AS BIGINT)
                    FROM activity_duration
                    WHERE \(queryFilter.sql)
                    """
                let result = try statement(connection, sql, queryFilter.binds)
                if result.rowCount > 0 {
                    totalMilliseconds = result[0].cast(to: Int64.self)[0] ?? 0
                    distinctArtists = Int(result[1].cast(to: Int64.self)[0] ?? 0)
                    distinctSongs = Int(result[2].cast(to: Int64.self)[0] ?? 0)
                } else {
                    totalMilliseconds = 0
                    distinctArtists = 0
                    distinctSongs = 0
                }
            }

            var plays: Int64?
            var skips: Int64?
            if dailyCoverage != .none {
                let sql = """
                    SELECT
                        CAST(COALESCE(SUM(plays), 0) AS BIGINT),
                        CAST(COALESCE(SUM(skips), 0) AS BIGINT)
                    FROM daily_song_plays
                    WHERE \(queryFilter.sql)
                    """
                let result = try statement(connection, sql, queryFilter.binds)
                if result.rowCount > 0 {
                    plays = result[0].cast(to: Int64.self)[0] ?? 0
                    skips = result[1].cast(to: Int64.self)[0] ?? 0
                } else {
                    plays = 0
                    skips = 0
                }
            }

            let tracks = try loadTopSongs(
                connection: connection,
                filter: queryFilter,
                activityCoverage: activityCoverage,
                dailyCoverage: dailyCoverage
            )
            let artists = try loadTopArtists(
                connection: connection,
                filter: queryFilter,
                activityCoverage: activityCoverage,
                dailyCoverage: dailyCoverage
            )
            return ListeningDayDetail(
                iso: normalized,
                totalMilliseconds: totalMilliseconds,
                plays: plays,
                skips: skips,
                distinctArtists: distinctArtists,
                distinctSongs: distinctSongs,
                topTracks: tracks,
                topArtists: artists,
                activityCoverage: activityCoverage,
                dailyTracksCoverage: dailyCoverage
            )
        }
    }

    static func dayDetail(
        iso: String,
        at url: URL
    ) throws -> ListeningDayDetail {
        try dayDetail(at: url, iso: iso)
    }

    private struct DayActivityTotal {
        let milliseconds: Int64
        let distinctArtists: Int
        let distinctSongs: Int
    }

    private struct DayPlayTotal {
        let plays: Int64
        let skips: Int64
    }

    private static func validatedDayBounds(
        startISO: String,
        endISO: String
    ) throws -> (start: Int, end: Int) {
        guard let start = CivilDate.parseISO(startISO),
              let end = CivilDate.parseISO(endISO),
              CivilDate.isSupported(start),
              CivilDate.isSupported(end),
              start.dayNumber <= end.dayNumber,
              end.dayNumber - start.dayNumber < CivilDate.maximumSupportedSpanDays else {
            throw ListeningDatabaseError.invalidRange
        }
        return (start.dayNumber, end.dayNumber)
    }

    private static func validatedYearRange(_ range: ClosedRange<Int>) throws -> [Int] {
        guard range.lowerBound <= range.upperBound,
              CivilDate.supportedYears.contains(range.lowerBound),
              CivilDate.supportedYears.contains(range.upperBound) else {
            throw ListeningDatabaseError.invalidRange
        }
        let start = CivilDate(year: range.lowerBound, month: 1, day: 1)
        let end = CivilDate(year: range.upperBound, month: 12, day: 31)
        guard end.dayNumber - start.dayNumber < CivilDate.maximumSupportedSpanDays else {
            throw ListeningDatabaseError.invalidRange
        }
        return Array(range)
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        let nextYear = month == 12 ? year + 1 : year
        let nextMonth = month == 12 ? 1 : month + 1
        return CivilDate(year: nextYear, month: nextMonth, day: 1).dayNumber
            - CivilDate(year: year, month: month, day: 1).dayNumber
    }

    private static func withValidatedDatabase<T>(
        at url: URL,
        _ body: (Connection, ListeningDatabaseCoverage) throws -> T
    ) throws -> T {
        do {
            let handle = try ReadOnlyDatabaseHandleCache.shared.acquire(for: url)
            let connection = try handle.database.connect()
            let result = try body(connection, handle.coverage)
            withExtendedLifetime(connection) {}
            return result
        } catch let error as ListeningDatabaseError {
            throw error
        } catch {
            throw ListeningDatabaseError.invalidDatabase
        }
    }

    private static func buildMonthSummaries(
        at url: URL,
        years: [Int]
    ) throws -> [ListeningMonthSummary] {
        guard let firstYear = years.first, let lastYear = years.last else { return [] }
        let firstISO = CivilDate(year: firstYear, month: 1, day: 1).isoString
        let lastISO = CivilDate(year: lastYear, month: 12, day: 31).isoString
        return try withValidatedDatabase(at: url) { connection, coverage in
            let filter = QueryFilter(
                sql: "local_date >= ? AND local_date <= ?",
                binds: [firstISO, lastISO]
            )
            let activityDays = try loadActivityDayTotals(
                connection: connection,
                filter: filter
            )
            let playDays = try loadPlayDayTotals(
                connection: connection,
                filter: filter
            )

            var summaries: [ListeningMonthSummary] = []
            summaries.reserveCapacity(years.count * 12)
            for year in years {
                for month in 1...12 {
                    let dayCount = daysInMonth(year: year, month: month)
                    let firstISO = CivilDate(year: year, month: month, day: 1).isoString
                    let lastISO = CivilDate(year: year, month: month, day: dayCount).isoString
                    let monthQuery = ListeningQuery(startDate: firstISO, endDate: lastISO)
                    let activityCoverage = coverage.activityCoverage(for: monthQuery)
                    let dailyCoverage = coverage.dailyTracksCoverage(for: monthQuery)

                    var coveredDays = 0
                    var totalMilliseconds: Int64 = 0
                    var activeDays = 0
                    var peakDayISO: String?
                    var peakMilliseconds: Int64 = 0
                    if activityCoverage != .none {
                        for day in 1...dayCount {
                            let iso = CivilDate(year: year, month: month, day: day).isoString
                            guard covered(
                                iso,
                                start: coverage.activityStartDate,
                                end: coverage.activityEndDate
                            ) else { continue }
                            coveredDays += 1
                            let milliseconds = activityDays[iso]?.milliseconds ?? 0
                            totalMilliseconds += milliseconds
                            if milliseconds > 0 {
                                activeDays += 1
                                let isLaterTie = milliseconds == peakMilliseconds
                                    && (peakDayISO.map { iso > $0 } ?? true)
                                if milliseconds > peakMilliseconds || isLaterTie {
                                    peakMilliseconds = milliseconds
                                    peakDayISO = iso
                                }
                            }
                        }
                    }

                    var plays: Int64?
                    var skips: Int64?
                    if dailyCoverage != .none {
                        var playTotal: Int64 = 0
                        var skipTotal: Int64 = 0
                        for day in 1...dayCount {
                            let iso = CivilDate(year: year, month: month, day: day).isoString
                            guard covered(
                                iso,
                                start: coverage.dailyTracksStartDate,
                                end: coverage.dailyTracksThroughDate
                            ), let dayPlays = playDays[iso] else { continue }
                            playTotal += dayPlays.plays
                            skipTotal += dayPlays.skips
                        }
                        plays = playTotal
                        skips = skipTotal
                    }

                    summaries.append(
                        ListeningMonthSummary(
                            year: year,
                            month: month,
                            monthKey: String(format: "%04d-%02d", year, month),
                            dayCount: dayCount,
                            coveredDayCount: coveredDays,
                            activeDays: activeDays,
                            totalMilliseconds: activityCoverage == .none ? nil : totalMilliseconds,
                            plays: plays,
                            skips: skips,
                            peakDayISO: activityCoverage == .none ? nil : peakDayISO,
                            peakMilliseconds: activityCoverage == .none ? 0 : peakMilliseconds,
                            activityCoverage: activityCoverage,
                            dailyTracksCoverage: dailyCoverage
                        )
                    )
                }
            }
            return summaries
        }
    }

    private static func loadActivityDayTotals(
        connection: Connection,
        filter: QueryFilter
    ) throws -> [String: DayActivityTotal] {
        let sql = """
            SELECT
                local_date,
                CAST(SUM(duration_ms) AS BIGINT),
                CAST(COUNT(DISTINCT artist_key) AS BIGINT),
                CAST(COUNT(DISTINCT CASE WHEN song_key IS NOT NULL
                    THEN COALESCE(artist_key, '') || CHR(31) || song_key END) AS BIGINT)
            FROM activity_duration
            WHERE \(filter.sql)
            GROUP BY local_date
            """
        let result = try statement(connection, sql, filter.binds)
        let dates = result[0].cast(to: String.self)
        let totals = result[1].cast(to: Int64.self)
        let artists = result[2].cast(to: Int64.self)
        let songs = result[3].cast(to: Int64.self)
        var output: [String: DayActivityTotal] = [:]
        for (index, total) in totals.enumerated() {
            guard let date = dates[DBInt(index)], let total else { continue }
            output[date] = DayActivityTotal(
                milliseconds: total,
                distinctArtists: Int(artists[DBInt(index)] ?? 0),
                distinctSongs: Int(songs[DBInt(index)] ?? 0)
            )
        }
        return output
    }

    private static func loadPlayDayTotals(
        connection: Connection,
        filter: QueryFilter
    ) throws -> [String: DayPlayTotal] {
        let sql = """
            SELECT
                local_date,
                CAST(SUM(plays) AS BIGINT),
                CAST(SUM(skips) AS BIGINT)
            FROM daily_song_plays
            WHERE \(filter.sql)
            GROUP BY local_date
            """
        let result = try statement(connection, sql, filter.binds)
        let dates = result[0].cast(to: String.self)
        let plays = result[1].cast(to: Int64.self)
        let skips = result[2].cast(to: Int64.self)
        var output: [String: DayPlayTotal] = [:]
        for (index, dayPlays) in plays.enumerated() {
            guard let date = dates[DBInt(index)], let dayPlays else { continue }
            output[date] = DayPlayTotal(
                plays: dayPlays,
                skips: skips[DBInt(index)] ?? 0
            )
        }
        return output
    }

    private struct DaySongKey: Hashable {
        let date: String
        let artistKey: String?
        let songKey: String?
    }

    private struct DayArtistKey: Hashable {
        let date: String
        let artistKey: String?
    }

    private struct RawRankAggregate {
        var artistKey: String?
        var artistName: String?
        var songKey: String?
        var songTitle: String?
        var milliseconds: Int64 = 0
        var plays: Int64 = 0
        var skips: Int64 = 0
    }

    private static func loadDailyTopTracks(
        connection: Connection,
        filter: QueryFilter,
        coverage: ListeningDatabaseCoverage
    ) throws -> [String: ListeningRankItem] {
        var aggregates: [DaySongKey: RawRankAggregate] = [:]
        let activitySQL = """
            SELECT local_date, artist_key, song_key,
                   MAX(artist_name), MAX(song_title),
                   CAST(SUM(duration_ms) AS BIGINT)
            FROM activity_duration
            WHERE \(filter.sql) AND song_key IS NOT NULL
            GROUP BY local_date, artist_key, song_key
            """
        let activity = try statement(connection, activitySQL, filter.binds)
        let activityDates = activity[0].cast(to: String.self)
        let activityArtists = activity[1].cast(to: String.self)
        let activitySongs = activity[2].cast(to: String.self)
        let activityArtistNames = activity[3].cast(to: String.self)
        let activitySongTitles = activity[4].cast(to: String.self)
        let activityTotals = activity[5].cast(to: Int64.self)
        for (index, total) in activityTotals.enumerated() {
            guard let date = activityDates[DBInt(index)],
                  let total else { continue }
            let key = DaySongKey(
                date: date,
                artistKey: activityArtists[DBInt(index)],
                songKey: activitySongs[DBInt(index)]
            )
            var aggregate = aggregates[key] ?? RawRankAggregate()
            aggregate.artistKey = key.artistKey
            aggregate.songKey = key.songKey
            if let name = activityArtistNames[DBInt(index)] { aggregate.artistName = name }
            let title = activitySongTitles[DBInt(index)]
            if let title { aggregate.songTitle = title }
            aggregate.milliseconds += total
            aggregates[key] = aggregate
        }

        let playSQL = """
            SELECT local_date, artist_key, song_key,
                   MAX(artist_name), MAX(song_title),
                   CAST(SUM(plays) AS BIGINT),
                   CAST(SUM(skips) AS BIGINT)
            FROM daily_song_plays
            WHERE \(filter.sql)
            GROUP BY local_date, artist_key, song_key
            """
        let plays = try statement(connection, playSQL, filter.binds)
        let playDates = plays[0].cast(to: String.self)
        let playArtists = plays[1].cast(to: String.self)
        let playSongs = plays[2].cast(to: String.self)
        let playArtistNames = plays[3].cast(to: String.self)
        let playSongTitles = plays[4].cast(to: String.self)
        let playTotals = plays[5].cast(to: Int64.self)
        let skipTotals = plays[6].cast(to: Int64.self)
        for (index, total) in playTotals.enumerated() {
            guard let date = playDates[DBInt(index)], let total else { continue }
            let key = DaySongKey(
                date: date,
                artistKey: playArtists[DBInt(index)],
                songKey: playSongs[DBInt(index)]
            )
            var aggregate = aggregates[key] ?? RawRankAggregate()
            aggregate.artistKey = key.artistKey
            aggregate.songKey = key.songKey
            if let name = playArtistNames[DBInt(index)] { aggregate.artistName = name }
            if let title = playSongTitles[DBInt(index)] { aggregate.songTitle = title }
            aggregate.plays += total
            aggregate.skips += skipTotals[DBInt(index)] ?? 0
            aggregates[key] = aggregate
        }

        var grouped: [String: [ListeningRankItem]] = [:]
        for (key, aggregate) in aggregates {
            let query = ListeningQuery(startDate: key.date, endDate: key.date)
            let activityCoverage = coverage.activityCoverage(for: query)
            let dailyCoverage = coverage.dailyTracksCoverage(for: query)
            guard activityCoverage != .none || dailyCoverage != .none else { continue }
            let item = ListeningRankItem(
                artistKey: aggregate.artistKey,
                songKey: aggregate.songKey,
                title: aggregate.songTitle ?? aggregate.songKey ?? "",
                artist: aggregate.artistName,
                milliseconds: activityCoverage == .none ? nil : aggregate.milliseconds,
                plays: dailyCoverage == .none ? nil : aggregate.plays,
                skips: dailyCoverage == .none ? nil : aggregate.skips
            )
            grouped[key.date, default: []].append(item)
        }
        return grouped.mapValues { orderedSongRanks($0).first }
            .compactMapValues { $0 }
    }

    private static func loadDailyTopArtists(
        connection: Connection,
        filter: QueryFilter,
        coverage: ListeningDatabaseCoverage
    ) throws -> [String: ListeningRankItem] {
        var aggregates: [DayArtistKey: RawRankAggregate] = [:]
        let activitySQL = """
            SELECT local_date, artist_key, MAX(artist_name),
                   CAST(SUM(duration_ms) AS BIGINT)
            FROM activity_duration
            WHERE \(filter.sql) AND artist_key IS NOT NULL
            GROUP BY local_date, artist_key
            """
        let activity = try statement(connection, activitySQL, filter.binds)
        let activityDates = activity[0].cast(to: String.self)
        let activityArtists = activity[1].cast(to: String.self)
        let activityNames = activity[2].cast(to: String.self)
        let activityTotals = activity[3].cast(to: Int64.self)
        for (index, total) in activityTotals.enumerated() {
            guard let date = activityDates[DBInt(index)], let total else { continue }
            let key = DayArtistKey(date: date, artistKey: activityArtists[DBInt(index)])
            var aggregate = aggregates[key] ?? RawRankAggregate()
            aggregate.artistKey = key.artistKey
            if let name = activityNames[DBInt(index)] { aggregate.artistName = name }
            aggregate.milliseconds += total
            aggregates[key] = aggregate
        }

        let playSQL = """
            SELECT local_date, artist_key, MAX(artist_name),
                   CAST(SUM(plays) AS BIGINT),
                   CAST(SUM(skips) AS BIGINT)
            FROM daily_song_plays
            WHERE \(filter.sql) AND artist_key IS NOT NULL
            GROUP BY local_date, artist_key
            """
        let plays = try statement(connection, playSQL, filter.binds)
        let playDates = plays[0].cast(to: String.self)
        let playArtists = plays[1].cast(to: String.self)
        let playNames = plays[2].cast(to: String.self)
        let playTotals = plays[3].cast(to: Int64.self)
        let skipTotals = plays[4].cast(to: Int64.self)
        for (index, total) in playTotals.enumerated() {
            guard let date = playDates[DBInt(index)], let total else { continue }
            let key = DayArtistKey(date: date, artistKey: playArtists[DBInt(index)])
            var aggregate = aggregates[key] ?? RawRankAggregate()
            aggregate.artistKey = key.artistKey
            if let name = playNames[DBInt(index)] { aggregate.artistName = name }
            aggregate.plays += total
            aggregate.skips += skipTotals[DBInt(index)] ?? 0
            aggregates[key] = aggregate
        }

        var grouped: [String: [ListeningRankItem]] = [:]
        for (key, aggregate) in aggregates {
            let query = ListeningQuery(startDate: key.date, endDate: key.date)
            let activityCoverage = coverage.activityCoverage(for: query)
            let dailyCoverage = coverage.dailyTracksCoverage(for: query)
            guard activityCoverage != .none || dailyCoverage != .none else { continue }
            let item = ListeningRankItem(
                artistKey: aggregate.artistKey,
                songKey: nil,
                title: aggregate.artistName ?? aggregate.artistKey ?? "",
                artist: nil,
                milliseconds: activityCoverage == .none ? nil : aggregate.milliseconds,
                plays: dailyCoverage == .none ? nil : aggregate.plays,
                skips: dailyCoverage == .none ? nil : aggregate.skips
            )
            grouped[key.date, default: []].append(item)
        }
        return grouped.mapValues { orderedArtistRanks($0).first }
            .compactMapValues { $0 }
    }
}
