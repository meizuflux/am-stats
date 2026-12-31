import DuckDB
import Foundation

extension ListeningDatabase {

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

    static func dayRangeSummaries(
        at url: URL,
        startISO: String,
        endISO: String
    ) throws -> [ListeningDaySummary] {
        let bounds = try validatedDayBounds(startISO: startISO, endISO: endISO)
        return try withValidatedDatabase(at: url) { connection, coverage in
            let activityTotals = try loadActivityDayTotals(
                connection: connection,
                startISO: startISO,
                endISO: endISO
            )
            let playTotals = try loadPlayDayTotals(
                connection: connection,
                startISO: startISO,
                endISO: endISO
            )
            let topTracks = try loadDailyTopTracks(
                connection: connection,
                startISO: startISO,
                endISO: endISO,
                coverage: coverage
            )
            let topArtists = try loadDailyTopArtists(
                connection: connection,
                startISO: startISO,
                endISO: endISO,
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
            let activityCoverage = coverage.activityCoverage(for: query)
            let dailyCoverage = coverage.dailyTracksCoverage(for: query)

            var totalMilliseconds: Int64?
            var distinctArtists: Int?
            var distinctSongs: Int?
            if activityCoverage != .none {
                let sql = """
                    SELECT
                        CAST(SUM(a.duration_ms) AS BIGINT),
                        CAST(COUNT(DISTINCT CASE
                            WHEN a.recording_id IS NOT NULL THEN 'recording:' || CAST(a.recording_id AS VARCHAR)
                            WHEN a.track_id IS NOT NULL THEN 'track:' || CAST(a.track_id AS VARCHAR)
                        END) AS BIGINT)
                    FROM v_activity a
                    WHERE a.local_day = CAST(? AS DATE)
                    """
                let result = try statement(connection, sql, [normalized])
                if result.rowCount > 0, let sum = result[0].cast(to: Int64.self)[0] {
                    totalMilliseconds = sum
                    distinctSongs = Int(result[1].cast(to: Int64.self)[0] ?? 0)
                    let artistSQL = """
                        SELECT CAST(COUNT(DISTINCT fa.artist_id) AS BIGINT)
                        FROM v_activity a
                        JOIN v_fact_artists fa ON fa.row_id = a.event_id
                        WHERE a.local_day = CAST(? AS DATE)
                        """
                    let artistRes = try statement(connection, artistSQL, [normalized])
                    distinctArtists = artistRes.rowCount > 0
                        ? Int(artistRes[0].cast(to: Int64.self)[0] ?? 0)
                        : 0
                }
            }

            var plays: Int64?
            var skips: Int64?
            if dailyCoverage != .none {
                let sql = """
                    SELECT
                        CAST(SUM(plays) AS BIGINT),
                        CAST(SUM(skips) AS BIGINT)
                    FROM v_counts
                    WHERE source_day = CAST(? AS DATE)
                    """
                let result = try statement(connection, sql, [normalized])
                if result.rowCount > 0 {
                    plays = result[0].cast(to: Int64.self)[0]
                    skips = result[1].cast(to: Int64.self)[0]
                }
            }

            let tracks = try loadTopSongs(
                connection: connection,
                query: query,
                artistScope: .all,
                activityCoverage: activityCoverage,
                dailyCoverage: dailyCoverage
            )
            let artists = try loadTopArtists(
                connection: connection,
                query: query,
                artistScope: .all,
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
        let plays: Int64?
        let skips: Int64?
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
            let result = try body(connection, handle.coverage.applyingSubscriptionScope())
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
            let activityDays = try loadActivityDayTotals(
                connection: connection,
                startISO: firstISO,
                endISO: lastISO
            )
            let playDays = try loadPlayDayTotals(
                connection: connection,
                startISO: firstISO,
                endISO: lastISO
            )

            var summaries: [ListeningMonthSummary] = []
            summaries.reserveCapacity(years.count * 12)
            for year in years {
                for month in 1...12 {
                    let dayCount = daysInMonth(year: year, month: month)
                    let monthStartISO = CivilDate(year: year, month: month, day: 1).isoString
                    let monthEndISO = CivilDate(year: year, month: month, day: dayCount).isoString
                    let monthQuery = ListeningQuery(startDate: monthStartISO, endDate: monthEndISO)
                    let activityCoverage = coverage.activityCoverage(for: monthQuery)
                    let dailyCoverage = coverage.dailyTracksCoverage(for: monthQuery)

                    var coveredDays = 0
                    var totalMilliseconds: Int64 = 0
                    var hasActivity = false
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
                            if let dayActivity = activityDays[iso] {
                                hasActivity = true
                                let milliseconds = dayActivity.milliseconds
                                totalMilliseconds = SafeMath.saturatingAdd(totalMilliseconds, milliseconds)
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
                    }

                    var plays: Int64?
                    var skips: Int64?
                    if dailyCoverage != .none {
                        var playTotal: Int64 = 0
                        var hasPlay = false
                        var skipTotal: Int64 = 0
                        var hasSkip = false
                        for day in 1...dayCount {
                            let iso = CivilDate(year: year, month: month, day: day).isoString
                            guard covered(
                                iso,
                                start: coverage.dailyTracksStartDate,
                                end: coverage.dailyTracksThroughDate
                            ), let dayPlays = playDays[iso] else { continue }
                            if let p = dayPlays.plays {
                                hasPlay = true
                                playTotal = SafeMath.saturatingAdd(playTotal, p)
                            }
                            if let s = dayPlays.skips {
                                hasSkip = true
                                skipTotal = SafeMath.saturatingAdd(skipTotal, s)
                            }
                        }
                        plays = hasPlay ? playTotal : nil
                        skips = hasSkip ? skipTotal : nil
                    }

                    summaries.append(
                        ListeningMonthSummary(
                            year: year,
                            month: month,
                            monthKey: String(format: "%04d-%02d", year, month),
                            dayCount: dayCount,
                            coveredDayCount: coveredDays,
                            activeDays: activeDays,
                            totalMilliseconds: hasActivity ? totalMilliseconds : nil,
                            plays: plays,
                            skips: skips,
                            peakDayISO: hasActivity ? peakDayISO : nil,
                            peakMilliseconds: hasActivity ? peakMilliseconds : 0,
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
        startISO: String,
        endISO: String
    ) throws -> [String: DayActivityTotal] {
        let sql = """
            WITH day_totals AS (
                SELECT
                    a.local_day,
                    CAST(SUM(a.duration_ms) AS BIGINT) AS total_ms,
                    CAST(COUNT(DISTINCT CASE
                        WHEN a.recording_id IS NOT NULL THEN 'recording:' || CAST(a.recording_id AS VARCHAR)
                        WHEN a.track_id IS NOT NULL THEN 'track:' || CAST(a.track_id AS VARCHAR)
                    END) AS BIGINT) AS song_count
                FROM v_activity a
                WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                GROUP BY a.local_day
            ),
            day_artists AS (
                SELECT
                    a.local_day,
                    CAST(COUNT(DISTINCT fa.artist_id) AS BIGINT) AS artist_count
                FROM v_activity a
                JOIN v_fact_artists fa ON fa.row_id = a.event_id
                WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                GROUP BY a.local_day
            )
            SELECT
                CAST(t.local_day AS VARCHAR),
                t.total_ms,
                COALESCE(ar.artist_count, CAST(0 AS BIGINT)),
                t.song_count
            FROM day_totals t
            LEFT JOIN day_artists ar ON ar.local_day = t.local_day
            """
        let result = try statement(connection, sql, [startISO, endISO, startISO, endISO])
        let dates = result[0].cast(to: String.self)
        let totals = result[1].cast(to: Int64.self)
        let artists = result[2].cast(to: Int64.self)
        let songs = result[3].cast(to: Int64.self)
        var output: [String: DayActivityTotal] = [:]
        for index in 0..<result.rowCount {
            let i = DBInt(index)
            guard let date = dates[i], let total = totals[i] else { continue }
            output[date] = DayActivityTotal(
                milliseconds: total,
                distinctArtists: Int(artists[i] ?? 0),
                distinctSongs: Int(songs[i] ?? 0)
            )
        }
        return output
    }

    private static func loadPlayDayTotals(
        connection: Connection,
        startISO: String,
        endISO: String
    ) throws -> [String: DayPlayTotal] {
        let sql = """
            SELECT
                CAST(day AS VARCHAR),
                CAST(plays AS BIGINT),
                CAST(skips AS BIGINT)
            FROM v_home_daily_counts
            WHERE day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
              AND (plays IS NOT NULL OR skips IS NOT NULL)
            """
        let result = try statement(connection, sql, [startISO, endISO])
        let dates = result[0].cast(to: String.self)
        let plays = result[1].cast(to: Int64.self)
        let skips = result[2].cast(to: Int64.self)
        var output: [String: DayPlayTotal] = [:]
        for index in 0..<result.rowCount {
            let i = DBInt(index)
            guard let date = dates[i] else { continue }
            output[date] = DayPlayTotal(plays: plays[i], skips: skips[i])
        }
        return output
    }

    private static func loadDailyTopTracks(
        connection: Connection,
        startISO: String,
        endISO: String,
        coverage: ListeningDatabaseCoverage
    ) throws -> [String: ListeningRankItem] {
        var playTop: [String: ListeningRankItem] = [:]
        let playSQL = """
            WITH ranked AS (
                SELECT CAST(d.source_day AS VARCHAR) AS day_iso,
                       d.recording_id,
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
                GROUP BY 1, 2, 3
            )
            SELECT day_iso, recording_id, standalone_track_id, artist_id, title, artist, plays, skips
            FROM ranked
            QUALIFY row_number() OVER (PARTITION BY day_iso ORDER BY plays DESC, title ASC, artist ASC) = 1
            """
        let playsResult = try statement(connection, playSQL, [startISO, endISO])
        let pDates = playsResult[0].cast(to: String.self)
        let pRecIDs = playsResult[1].cast(to: Int64.self)
        let pTrackIDs = playsResult[2].cast(to: Int64.self)
        let pArtistIDs = playsResult[3].cast(to: Int64.self)
        let pTitles = playsResult[4].cast(to: String.self)
        let pArtists = playsResult[5].cast(to: String.self)
        let pPlays = playsResult[6].cast(to: Int64.self)
        let pSkips = playsResult[7].cast(to: Int64.self)
        for index in 0..<playsResult.rowCount {
            let i = DBInt(index)
            guard let date = pDates[i] else { continue }
            let query = ListeningQuery(startDate: date, endDate: date)
            guard coverage.dailyTracksCoverage(for: query) != .none else { continue }
            let recID = pRecIDs[i]
            let trackID = pTrackIDs[i]
            let artistID = pArtistIDs[i]
            let songKey = canonicalSongKey(recordingID: recID, trackID: trackID)
            let artist = pArtists[i]
            playTop[date] = ListeningRankItem(
                artistKey: artistID.map(String.init) ?? artist.map(canonicalArtistKey),
                songKey: songKey,
                title: pTitles[i] ?? songKey ?? "",
                artist: artist,
                milliseconds: nil,
                plays: pPlays[i],
                skips: pSkips[i],
                recordingID: recID,
                trackID: trackID,
                artistID: artistID
            )
        }

        var activityTop: [String: ListeningRankItem] = [:]
        let activitySQL = """
            WITH ranked AS (
                SELECT CAST(a.local_day AS VARCHAR) AS day_iso,
                       a.recording_id,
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
                GROUP BY 1, 2, 3
            )
            SELECT day_iso, recording_id, standalone_track_id, artist_id, title, artist, ms
            FROM ranked
            QUALIFY row_number() OVER (PARTITION BY day_iso ORDER BY ms DESC, title ASC, artist ASC) = 1
            """
        let actResult = try statement(connection, activitySQL, [startISO, endISO])
        let aDates = actResult[0].cast(to: String.self)
        let aRecIDs = actResult[1].cast(to: Int64.self)
        let aTrackIDs = actResult[2].cast(to: Int64.self)
        let aArtistIDs = actResult[3].cast(to: Int64.self)
        let aTitles = actResult[4].cast(to: String.self)
        let aArtists = actResult[5].cast(to: String.self)
        let aMillis = actResult[6].cast(to: Int64.self)
        for index in 0..<actResult.rowCount {
            let i = DBInt(index)
            guard let date = aDates[i],
                  playTop[date] == nil else { continue }
            let query = ListeningQuery(startDate: date, endDate: date)
            guard coverage.activityCoverage(for: query) != .none else { continue }
            let recID = aRecIDs[i]
            let trackID = aTrackIDs[i]
            let artistID = aArtistIDs[i]
            let songKey = canonicalSongKey(recordingID: recID, trackID: trackID)
            let artist = aArtists[i]
            activityTop[date] = ListeningRankItem(
                artistKey: artistID.map(String.init) ?? artist.map(canonicalArtistKey),
                songKey: songKey,
                title: aTitles[i] ?? songKey ?? "",
                artist: artist,
                milliseconds: aMillis[i],
                plays: nil,
                skips: nil,
                recordingID: recID,
                trackID: trackID,
                artistID: artistID
            )
        }
        return playTop.merging(activityTop) { first, _ in first }
    }

    private static func loadDailyTopArtists(
        connection: Connection,
        startISO: String,
        endISO: String,
        coverage: ListeningDatabaseCoverage
    ) throws -> [String: ListeningRankItem] {
        var activityTop: [String: ListeningRankItem] = [:]
        let activitySQL = """
            WITH ranked AS (
                SELECT CAST(a.local_day AS VARCHAR) AS day_iso,
                       fa.artist_id,
                       MAX(ar.name) AS artist_name,
                       CAST(SUM(a.duration_ms) AS BIGINT) AS ms
                FROM v_activity a
                JOIN v_fact_artists fa ON fa.row_id = a.event_id
                LEFT JOIN artists ar ON ar.artist_id = fa.artist_id
                WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                GROUP BY 1, 2
            )
            SELECT day_iso, artist_id, artist_name, ms
            FROM ranked
            QUALIFY row_number() OVER (PARTITION BY day_iso ORDER BY ms DESC, artist_name ASC) = 1
            """
        let actResult = try statement(connection, activitySQL, [startISO, endISO])
        let aaDates = actResult[0].cast(to: String.self)
        let aaArtistIDs = actResult[1].cast(to: Int64.self)
        let aaNames = actResult[2].cast(to: String.self)
        let aaMillis = actResult[3].cast(to: Int64.self)
        for index in 0..<actResult.rowCount {
            let i = DBInt(index)
            guard let date = aaDates[i] else { continue }
            let query = ListeningQuery(startDate: date, endDate: date)
            guard coverage.activityCoverage(for: query) != .none else { continue }
            let artistID = aaArtistIDs[i]
            let name = aaNames[i] ?? artistID.map { "Artist \($0)" } ?? ""
            activityTop[date] = ListeningRankItem(
                artistKey: artistID.map(String.init),
                songKey: nil,
                title: name,
                artist: nil,
                milliseconds: aaMillis[i],
                plays: nil,
                skips: nil,
                recordingID: nil,
                trackID: nil,
                artistID: artistID
            )
        }

        var playTop: [String: ListeningRankItem] = [:]
        let playSQL = """
            WITH ranked AS (
                SELECT CAST(d.source_day AS VARCHAR) AS day_iso,
                       fa.artist_id,
                       MAX(ar.name) AS artist_name,
                       CAST(SUM(d.plays) AS BIGINT) AS plays,
                       CAST(SUM(d.skips) AS BIGINT) AS skips
                FROM v_counts d
                JOIN v_fact_artists fa ON fa.row_id = d.count_id
                LEFT JOIN artists ar ON ar.artist_id = fa.artist_id
                WHERE d.source_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                  AND d.plays IS NOT NULL
                GROUP BY 1, 2
            )
            SELECT day_iso, artist_id, artist_name, plays, skips
            FROM ranked
            QUALIFY row_number() OVER (PARTITION BY day_iso ORDER BY plays DESC, artist_name ASC) = 1
            """
        let playsResult = try statement(connection, playSQL, [startISO, endISO])
        let paDates = playsResult[0].cast(to: String.self)
        let paArtistIDs = playsResult[1].cast(to: Int64.self)
        let paNames = playsResult[2].cast(to: String.self)
        let paPlays = playsResult[3].cast(to: Int64.self)
        let paSkips = playsResult[4].cast(to: Int64.self)
        for index in 0..<playsResult.rowCount {
            let i = DBInt(index)
            guard let date = paDates[i],
                  activityTop[date] == nil else { continue }
            let query = ListeningQuery(startDate: date, endDate: date)
            guard coverage.dailyTracksCoverage(for: query) != .none else { continue }
            let artistID = paArtistIDs[i]
            let name = paNames[i] ?? artistID.map { "Artist \($0)" } ?? ""
            playTop[date] = ListeningRankItem(
                artistKey: artistID.map(String.init),
                songKey: nil,
                title: name,
                artist: nil,
                milliseconds: nil,
                plays: paPlays[i],
                skips: paSkips[i],
                recordingID: nil,
                trackID: nil,
                artistID: artistID
            )
        }
        return activityTop.merging(playTop) { first, _ in first }
    }
}