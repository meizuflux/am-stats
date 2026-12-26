import DuckDB
import Foundation

/// Projection of the normalized Library tables into the same typed contract
/// used by Home and Library. Only fixed SQL identifiers appear in these queries.
struct LibraryDatabaseReader {
    private let connection: Connection
    private static let invalid = ListeningDatabaseError.invalidDatabase

    static func read(_ url: URL) throws -> LibraryInsights? {
        let config = Database.Configuration()
        try config.setValue("READ_ONLY", forKey: "access_mode")
        let db = try Database(store: .file(at: url), configuration: config)
        let reader = LibraryDatabaseReader(connection: try db.connect())
        return try reader.load()
    }

    // DuckDB can decode STRUCT columns directly into Swift Decodable values.
    // Each projection lists the exact keys of its destination model.
    private func one<T: Decodable>(_ sql: String) throws -> T {
        let result = try connection.query(sql)
        guard result.rowCount == 1, let value = result[0].cast(to: T.self)[0] else {
            throw Self.invalid
        }
        return value
    }

    private func load() throws -> LibraryInsights? {
        let flags = try connection.query("""
            SELECT value FROM metadata WHERE key = 'library_playback_available'
            """)
        guard flags.rowCount == 1, let flag = flags[0].cast(to: String.self)[0],
              flag == "0" || flag == "1" else { return nil }
        let header = try connection.query("SELECT schema_version, through_date FROM library_summary")
        guard header.rowCount == 1, header[0].cast(to: Int32.self)[0] == 1 else { throw Self.invalid }
        let summary: LibrarySummary = try one("""
            SELECT {'tracks':tracks, 'albums':albums, 'artists':artists, 'playlists':playlists,
              'importedTracks':imported_tracks, 'favoritePlaylists':favorite_playlists,
              'favorites':favorites, 'tracksInPlaylists':tracks_in_playlists,
              'tracksInNoPlaylist':tracks_in_no_playlist, 'playlistOnlyTracks':playlist_only_tracks,
              'playlistItemReferences':playlist_item_references, 'playlistsWithItems':playlists_with_items}
            FROM library_summary
            """)
        let additions: LibraryAdditions = try one("""
            SELECT {'tracksByYear':\(year("tracks")), 'tracksByMonth':\(month("tracks")),
              'artistsByYear':\(year("artists")), 'albumsByYear':\(year("albums")),
              'albumsByMonth':\(month("albums")), 'playlistsByYear':\(year("playlists")),
              'playlistsByMonth':\(month("playlists")), 'earliestTrackAdded':earliest_track_added,
              'latestTrackAdded':latest_track_added, 'earliestAlbumAdded':earliest_album_added,
              'latestAlbumAdded':latest_album_added} FROM library_addition_bounds
            """)
        let favorites: LibraryFavorites = try one("""
            SELECT {'total':total, 'byType':\(types("favorites_type_counts")),
              'byYear':(SELECT coalesce(list({'year':year,'count':count} ORDER BY position), []) FROM library_favorites_yearly),
              'byMonth':(SELECT coalesce(list({'month':month,'count':count} ORDER BY position), []) FROM library_favorites_monthly)}
            FROM library_favorites_summary
            """)
        let activity: LibraryActivity = try one("""
            SELECT {'firstDate':first_date, 'lastDate':last_date, \(activityCounts),
              'transactionTypes':\(types("activity_transaction_types")),
              'byYear':(SELECT coalesce(list({'year':year,'activityEvents':activity_events, \(activityCounts)}
                ORDER BY position), []) FROM library_activity_yearly),
              'byMonth':(SELECT coalesce(list({'month':month,'activityEvents':activity_events, \(activityCounts)}
                ORDER BY position), []) FROM library_activity_monthly)} FROM library_activity_summary
            """)
        let listening: LibraryListening = try one("""
            SELECT {'inLibraryMs':in_library_ms, 'notInLibraryMs':not_in_library_ms,
              'inLibraryShare':in_library_share, 'libraryTracksPlayed':library_tracks_played,
              'libraryTracksUnplayed':library_tracks_unplayed,
              'topArtists':(SELECT coalesce(list({'name':name,'listenedMs':listened_ms}
                ORDER BY rank), []) FROM library_listening_top_artists)} FROM library_listening_summary
            """)
        let limitations: [String] = try one("SELECT (SELECT coalesce(list(limitation ORDER BY position), []) FROM library_limitations)")
        let model = try LibraryInsights(
            schemaVersion: 1, throughDate: header[1].cast(to: String.self)[0],
            summary: summary, additions: additions, playlists: playlists(available: flag == "1"),
            favorites: favorites, activity: activity, listening: listening, limitations: limitations,
            extended: extended())
        return LibraryInsights.normalized(model)
    }

