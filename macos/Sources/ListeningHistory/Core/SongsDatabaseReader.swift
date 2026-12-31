import DuckDB
import Foundation

enum SongsDatabaseReader {
    /// Reads song catalog and monthly history from v2 DuckDB views
    /// (`v_songs_through`, `v_songs_catalog`, `v_song_months`, `v_song_activity_months`).
    /// Returns `nil` when the v2 song views are absent.
    static func read(_ database: URL) throws -> SongsArchive? {
        let db = try ListeningDatabase.readOnlyDatabase(at: database)
        let connection = try db.connect()
        // Subscription-era scope: nil when off, unavailable, or nothing is hidden.
        let scopeStart: String? = (try? ListeningDatabase.coverage(at: database))
            .flatMap { SubscriptionScope.activeFirstDay($0) }
        let activityDayFilter = scopeStart.map { "AND local_day >= CAST('\($0)' AS DATE)" } ?? ""
        let viewsResult = try connection.query("""
            SELECT table_name FROM information_schema.tables
            WHERE table_schema = 'main'
              AND table_name IN ('v_songs_through', 'v_songs_catalog', 'v_song_months', 'v_song_activity_months')
            """)
        var foundViews = Set<String>()
        let viewNames = viewsResult[0].cast(to: String.self)
        for index in 0..<viewsResult.rowCount {
            if let name = viewNames[DBInt(index)] { foundViews.insert(name) }
        }
        guard !foundViews.isEmpty else { return nil }
        guard foundViews.count == 4 else { throw ListeningDatabaseError.invalidDatabase }

        let bounds = try connection.query("""
            SELECT schema_version FROM v_coverage_bounds LIMIT 1
            """)
        guard bounds.rowCount == 1,
              bounds[0].cast(to: String.self)[0] == String(ListeningDatabase.schemaVersion) else {
            throw ListeningDatabaseError.invalidDatabase
        }

        let throughResult = try connection.query("""
            SELECT CAST(daily_through_day AS VARCHAR) FROM v_songs_through LIMIT 1
            """)
        guard throughResult.rowCount == 1 else { throw ListeningDatabaseError.invalidDatabase }
        let through = throughResult[0].cast(to: String.self)[0]
        if let through,
           !HandoffContract.throughCompatibleWithDashboard(through, inDirectoryOf: database) {
            throw ListeningDatabaseError.invalidDatabase
        }

        // Load primary duration and confirmed catalog ID per song identity.
        let catalogResult = try connection.query("""
            WITH song_durations AS (
                SELECT recording_id,
                       CASE WHEN recording_id IS NULL THEN track_id END AS standalone_track_id,
                       MIN(duration_ms) FILTER (WHERE duration_ms IS NOT NULL) AS duration_ms,
                       CASE WHEN recording_id IS NULL THEN MIN(recording_reason) END AS standalone_recording_reason
                FROM tracks
                GROUP BY 1, 2
            ),
            inferred_ms AS (
                SELECT recording_id,
                       CASE WHEN recording_id IS NULL THEN track_id END AS standalone_track_id,
                       CAST(SUM(duration_ms) AS BIGINT) AS inferred_ms
                FROM v_activity
                WHERE match_reason = 'local_duration_inferred'
                  AND (recording_id IS NOT NULL OR track_id IS NOT NULL)
                  \(activityDayFilter)
                GROUP BY 1, 2
            ),
            artist_conflicts AS (
                SELECT DISTINCT a.track_id
                FROM v_activity a
                JOIN field_evidence fe ON fe.row_id = a.event_id
                WHERE a.recording_id IS NULL
                  AND a.track_id IS NOT NULL
                  \(activityDayFilter.replacingOccurrences(of: "local_day", with: "a.local_day"))
                  AND fe.field_name = 'resolved_artist'
                  AND fe.direction = 'conflicts'
                  AND fe.selected = FALSE
                  AND fe.rule_code IN \(ListeningDatabase.artistConflictRuleCodesSQL)
            ),
            catalog_ids AS (
                SELECT recording_id,
                       CASE WHEN recording_id IS NULL THEN track_id END AS standalone_track_id,
                       external_id
                FROM v_artwork_catalog_ids
                QUALIFY row_number() OVER (
                    PARTITION BY recording_id, CASE WHEN recording_id IS NULL THEN track_id END
                    ORDER BY CASE namespace
                        WHEN 'apple_music' THEN 0
                        WHEN 'purchased' THEN 1
                        ELSE 2 END,
                        track_id, external_id
                ) = 1
            )
            SELECT c.recording_id,
                   c.standalone_track_id,
                   c.title,
                   c.artist,
                   c.album,
                   c.genre,
                   c.isrc,
                   CAST(c.release_count AS BIGINT),
                   CAST(c.playlist_position_count AS BIGINT),
                   c.plays_state,
                   c.skips_state,
                   c.reported_ms_state,
                   c.activity_ms_state,
                   CAST(c.non_additive_across_artists AS INTEGER),
                   CAST(c.has_probable_duplicates AS INTEGER),
                   CAST(c.has_review_candidates AS INTEGER),
                   sd.duration_ms,
                   ci.external_id,
                   sd.standalone_recording_reason,
                   CAST(COALESCE(inf.inferred_ms, 0) AS BIGINT),
                   CAST(CASE WHEN ac.track_id IS NOT NULL AND c.recording_id IS NULL THEN 1 ELSE 0 END AS INTEGER)
            FROM v_songs_catalog c
            LEFT JOIN song_durations sd
              ON sd.recording_id IS NOT DISTINCT FROM c.recording_id
             AND sd.standalone_track_id IS NOT DISTINCT FROM c.standalone_track_id
            LEFT JOIN catalog_ids ci
              ON ci.recording_id IS NOT DISTINCT FROM c.recording_id
             AND ci.standalone_track_id IS NOT DISTINCT FROM c.standalone_track_id
            LEFT JOIN inferred_ms inf
              ON inf.recording_id IS NOT DISTINCT FROM c.recording_id
             AND inf.standalone_track_id IS NOT DISTINCT FROM c.standalone_track_id
            LEFT JOIN artist_conflicts ac
              ON ac.track_id = c.standalone_track_id
             AND c.recording_id IS NULL
            ORDER BY c.plays DESC NULLS LAST, c.activity_ms DESC NULLS LAST, c.title ASC,
                     c.recording_id NULLS LAST, c.standalone_track_id NULLS LAST
            """)

        // Load monthly plays/skips (source_day) and activity_ms (local_day) keyed by canonical song key.
        var monthlyBySong: [String: [String: (plays: Int64, skips: Int64, ms: Int64)]] = [:]
        let playsMonthsSQL: String
        if let scopeStart {
            // v_song_months is month-granular; recompute from the day-level counts so
            // the first subscription-era month keeps only its in-scope days.
            playsMonthsSQL = """
                SELECT recording_id,
                       CASE WHEN recording_id IS NULL THEN track_id END AS standalone_track_id,
                       strftime(date_trunc('month', source_day), '%Y-%m'),
                       CAST(sum(plays) AS BIGINT), CAST(sum(skips) AS BIGINT)
                FROM v_counts
                WHERE (recording_id IS NOT NULL OR track_id IS NOT NULL)
                  AND source_day >= CAST('\(scopeStart)' AS DATE)
                GROUP BY 1, 2, 3
                """
        } else {
            playsMonthsSQL = """
                SELECT recording_id, standalone_track_id, strftime(month_start, '%Y-%m'),
                       CAST(plays AS BIGINT), CAST(skips AS BIGINT)
                FROM v_song_months
                """
        }
        let playsMonths = try connection.query(playsMonthsSQL)
        let pmRecIDs = playsMonths[0].cast(to: Int64.self)
        let pmTrackIDs = playsMonths[1].cast(to: Int64.self)
        let pmMonths = playsMonths[2].cast(to: String.self)
        let pmPlays = playsMonths[3].cast(to: Int64.self)
        let pmSkips = playsMonths[4].cast(to: Int64.self)
        for index in 0..<playsMonths.rowCount {
            let i = DBInt(index)
            guard let songID = ListeningDatabase.canonicalSongKey(
                recordingID: pmRecIDs[i],
                trackID: pmTrackIDs[i]
            ), let month = pmMonths[i] else { continue }
            var bucket = monthlyBySong[songID]?[month] ?? (0, 0, 0)
            bucket.plays = SafeMath.saturatingAdd(bucket.plays, pmPlays[i] ?? 0)
            bucket.skips = SafeMath.saturatingAdd(bucket.skips, pmSkips[i] ?? 0)
            monthlyBySong[songID, default: [:]][month] = bucket
        }

        let activityMonthsSQL: String
        if let scopeStart {
            activityMonthsSQL = """
                SELECT recording_id, standalone_track_id,
                       strftime(date_trunc('month', day), '%Y-%m'),
                       CAST(sum(activity_ms) AS BIGINT)
                FROM v_song_facts
                WHERE basis = 'local' AND (recording_id IS NOT NULL OR standalone_track_id IS NOT NULL)
                  AND day >= CAST('\(scopeStart)' AS DATE)
                GROUP BY 1, 2, 3
                """
        } else {
            activityMonthsSQL = """
                SELECT recording_id, standalone_track_id, strftime(month_start, '%Y-%m'),
                       CAST(activity_ms AS BIGINT)
                FROM v_song_activity_months
                """
        }
        let activityMonths = try connection.query(activityMonthsSQL)
        let amRecIDs = activityMonths[0].cast(to: Int64.self)
        let amTrackIDs = activityMonths[1].cast(to: Int64.self)
        let amMonths = activityMonths[2].cast(to: String.self)
        let amMillis = activityMonths[3].cast(to: Int64.self)
        for index in 0..<activityMonths.rowCount {
            let i = DBInt(index)
            guard let songID = ListeningDatabase.canonicalSongKey(
                recordingID: amRecIDs[i],
                trackID: amTrackIDs[i]
            ), let month = amMonths[i] else { continue }
            var bucket = monthlyBySong[songID]?[month] ?? (0, 0, 0)
            bucket.ms = SafeMath.saturatingAdd(bucket.ms, amMillis[i] ?? 0)
            monthlyBySong[songID, default: [:]][month] = bucket
        }

        // Songs heard only before the scope start are hidden, not shown with zeros.
        var heardBeforeScopeOnly = Set<String>()
        if scopeStart != nil {
            let ever = try connection.query("""
                SELECT recording_id, standalone_track_id FROM v_song_months
                UNION
                SELECT recording_id, standalone_track_id FROM v_song_activity_months
                """)
            let eRec = ever[0].cast(to: Int64.self)
            let eTrack = ever[1].cast(to: Int64.self)
            for index in 0..<ever.rowCount {
                let i = DBInt(index)
                if let key = ListeningDatabase.canonicalSongKey(recordingID: eRec[i], trackID: eTrack[i]),
                   monthlyBySong[key] == nil {
                    heardBeforeScopeOnly.insert(key)
                }
            }
        }

        var songs: [SongRecord] = []
        songs.reserveCapacity(Int(catalogResult.rowCount))
        let recIDs = catalogResult[0].cast(to: Int64.self)
        let trackIDs = catalogResult[1].cast(to: Int64.self)
        let titles = catalogResult[2].cast(to: String.self)
        let artists = catalogResult[3].cast(to: String.self)
        let albums = catalogResult[4].cast(to: String.self)
        let genres = catalogResult[5].cast(to: String.self)
        let isrcs = catalogResult[6].cast(to: String.self)
        let releaseCounts = catalogResult[7].cast(to: Int64.self)
        let playlistCounts = catalogResult[8].cast(to: Int64.self)
        let playsStates = catalogResult[9].cast(to: String.self)
        let skipsStates = catalogResult[10].cast(to: String.self)
        let reportedStates = catalogResult[11].cast(to: String.self)
        let activityStates = catalogResult[12].cast(to: String.self)
        let nonAdditives = catalogResult[13].cast(to: Int32.self)
        let probableDups = catalogResult[14].cast(to: Int32.self)
        let reviewDups = catalogResult[15].cast(to: Int32.self)
        let durations = catalogResult[16].cast(to: Int64.self)
        let catalogIDs = catalogResult[17].cast(to: String.self)
        let recordingReasons = catalogResult[18].cast(to: String.self)
        let inferredMillis = catalogResult[19].cast(to: Int64.self)
        let artistConflicts = catalogResult[20].cast(to: Int32.self)

        for index in 0..<catalogResult.rowCount {
            if index & 255 == 0 { try Task.checkCancellation() }
            let i = DBInt(index)
            let recID = recIDs[i]
            let trackID = trackIDs[i]
            guard let id = ListeningDatabase.canonicalSongKey(recordingID: recID, trackID: trackID) else {
                throw ListeningDatabaseError.invalidDatabase
            }
            if heardBeforeScopeOnly.contains(id) { continue }
            let title = titles[i].flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? id
            let hasProbable = (probableDups[i] ?? 0) != 0
            let hasReview = (reviewDups[i] ?? 0) != 0
            let recordingReason = recordingReasons[i]
            let inferredMS = inferredMillis[i] ?? 0
            let hasArtistConflict = (artistConflicts[i] ?? 0) != 0
            let identityStatus: String
            if recID != nil {
                identityStatus = "confirmed"
            } else if recordingReason == "activity_only" {
                identityStatus = "activity_only"
            } else if hasProbable {
                identityStatus = "probable"
            } else if hasReview {
                identityStatus = "ambiguous"
            } else {
                identityStatus = "standalone"
            }
            let monthMap = monthlyBySong[id] ?? [:]
            let months: [SongMonth] = monthMap.keys.sorted().map { key in
                let value = monthMap[key]!
                return SongMonth(
                    month: key,
                    plays: Int(clamping: value.plays),
                    skips: Int(clamping: value.skips),
                    milliseconds: value.ms
                )
            }
            songs.append(SongRecord(
                id: id,
                title: title,
                artist: artists[i],
                months: months,
                recordingKey: recID.map { "recording:\($0)" },
                isrc: isrcs[i],
                albumTitle: albums[i],
                genre: genres[i],
                durationMS: durations[i],
                catalogID: catalogIDs[i],
                identityStatus: identityStatus,
                metadataSource: "v2",
                recordingID: recID,
                standaloneTrackID: trackID,
                releaseCount: releaseCounts[i].map { Int($0) },
                playlistPositionCount: playlistCounts[i].map { Int($0) },
                playsState: playsStates[i],
                skipsState: skipsStates[i],
                reportedMSState: reportedStates[i],
                activityMSState: activityStates[i],
                nonAdditiveAcrossArtists: (nonAdditives[i] ?? 0) != 0,
                hasProbableDuplicates: hasProbable,
                hasReviewCandidates: hasReview,
                recordingReason: recordingReason,
                inferredActivityMilliseconds: inferredMS,
                hasConflictingArtistEvidence: hasArtistConflict
            ))
        }

        let archive = SongsArchive(schemaVersion: 2, through: through, songs: songs)
        guard let normalized = SongsArchive.normalized(archive, checkCancellation: true) else {
            throw ListeningDatabaseError.invalidDatabase
        }
        return normalized
    }
}