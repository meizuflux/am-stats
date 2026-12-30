import DuckDB
import Foundation

extension ListeningDatabase {
    private struct ScopedMonthTotals {
        var plays: Int64 = 0
        var skips: Int64 = 0
        var milliseconds: Int64 = 0
    }

    private struct ScopedSongAccumulator {
        let id: String
        let recordingID: Int64?
        let standaloneTrackID: Int64?
        var title: String
        var artist: String?
        var albumTitle: String?
        var recordingReason: String?
        var inferredMilliseconds: Int64 = 0
        var hasConflictingArtistEvidence: Bool = false
        var months: [String: ScopedMonthTotals] = [:]
    }

    private static func cleanScopedText(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func scopedQuery(for selection: HomeSelection) -> ListeningQuery {
        ListeningQuery(
            startDate: selection.startDate,
            endDate: selection.endDate,
            artist: selection.artist.isUnknown ? nil : selection.artist.key,
            artistIsUnknown: selection.artist.isUnknown
        )
    }

    /// Full DuckDB-scoped song list for a resolved Overview selection.
    /// Uses typed v2 `(recording_id, standalone_track_id)` identities and keeps
    /// `source_day` plays separate from `local_day` listening time.
    static func scopedSongs(at url: URL, selection: HomeSelection) throws -> [SongRecord] {
        try withReadOnlySession(at: url) { session in
            let query = scopedQuery(for: selection)
            let activityCoverage = session.coverage.activityCoverage(for: query)
            let dailyCoverage = session.coverage.dailyTracksCoverage(for: query)
            let artistScope = try resolveArtistScope(connection: session.connection, for: query)
            let usesPlays = selection.measure == .plays

            if usesPlays && dailyCoverage == .none { return [] }
            if !usesPlays && activityCoverage == .none { return [] }

            var accumulators: [String: ScopedSongAccumulator] = [:]
            if usesPlays {
                let artistSQL = artistJoinClause(
                    for: artistScope,
                    rowIDColumn: "d.count_id",
                    obsJoinAlias: artistScope == .unknown ? "o" : nil
                )
                let sql = """
                    SELECT strftime(d.source_day, '%Y-%m') AS month,
                           d.recording_id,
                           CASE WHEN d.recording_id IS NULL THEN d.track_id END AS standalone_track_id,
                           MAX(coalesce(t.title, r.title, o.title)) AS title,
                           MAX(coalesce(ar.name, o.artist)) AS artist,
                           MAX(coalesce(al.title, o.album)) AS album,
                           MAX(CASE WHEN d.recording_id IS NULL THEN t.recording_reason END) AS recording_reason,
                           CAST(SUM(d.plays) AS BIGINT) AS plays,
                           CAST(SUM(d.skips) AS BIGINT) AS skips
                    FROM v_counts d
                    LEFT JOIN observations o ON o.row_id = d.count_id
                    LEFT JOIN tracks t ON t.track_id = d.track_id
                    LEFT JOIN albums al ON al.album_id = t.album_id
                    LEFT JOIN recordings r ON r.recording_id = d.recording_id
                    LEFT JOIN artists ar ON ar.artist_id = d.artist_id
                    WHERE d.source_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                      AND (d.recording_id IS NOT NULL OR d.track_id IS NOT NULL)
                      \(artistSQL)
                    GROUP BY 1, 2, 3
                    """
                let result = try statement(session.connection, sql, [selection.startDate, selection.endDate])
                let months = result[0].cast(to: String.self)
                let recIDs = result[1].cast(to: Int64.self)
                let trackIDs = result[2].cast(to: Int64.self)
                let titles = result[3].cast(to: String.self)
                let artists = result[4].cast(to: String.self)
                let albums = result[5].cast(to: String.self)
                let reasons = result[6].cast(to: String.self)
                let plays = result[7].cast(to: Int64.self)
                let skips = result[8].cast(to: Int64.self)
                for index in 0..<result.rowCount {
                    let i = DBInt(index)
                    guard let month = months[i],
                          let songID = canonicalSongKey(recordingID: recIDs[i], trackID: trackIDs[i]) else { continue }
                    var acc = accumulators[songID] ?? ScopedSongAccumulator(
                        id: songID,
                        recordingID: recIDs[i],
                        standaloneTrackID: trackIDs[i],
                        title: cleanScopedText(titles[i]) ?? songID,
                        artist: cleanScopedText(artists[i]),
                        albumTitle: cleanScopedText(albums[i]),
                        recordingReason: cleanScopedText(reasons[i])
                    )
                    if acc.artist == nil, let artist = cleanScopedText(artists[i]) { acc.artist = artist }
                    if acc.albumTitle == nil, let album = cleanScopedText(albums[i]) { acc.albumTitle = album }
                    if acc.recordingReason == nil, let reason = cleanScopedText(reasons[i]) { acc.recordingReason = reason }
                    var totals = acc.months[month] ?? ScopedMonthTotals()
                    totals.plays = SafeMath.saturatingAdd(totals.plays, plays[i] ?? 0)
                    totals.skips = SafeMath.saturatingAdd(totals.skips, skips[i] ?? 0)
                    acc.months[month] = totals
                    accumulators[songID] = acc
                }
            } else {
                let artistSQL = artistJoinClause(
                    for: artistScope,
                    rowIDColumn: "a.event_id",
                    obsJoinAlias: artistScope == .unknown ? "o" : nil
                )
                let sql = """
                    SELECT strftime(a.local_day, '%Y-%m') AS month,
                           a.recording_id,
                           CASE WHEN a.recording_id IS NULL THEN a.track_id END AS standalone_track_id,
                           MAX(coalesce(t.title, r.title, o.title)) AS title,
                           MAX(coalesce(ar.name, a.resolved_artist, o.artist)) AS artist,
                           MAX(coalesce(al.title, o.album)) AS album,
                           MAX(CASE WHEN a.recording_id IS NULL THEN t.recording_reason END) AS recording_reason,
                           CAST(COALESCE(SUM(CASE WHEN a.match_reason = 'local_duration_inferred' THEN a.duration_ms END), 0) AS BIGINT) AS inferred_ms,
                           CAST(SUM(a.duration_ms) AS BIGINT) AS milliseconds,
                           MAX(CASE
                               WHEN a.recording_id IS NULL
                                AND t.recording_reason = 'activity_only'
                                AND EXISTS (
                                    SELECT 1
                                    FROM field_evidence fe
                                    WHERE fe.row_id = a.event_id
                                      AND fe.field_name = 'resolved_artist'
                                      AND fe.direction = 'conflicts'
                                      AND fe.selected = FALSE
                                      AND fe.rule_code IN \(ListeningDatabase.artistConflictRuleCodesSQL)
                                )
                               THEN 1 ELSE 0
                           END) AS has_artist_conflict
                    FROM v_activity a
                    LEFT JOIN observations o ON o.row_id = a.event_id
                    LEFT JOIN tracks t ON t.track_id = a.track_id
                    LEFT JOIN albums al ON al.album_id = t.album_id
                    LEFT JOIN recordings r ON r.recording_id = a.recording_id
                    LEFT JOIN artists ar ON ar.artist_id = a.artist_id
                    WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                      AND (a.recording_id IS NOT NULL OR a.track_id IS NOT NULL)
                      \(artistSQL)
                    GROUP BY 1, 2, 3
                    """
                let result = try statement(session.connection, sql, [selection.startDate, selection.endDate])
                let months = result[0].cast(to: String.self)
                let recIDs = result[1].cast(to: Int64.self)
                let trackIDs = result[2].cast(to: Int64.self)
                let titles = result[3].cast(to: String.self)
                let artists = result[4].cast(to: String.self)
                let albums = result[5].cast(to: String.self)
                let reasons = result[6].cast(to: String.self)
                let inferred = result[7].cast(to: Int64.self)
                let durations = result[8].cast(to: Int64.self)
                let artistConflicts = result[9].cast(to: Int32.self)
                for index in 0..<result.rowCount {
                    let i = DBInt(index)
                    guard let month = months[i],
                          let songID = canonicalSongKey(recordingID: recIDs[i], trackID: trackIDs[i]),
                          let ms = durations[i] else { continue }
                    var acc = accumulators[songID] ?? ScopedSongAccumulator(
                        id: songID,
                        recordingID: recIDs[i],
                        standaloneTrackID: trackIDs[i],
                        title: cleanScopedText(titles[i]) ?? songID,
                        artist: cleanScopedText(artists[i]),
                        albumTitle: cleanScopedText(albums[i]),
                        recordingReason: cleanScopedText(reasons[i])
                    )
                    if acc.artist == nil, let artist = cleanScopedText(artists[i]) { acc.artist = artist }
                    if acc.albumTitle == nil, let album = cleanScopedText(albums[i]) { acc.albumTitle = album }
                    if acc.recordingReason == nil, let reason = cleanScopedText(reasons[i]) { acc.recordingReason = reason }
                    acc.inferredMilliseconds = SafeMath.saturatingAdd(acc.inferredMilliseconds, inferred[i] ?? 0)
                    if (artistConflicts[i] ?? 0) != 0 { acc.hasConflictingArtistEvidence = true }
                    var totals = acc.months[month] ?? ScopedMonthTotals()
                    totals.milliseconds = SafeMath.saturatingAdd(totals.milliseconds, ms)
                    acc.months[month] = totals
                    accumulators[songID] = acc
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
                    id: acc.id,
                    title: acc.title,
                    artist: acc.artist,
                    months: months,
                    recordingKey: acc.recordingID.map { "recording:\($0)" },
                    albumTitle: acc.albumTitle,
                    recordingID: acc.recordingID,
                    standaloneTrackID: acc.standaloneTrackID,
                    recordingReason: acc.recordingReason,
                    inferredActivityMilliseconds: acc.inferredMilliseconds,
                    hasConflictingArtistEvidence: acc.hasConflictingArtistEvidence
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
    /// Keeps `source_day` plays and `local_day` listening time separate.
    static func scopedArtists(at url: URL, selection: HomeSelection) throws -> [MusicArtistBrowseEntry] {
        if selection.artist.isUnknown { return [] }
        return try withReadOnlySession(at: url) { session in
            let query = scopedQuery(for: selection)
            let activityCoverage = session.coverage.activityCoverage(for: query)
            let dailyCoverage = session.coverage.dailyTracksCoverage(for: query)
            let artistScope = try resolveArtistScope(connection: session.connection, for: query)
            let usesPlays = selection.measure == .plays

            if usesPlays && dailyCoverage == .none { return [] }
            if !usesPlays && activityCoverage == .none { return [] }

            let scopeClause: String
            switch artistScope {
            case .all: scopeClause = ""
            case .ids(let ids): scopeClause = " AND fa.artist_id IN (\(idListSQL(ids)))"
            case .unknown, .unmatched: return []
            }

            if usesPlays {
                let sql = """
                    SELECT fa.artist_id,
                           MAX(ar.name) AS artist_name,
                           CAST(SUM(d.plays) AS BIGINT) AS plays
                    FROM v_counts d
                    JOIN v_fact_artists fa ON fa.row_id = d.count_id
                    LEFT JOIN artists ar ON ar.artist_id = fa.artist_id
                    WHERE d.source_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                      AND d.plays IS NOT NULL
                      \(scopeClause)
                    GROUP BY fa.artist_id
                    ORDER BY plays DESC NULLS LAST, artist_name ASC
                    """
                let result = try statement(session.connection, sql, [selection.startDate, selection.endDate])
                let ids = result[0].cast(to: Int64.self)
                let names = result[1].cast(to: String.self)
                let plays = result[2].cast(to: Int64.self)
                return (0..<result.rowCount).compactMap { index in
                    let i = DBInt(index)
                    guard let count = plays[i] else { return nil }
                    let name = cleanScopedText(names[i]) ?? ids[i].map { "Artist \($0)" } ?? ""
                    guard !name.isEmpty else { return nil }
                    return MusicArtistBrowseEntry(
                        name: name,
                        creditedMilliseconds: nil,
                        playCount: Int(clamping: count)
                    )
                }
            } else {
                let sql = """
                    SELECT fa.artist_id,
                           MAX(ar.name) AS artist_name,
                           CAST(SUM(a.duration_ms) AS BIGINT) AS milliseconds
                    FROM v_activity a
                    JOIN v_fact_artists fa ON fa.row_id = a.event_id
                    LEFT JOIN artists ar ON ar.artist_id = fa.artist_id
                    WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                      \(scopeClause)
                    GROUP BY fa.artist_id
                    ORDER BY milliseconds DESC NULLS LAST, artist_name ASC
                    """
                let result = try statement(session.connection, sql, [selection.startDate, selection.endDate])
                let ids = result[0].cast(to: Int64.self)
                let names = result[1].cast(to: String.self)
                let totals = result[2].cast(to: Int64.self)
                return (0..<result.rowCount).compactMap { index in
                    let i = DBInt(index)
                    guard let ms = totals[i] else { return nil }
                    let name = cleanScopedText(names[i]) ?? ids[i].map { "Artist \($0)" } ?? ""
                    guard !name.isEmpty else { return nil }
                    return MusicArtistBrowseEntry(
                        name: name,
                        creditedMilliseconds: ms,
                        playCount: nil
                    )
                }
            }
        }
    }
}