    private func year(_ entity: String) -> String {
        "(SELECT coalesce(list({'year':year,'count':count} ORDER BY position), []) FROM library_additions_yearly WHERE entity='\(entity)')"
    }

    private func month(_ entity: String) -> String {
        "(SELECT coalesce(list({'month':month,'count':count} ORDER BY position), []) FROM library_additions_monthly WHERE entity='\(entity)')"
    }

    private func types(_ table: String) -> String {
        "(SELECT coalesce(list({'type':type,'count':count} ORDER BY position), []) FROM library_\(table))"
    }

    private var activityCounts: String {
        """
        'addedTracks':added_tracks,'removedTracks':removed_tracks,
        'addedPlaylists':added_playlists,'removedPlaylists':removed_playlists
        """
    }

    // duckdb-swift 1.1.3 recurses decoding Bool inside STRUCT. Read flags as
    // integers here, keeping nullable snapshot flags distinct from false.
    private struct Highlight: Decodable {
        let title: String
        let trackCount, isFavorite, isShared: Int
        let addedDate, lastPlayedDate, artworkKey: String?
        let listenedMs: Int?
        let representativeSongID, representativeArtist, representativeTitle: String?

        var model: LibraryPlaylistHighlight {
            var value = LibraryPlaylistHighlight(
                title: title, trackCount: trackCount, addedDate: addedDate, lastPlayedDate: lastPlayedDate,
                isFavorite: isFavorite != 0, isShared: isShared != 0, listenedMs: listenedMs,
                representativeSongID: representativeSongID, representativeTitle: representativeTitle,
                representativeArtist: representativeArtist)
            value.artworkKey = artworkKey
            return value
        }
    }

    private struct Playlists: Decodable {
        let total, withItems, totalItems: Int
        let averageItems: Double
        let byType: [LibraryTypeCount]
        let largest: [Highlight]
        let recentlyAdded: [LibraryRecentPlaylist]
        let topByPlayTime: [Highlight]?
    }

    private typealias Ecosystem = LibraryExtendedInsights.PlaylistEcosystem

    private struct Curve: Decodable {
        struct Point: Decodable {
            let month: String
            let count, delta, edits: Int
            let hasSnapshot: Int?
        }

        let id, title, type: String
        let currentCount, isFavorite, isShared, editCount, appendEvents, appendedItems, isActive2026: Int
        let addedDate, lastModifiedDate, firstActivityDate, lastActivityDate: String?
        let monthlyPoints: [Point]

        var model: Ecosystem.PlaylistCurve {
            .init(id: id, title: title, type: type, currentCount: currentCount,
                  addedDate: addedDate, lastModifiedDate: lastModifiedDate,
                  isFavorite: isFavorite != 0, isShared: isShared != 0, editCount: editCount,
                  appendEvents: appendEvents, appendedItems: appendedItems,
                  firstActivityDate: firstActivityDate, lastActivityDate: lastActivityDate,
                  isActive2026: isActive2026 != 0, monthlyPoints: monthlyPoints.map { point in
                      .init(month: point.month, count: point.count, delta: point.delta,
                            edits: point.edits, hasSnapshot: point.hasSnapshot.map { $0 != 0 })
                  })
        }
    }

