import DuckDB
import Foundation

extension ListeningDatabase {
    private struct ScopedMonthTotals {
        var plays: Int64 = 0
        var skips: Int64 = 0
        var milliseconds: Int64 = 0
    }

    private struct ScopedSongAccumulator {
        let artistKey: String
        let songKey: String
        var title: String
        var artist: String?
        var months: [String: ScopedMonthTotals] = [:]
    }

    private static func cleanScopedText(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func scopedArtistPredicate(_ artist: HomeSelection.Artist) -> (sql: String, binds: [String?]) {
        switch artist {
        case .none:
            return ("", [])
        case .named(let name):
            return (" AND artist_key = ?", [canonicalArtistKey(name)])
        case .unknown:
            return (" AND (artist_key IS NULL OR trim(artist_key) = '')", [])
        }
    }

    private static func scopedQuery(for selection: HomeSelection) -> ListeningQuery {
        ListeningQuery(
            startDate: selection.startDate,
            endDate: selection.endDate,
            artist: selection.artist.key
        )
    }

    /// Full DuckDB-scoped song list for a resolved Overview selection.
    /// Plays come from `daily_song_plays`; listening-time ordering uses the
    /// distinct `(artist_key, song_key)` rows in `activity_duration`.
    static func scopedSongs(at url: URL, selection: HomeSelection) throws -> [SongRecord] {
        try withReadOnlySession(at: url) { session in
            let query = scopedQuery(for: selection)
            let activityCoverage = session.coverage.activityCoverage(for: query)
            let dailyCoverage = session.coverage.dailyTracksCoverage(for: query)
            let predicate = scopedArtistPredicate(selection.artist)
            let usesPlays = selection.measure == .plays

            if usesPlays && dailyCoverage == .none { return [] }
            if !usesPlays && activityCoverage == .none { return [] }

            func loadActivityRows(into accumulators: inout [String: ScopedSongAccumulator], onlyExisting: Bool) throws {
                let sql = """
                    SELECT substr(local_date, 1, 7) AS month,
                           COALESCE(artist_key, '') AS artist_key,
                           MAX(artist_name) AS artist_name,
                           song_key,
                           MAX(song_title) AS song_title,
                           CAST(SUM(duration_ms) AS BIGINT) AS milliseconds
                    FROM activity_duration
                    WHERE local_date >= ? AND local_date <= ?
                      AND song_key IS NOT NULL AND trim(song_key) <> ''
                      \(predicate.sql)
                    GROUP BY 1, 2, 4
                    """
                let result = try statement(
                    session.connection,
                    sql,
                    [selection.startDate, selection.endDate] + predicate.binds
                )
                let months = result[0].cast(to: String.self)
                let artistKeys = result[1].cast(to: String.self)
                let artistNames = result[2].cast(to: String.self)
                let songKeys = result[3].cast(to: String.self)
                let songTitles = result[4].cast(to: String.self)
                let durations = result[5].cast(to: Int64.self)
                for index in 0..<result.rowCount {
                    let i = DBInt(index)
                    guard let month = months[i], let songKey = songKeys[i], let ms = durations[i] else { continue }
                    let artistKey = artistKeys[i] ?? ""
                    let key = artistKey + "\u{1f}" + songKey
                    if onlyExisting && accumulators[key] == nil { continue }
                    var acc = accumulators[key] ?? ScopedSongAccumulator(
                        artistKey: artistKey,
                        songKey: songKey,
                        title: cleanScopedText(songTitles[i]) ?? songKey,
                        artist: cleanScopedText(artistNames[i]),
                        months: [:]
                    )
                    if acc.title.isEmpty, let title = cleanScopedText(songTitles[i]) { acc.title = title }
                    if acc.artist == nil, let artist = cleanScopedText(artistNames[i]) { acc.artist = artist }
                    var totals = acc.months[month] ?? ScopedMonthTotals()
                    totals.milliseconds = SafeMath.saturatingAdd(totals.milliseconds, ms)
                    acc.months[month] = totals
                    accumulators[key] = acc
                }
            }

            func loadPlayRows(into accumulators: inout [String: ScopedSongAccumulator], onlyExisting: Bool) throws {
                let sql = """
                    SELECT substr(local_date, 1, 7) AS month,
                           COALESCE(artist_key, '') AS artist_key,
                           MAX(artist_name) AS artist_name,
                           song_key,
                           MAX(song_title) AS song_title,
                           CAST(SUM(plays) AS BIGINT) AS plays,
                           CAST(SUM(skips) AS BIGINT) AS skips
                    FROM daily_song_plays
                    WHERE local_date >= ? AND local_date <= ?
                      \(predicate.sql)
                    GROUP BY 1, 2, 4
                    """
                let result = try statement(
                    session.connection,
                    sql,
                    [selection.startDate, selection.endDate] + predicate.binds
                )
                let months = result[0].cast(to: String.self)
                let artistKeys = result[1].cast(to: String.self)
                let artistNames = result[2].cast(to: String.self)
                let songKeys = result[3].cast(to: String.self)
                let songTitles = result[4].cast(to: String.self)
                let plays = result[5].cast(to: Int64.self)
                let skips = result[6].cast(to: Int64.self)
                for index in 0..<result.rowCount {
                    let i = DBInt(index)
                    guard let month = months[i], let songKey = songKeys[i] else { continue }
                    let artistKey = artistKeys[i] ?? ""
                    let key = artistKey + "\u{1f}" + songKey
                    if onlyExisting && accumulators[key] == nil { continue }
                    var acc = accumulators[key] ?? ScopedSongAccumulator(
                        artistKey: artistKey,
                        songKey: songKey,
                        title: cleanScopedText(songTitles[i]) ?? songKey,
                        artist: cleanScopedText(artistNames[i]),
                        months: [:]
                    )
                    if acc.title.isEmpty, let title = cleanScopedText(songTitles[i]) { acc.title = title }
                    if acc.artist == nil, let artist = cleanScopedText(artistNames[i]) { acc.artist = artist }
                    var totals = acc.months[month] ?? ScopedMonthTotals()
                    totals.plays = SafeMath.saturatingAdd(totals.plays, plays[i] ?? 0)
                    totals.skips = SafeMath.saturatingAdd(totals.skips, skips[i] ?? 0)
                    acc.months[month] = totals
                    accumulators[key] = acc
                }
            }

            var accumulators: [String: ScopedSongAccumulator] = [:]
            if usesPlays {
                if dailyCoverage != .none {
                    try loadPlayRows(into: &accumulators, onlyExisting: false)
                }
                if activityCoverage != .none {
                    try loadActivityRows(into: &accumulators, onlyExisting: true)
                }
            } else {
                if activityCoverage != .none {
                    try loadActivityRows(into: &accumulators, onlyExisting: false)
                }
                if dailyCoverage != .none {
                    try loadPlayRows(into: &accumulators, onlyExisting: true)
                }
            }

            let records: [SongRecord] = accumulators.values.compactMap { acc in
                let months = acc.months.keys.sorted().map { month in
                    let totals = acc.months[month] ?? ScopedMonthTotals()
                    return SongMonth(
                        month: month,
                        plays: Int(clamping: totals.plays),
                        skips: Int(clamping: totals.skips),
                        milliseconds: totals.milliseconds
                    )
                }
                guard !months.isEmpty else { return nil }
                return SongRecord(
                    id: "scoped:" + acc.artistKey + "\u{1f}" + acc.songKey,
                    title: acc.title,
                    artist: acc.artist,
                    months: months
                )
            }
            return records.sorted { lhs, rhs in
                if usesPlays {
                    if lhs.totalPlays != rhs.totalPlays { return lhs.totalPlays > rhs.totalPlays }
                    if lhs.totalMilliseconds != rhs.totalMilliseconds {
                        return lhs.totalMilliseconds > rhs.totalMilliseconds
                    }
                } else {
                    if lhs.totalMilliseconds != rhs.totalMilliseconds {
                        return lhs.totalMilliseconds > rhs.totalMilliseconds
                    }
                    if lhs.totalPlays != rhs.totalPlays { return lhs.totalPlays > rhs.totalPlays }
                }
                if lhs.title != rhs.title { return lhs.title < rhs.title }
                let la = lhs.displayArtist ?? "", ra = rhs.displayArtist ?? ""
                if la != ra { return la < ra }
                return lhs.id < rhs.id
            }
        }
    }

    /// Full DuckDB-scoped artist list ordered by the requested measure.
    static func scopedArtists(at url: URL, selection: HomeSelection) throws -> [MusicArtistBrowseEntry] {
        if selection.artist.isUnknown { return [] }
        return try withReadOnlySession(at: url) { session in
            let query = scopedQuery(for: selection)
            let activityCoverage = session.coverage.activityCoverage(for: query)
            let dailyCoverage = session.coverage.dailyTracksCoverage(for: query)
            let predicate = scopedArtistPredicate(selection.artist)
            let usesPlays = selection.measure == .plays

            if usesPlays && dailyCoverage == .none { return [] }
            if !usesPlays && activityCoverage == .none { return [] }

            struct ArtistAccumulator {
                var name: String
                var milliseconds: Int64?
                var plays: Int64?
            }
            var accumulators: [String: ArtistAccumulator] = [:]

            func loadActivity() throws {
                let sql = """
                    SELECT artist_key,
                           MAX(artist_name) AS artist_name,
                           CAST(SUM(duration_ms) AS BIGINT) AS milliseconds
                    FROM activity_duration
                    WHERE local_date >= ? AND local_date <= ?
                      AND artist_key IS NOT NULL AND trim(artist_key) <> ''
                      \(predicate.sql)
                    GROUP BY artist_key
                    """
                let result = try statement(
                    session.connection,
                    sql,
                    [selection.startDate, selection.endDate] + predicate.binds
                )
                let keys = result[0].cast(to: String.self)
                let names = result[1].cast(to: String.self)
                let totals = result[2].cast(to: Int64.self)
                for index in 0..<result.rowCount {
                    let i = DBInt(index)
                    guard let key = keys[i], !key.isEmpty, let ms = totals[i] else { continue }
                    let name = cleanScopedText(names[i]) ?? key
                    var acc = accumulators[key] ?? ArtistAccumulator(name: name, milliseconds: nil, plays: nil)
                    if acc.name.isEmpty { acc.name = name }
                    acc.milliseconds = SafeMath.saturatingAdd(acc.milliseconds ?? 0, ms)
                    accumulators[key] = acc
                }
            }

            func loadPlays(onlyExisting: Bool) throws {
                let sql = """
                    SELECT artist_key,
                           MAX(artist_name) AS artist_name,
                           CAST(SUM(plays) AS BIGINT) AS plays
                    FROM daily_song_plays
                    WHERE local_date >= ? AND local_date <= ?
                      AND artist_key IS NOT NULL AND trim(artist_key) <> ''
                      \(predicate.sql)
                    GROUP BY artist_key
                    """
                let result = try statement(
                    session.connection,
                    sql,
                    [selection.startDate, selection.endDate] + predicate.binds
                )
                let keys = result[0].cast(to: String.self)
                let names = result[1].cast(to: String.self)
                let plays = result[2].cast(to: Int64.self)
                for index in 0..<result.rowCount {
                    let i = DBInt(index)
                    guard let key = keys[i], !key.isEmpty, let count = plays[i] else { continue }
                    if onlyExisting && accumulators[key] == nil { continue }
                    let name = cleanScopedText(names[i]) ?? key
                    var acc = accumulators[key] ?? ArtistAccumulator(name: name, milliseconds: nil, plays: nil)
                    if acc.name.isEmpty { acc.name = name }
                    acc.plays = SafeMath.saturatingAdd(acc.plays ?? 0, count)
                    accumulators[key] = acc
                }
            }

            if usesPlays {
                try loadPlays(onlyExisting: false)
                if activityCoverage != .none {
                    // Enrich existing play rows with listening time for sorting/display.
                    let existing = Set(accumulators.keys)
                    try loadActivity()
                    for key in accumulators.keys where !existing.contains(key) {
                        accumulators.removeValue(forKey: key)
                    }
                }
            } else {
                try loadActivity()
                if dailyCoverage != .none { try loadPlays(onlyExisting: true) }
            }

            let entries = accumulators.values.map { acc in
                MusicArtistBrowseEntry(
                    name: acc.name,
                    creditedMilliseconds: acc.milliseconds,
                    playCount: acc.plays.map { Int(clamping: $0) }
                )
            }
            return entries.sorted { lhs, rhs in
                if usesPlays {
                    let lp = lhs.playCount ?? Int.min, rp = rhs.playCount ?? Int.min
                    if lp != rp { return lp > rp }
                    let lm = lhs.creditedMilliseconds ?? Int64.min, rm = rhs.creditedMilliseconds ?? Int64.min
                    if lm != rm { return lm > rm }
                } else {
                    let lm = lhs.creditedMilliseconds ?? Int64.min, rm = rhs.creditedMilliseconds ?? Int64.min
                    if lm != rm { return lm > rm }
                    let lp = lhs.playCount ?? Int.min, rp = rhs.playCount ?? Int.min
                    if lp != rp { return lp > rp }
                }
                if lhs.name != rhs.name { return lhs.name < rhs.name }
                return lhs.name < rhs.name
            }
        }
    }
}