    private struct EcosystemRows: Decodable {
        struct Growth: Decodable {
            let totalTrackedPlaylists, totalAppendEvents, totalAppendedItems: Int
            let globalByMonth: [Ecosystem.GlobalMonth]
            let playlists: [Curve]
        }
        let growth: Growth
        let overlap: Ecosystem.Overlap
        let freshness: Ecosystem.Freshness
        let chordMatrix: Ecosystem.ChordMatrix
        let collaborations: Ecosystem.Collaborations

        var model: Ecosystem {
            let history = Ecosystem.Growth(
                totalTrackedPlaylists: growth.totalTrackedPlaylists,
                totalAppendEvents: growth.totalAppendEvents, totalAppendedItems: growth.totalAppendedItems,
                globalByMonth: growth.globalByMonth, playlists: growth.playlists.map(\.model))
            return .init(overlap: overlap, freshness: freshness, growth: history,
                         chordMatrix: chordMatrix, collaborations: collaborations)
        }
    }

    private func playlists(available: Bool) throws -> LibraryPlaylists {
        let common = """
            'title':title, 'trackCount':track_count, 'addedDate':added_date, 'artworkKey':artwork_key
            """
        let detail = """
            \(common), 'lastPlayedDate':last_played_date, 'isFavorite':is_favorite::INTEGER, 'isShared':is_shared::INTEGER
            """
        let playback = """
            (SELECT coalesce(list({\(detail), 'listenedMs':listened_ms, 'representativeSongID':representative_song_id,
                'representativeTitle':representative_title,'representativeArtist':representative_artist}
                ORDER BY rank), []) FROM library_playlist_top_by_play_time)
            """
        let rows: Playlists = try one("""
            SELECT {'total':total, 'withItems':with_items, 'totalItems':total_items,
              'averageItems':average_items, 'byType':\(types("playlist_type_counts")),
              'largest':(SELECT coalesce(list({\(detail)} ORDER BY rank), []) FROM library_playlist_largest),
              'recentlyAdded':(SELECT coalesce(list({\(common)} ORDER BY rank), []) FROM library_playlist_recently_added),
              'topByPlayTime':\(available ? playback : "NULL")} FROM library_playlist_summary
            """)
        return LibraryPlaylists(total: rows.total, withItems: rows.withItems, totalItems: rows.totalItems,
                                averageItems: rows.averageItems, byType: rows.byType,
                                largest: rows.largest.map(\.model), recentlyAdded: rows.recentlyAdded,
                                topByPlayTime: rows.topByPlayTime?.map(\.model))
    }

    private func extended() throws -> LibraryExtendedInsights? {
        let growth = try connection.query("SELECT id FROM library_growth_summary")
        guard growth.rowCount != 0 else { return nil }
        let ecosystem: EcosystemRows = try one(ecosystemSQL)
        return try LibraryExtendedInsights(growth: one(growthSQL), composition: one(compositionSQL),
                                           playlistEcosystem: ecosystem.model, health: one(healthSQL),
                                           devices: one(devicesSQL))
    }

    private var growthSQL: String {
        """
        SELECT {'totalDurationMs':total_duration_ms, 'totalHours':total_hours,
          'cumulativeByMonth':(SELECT coalesce(list({'month':month,'added':added,'txAdded':tx_added,
            'purged':purged,'net':net,'cumulativeTracks':cumulative_tracks,
            'cumulativeDurationMs':cumulative_duration_ms} ORDER BY position), []) FROM library_growth_monthly),
          'peakAddDays':(SELECT coalesce(list({'date':peak_date,'count':count} ORDER BY position), []) FROM library_growth_peak_days),
          'peakPurgeMonths':(SELECT coalesce(list({'month':month,'purged':purged,'added':added,'net':net}
            ORDER BY position), []) FROM library_growth_peak_purge_months),
          'genreStreamgraph':{
            'series':(SELECT coalesce(list(genre ORDER BY position), []) FROM library_growth_genre_series),
            'months':(SELECT coalesce(list({'month':m.month,'counts':coalesce((
              SELECT map(list(genre ORDER BY genre_position),list(count ORDER BY genre_position))
              FROM library_growth_genre_months WHERE month_position=m.position), map())}
              ORDER BY m.position), []) FROM library_stream_months m)}}
        FROM library_growth_summary
        """
    }

    private var compositionSQL: String {
        """
        SELECT {
          'genres':(SELECT coalesce(list({'genre':genre,'count':count,'share':share,'durationMs':duration_ms}
            ORDER BY position), []) FROM library_composition_genres),
          'releaseDecades':(SELECT coalesce(list({'decade':decade,'count':count,'share':share}
            ORDER BY position), []) FROM library_composition_release_decades),
          'releaseYears':(SELECT coalesce(list({'year':year,'count':count}
            ORDER BY position), []) FROM library_composition_release_years),
          'musicAge':(SELECT {'datedTracks':dated_tracks,'medianAgeYears':median_age_years,
            'averageAgeYears':average_age_years,'sameYear':same_year,'sameYearShare':same_year_share,
            'withinOneYear':within_one_year,'withinOneYearShare':within_one_year_share,
            'twoToFourYears':two_to_four_years,'fiveToNineYears':five_to_nine_years,
            'tenPlusYears':ten_plus_years,'tenPlusYearsShare':ten_plus_years_share,'unknown':unknown}
            FROM library_composition_music_age),
          'formats':(SELECT coalesce(list({'extension':file_extension,'count':count,'share':share,'durationMs':duration_ms}
            ORDER BY position), []) FROM library_composition_formats),
          'topSavedArtists':(SELECT coalesce(list({'artist':artist,'trackCount':track_count,'share':share,
            'durationMs':duration_ms,'albumCount':album_count} ORDER BY position), []) FROM library_composition_top_saved_artists),
          'artistBreadth':(SELECT {'totalArtists':total_artists,'oneTrackArtists':one_track_artists,
            'oneTrackShare':one_track_share,'twoToFourTrackArtists':two_to_four_track_artists,
            'fiveToNineTrackArtists':five_to_nine_track_artists,'tenPlusTrackArtists':ten_plus_track_artists}
            FROM library_composition_artist_breadth),
          'topSavedAlbums':(SELECT coalesce(list({'album':album,'artist':artist,'trackCount':track_count,
            'durationMs':duration_ms,'year':year} ORDER BY position), []) FROM library_composition_top_saved_albums),
          'flags':(SELECT {'purchasedCount':purchased_count,'playlistOnlyCount':playlist_only_count,
            'compilationCount':compilation_count,'checkedCount':checked_count,'uncheckedCount':unchecked_count}
            FROM library_composition_flags)}
        """
    }

    private var ecosystemSQL: String {
        """
        SELECT {
          'overlap':(SELECT {'uniqueTracksInPlaylists':unique_tracks_in_playlists,
            'inTwoPlusPlaylists':in_two_plus_playlists,'inTwoPlusShare':in_two_plus_share,
            'inThreePlusPlaylists':in_three_plus_playlists,'maxPlaylistsPerTrack':max_playlists_per_track,
            'distribution':(SELECT coalesce(list({'playlists':playlists,'count':count}
              ORDER BY position), []) FROM library_playlist_overlap_distribution)} FROM library_playlist_overlap),
          'freshness':(SELECT {'totalNonFolder':total_non_folder,'modifiedIn2026':modified_in_2026,
            'modifiedLast90Days':modified_last_90_days,'modifiedLast365Days':modified_last_365_days,
            'dormantOverYear':dormant_over_year,'dormantBefore2025':dormant_before_2025,
            'byLastModifiedYear':(SELECT coalesce(list({'year':year,'count':count}
              ORDER BY position), []) FROM library_playlist_freshness_years)} FROM library_playlist_freshness),
          'growth':(SELECT {'totalTrackedPlaylists':total_tracked_playlists,
            'totalAppendEvents':total_append_events,'totalAppendedItems':total_appended_items,
            'globalByMonth':(SELECT coalesce(list({'month':month,'appendEvents':append_events,
              'itemsAppended':items_appended,'containersUpdated':containers_updated,
              'containersCreated':containers_created,'containersDeleted':containers_deleted}
              ORDER BY position), []) FROM library_playlist_growth_monthly),
            'playlists':(SELECT coalesce(list({'id':playlist_id,'title':title,'type':type,'currentCount':current_count,
              'addedDate':added_date,'lastModifiedDate':last_modified_date,'isFavorite':is_favorite::INTEGER,
              'isShared':is_shared::INTEGER,'editCount':edit_count,'appendEvents':append_events,
              'appendedItems':appended_items,'firstActivityDate':first_activity_date,
              'lastActivityDate':last_activity_date,'isActive2026':is_active_2026::INTEGER,
              'monthlyPoints':(SELECT coalesce(list({'month':month,'count':count,'delta':delta,
                'edits':edits,'hasSnapshot':has_snapshot::INTEGER} ORDER BY point_position), []) FROM library_playlist_curve_points
                WHERE playlist_position=c.position)}
              ORDER BY c.position), []) FROM library_playlist_curves c)} FROM library_playlist_growth_summary),
          'chordMatrix':{
            'playlists':(SELECT coalesce(list({'id':playlist_id,'title':title,'count':count}
              ORDER BY position), []) FROM library_playlist_chord_playlists),
            'matrix':(SELECT coalesce(list(cells ORDER BY row_position), []) FROM (
              SELECT row_position, list(value ORDER BY col_position) AS cells
              FROM library_playlist_chord_cells GROUP BY row_position))},
          'collaborations':(SELECT {'total':total,'byType':\(types("playlist_collaboration_types"))}
            FROM library_playlist_collaboration_summary)}
        """
    }

    private var healthSQL: String {
        """
        SELECT {
          'playActivityEngagement':(SELECT {'source':source,'totalTracks':total_tracks,
            'playedTracks':played_tracks,'playedShare':played_share,'unplayedTracks':unplayed_tracks,
            'unplayedShare':unplayed_share,'playedDurationMs':played_duration_ms,
            'unplayedDurationMs':unplayed_duration_ms,'totalMatchedListenMs':total_matched_listen_ms,
            'playedNotTouched180Days':played_not_touched_180_days,'playedNotTouched365Days':played_not_touched_365_days,
            'playBuckets':(SELECT coalesce(list({'label':label,'count':count,'share':share,'durationMs':duration_ms}
              ORDER BY position), []) FROM library_health_playback_buckets)} FROM library_health_playback_engagement),
          'libraryMetadataPlayCounts':(SELECT {'totalRecordedSkips':total_recorded_skips,
            'tracksWithSkips':tracks_with_skips,'skippedWithZeroPlays':skipped_with_zero_plays,
            'buckets':(SELECT coalesce(list({'label':label,'count':count,'share':share}
              ORDER BY position), []) FROM library_health_metadata_play_buckets)} FROM library_health_metadata_play_counts),
          'genreListeningVsLibrary':(SELECT coalesce(list({'genre':genre,'savedTracks':saved_tracks,
            'libraryShare':library_share,'listenMs':listen_ms,'listeningShare':listening_share,
            'listenToSaveRatio':listen_to_save_ratio} ORDER BY position), []) FROM library_health_genre_listening),
          'favoritesCumulativeByMonth':(SELECT coalesce(list({'month':month,'added':added,'cumulative':cumulative}
            ORDER BY position), []) FROM library_health_favorites_cumulative)}
        """
    }

    private var devicesSQL: String {
        """
        SELECT {'totalTransactions':total_transactions,
          'byModel':(SELECT coalesce(list({'model':model,'count':count,'share':share}
            ORDER BY position), []) FROM library_devices_models),
          'byOSVersion':(SELECT coalesce(list({'os':os_name,'count':count,'share':share}
            ORDER BY position), []) FROM library_devices_os_versions),
          'byMonth':(SELECT coalesce(list({'month':m.month,'counts':coalesce((
            SELECT map(list(model ORDER BY model_position),list(count ORDER BY model_position))
            FROM library_devices_month_counts WHERE month_position=m.position), map())}
            ORDER BY m.position), []) FROM library_devices_months m)}
        FROM library_devices_summary
        """
    }
}
