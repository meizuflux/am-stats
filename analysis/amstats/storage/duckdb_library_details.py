"""Typed DuckDB tables for the optional ``extended`` library report sections.
This module is used by ``duckdb_library.write_library``.  It creates every
extended table even when a section is absent, leaving it empty rather than
inventing zero rows.  No file IO or top-level ``duckdb`` import occurs.
"""
from __future__ import annotations
from typing import Any, Mapping
_SCHEMA = (
    ("library_growth_peak_days", "position INTEGER NOT NULL PRIMARY KEY, peak_date VARCHAR NOT NULL, count BIGINT NOT NULL"),
    ("library_growth_peak_purge_months", "position INTEGER NOT NULL PRIMARY KEY, month VARCHAR NOT NULL, purged BIGINT NOT NULL, added BIGINT NOT NULL, net BIGINT NOT NULL"),
    ("library_growth_genre_series", "position INTEGER NOT NULL PRIMARY KEY, genre VARCHAR NOT NULL"),
    ("library_growth_genre_months", "month VARCHAR NOT NULL, genre VARCHAR NOT NULL, month_position INTEGER NOT NULL, genre_position INTEGER NOT NULL, count BIGINT NOT NULL, PRIMARY KEY (month, genre)"),
    ("library_composition_genres", "position INTEGER NOT NULL PRIMARY KEY, genre VARCHAR NOT NULL, count BIGINT NOT NULL, share DOUBLE NOT NULL, duration_ms BIGINT NOT NULL"),
    ("library_composition_release_decades", "position INTEGER NOT NULL PRIMARY KEY, decade VARCHAR NOT NULL, count BIGINT NOT NULL, share DOUBLE NOT NULL"),
    ("library_composition_release_years", "year VARCHAR NOT NULL PRIMARY KEY, position INTEGER NOT NULL, count BIGINT NOT NULL"),
    ("library_composition_music_age", "id INTEGER NOT NULL PRIMARY KEY, dated_tracks BIGINT NOT NULL, median_age_years BIGINT, average_age_years DOUBLE, same_year BIGINT NOT NULL, same_year_share DOUBLE NOT NULL, within_one_year BIGINT NOT NULL, within_one_year_share DOUBLE NOT NULL, two_to_four_years BIGINT NOT NULL, five_to_nine_years BIGINT NOT NULL, ten_plus_years BIGINT NOT NULL, ten_plus_years_share DOUBLE NOT NULL, unknown BIGINT NOT NULL"),
    ("library_composition_formats", "position INTEGER NOT NULL PRIMARY KEY, file_extension VARCHAR NOT NULL, count BIGINT NOT NULL, share DOUBLE NOT NULL, duration_ms BIGINT NOT NULL"),
    ("library_composition_top_saved_artists", "position INTEGER NOT NULL PRIMARY KEY, artist VARCHAR NOT NULL, track_count BIGINT NOT NULL, share DOUBLE NOT NULL, duration_ms BIGINT NOT NULL, album_count BIGINT NOT NULL"),
    ("library_composition_artist_breadth", "id INTEGER NOT NULL PRIMARY KEY, total_artists BIGINT NOT NULL, one_track_artists BIGINT NOT NULL, one_track_share DOUBLE NOT NULL, two_to_four_track_artists BIGINT NOT NULL, five_to_nine_track_artists BIGINT NOT NULL, ten_plus_track_artists BIGINT NOT NULL"),
    ("library_composition_top_saved_albums", "position INTEGER NOT NULL PRIMARY KEY, album VARCHAR NOT NULL, artist VARCHAR NOT NULL, track_count BIGINT NOT NULL, duration_ms BIGINT NOT NULL, year INTEGER"),
    ("library_composition_flags", "id INTEGER NOT NULL PRIMARY KEY, purchased_count BIGINT NOT NULL, playlist_only_count BIGINT NOT NULL, compilation_count BIGINT NOT NULL, checked_count BIGINT NOT NULL, unchecked_count BIGINT NOT NULL"),
    ("library_playlist_overlap", "id INTEGER NOT NULL PRIMARY KEY, unique_tracks_in_playlists BIGINT NOT NULL, in_two_plus_playlists BIGINT NOT NULL, in_two_plus_share DOUBLE NOT NULL, in_three_plus_playlists BIGINT NOT NULL, max_playlists_per_track BIGINT NOT NULL"),
    ("library_playlist_overlap_distribution", "position INTEGER NOT NULL PRIMARY KEY, playlists VARCHAR NOT NULL, count BIGINT NOT NULL"),
    ("library_playlist_freshness", "id INTEGER NOT NULL PRIMARY KEY, total_non_folder BIGINT NOT NULL, modified_in_2026 BIGINT NOT NULL, modified_last_90_days BIGINT NOT NULL, modified_last_365_days BIGINT NOT NULL, dormant_over_year BIGINT NOT NULL, dormant_before_2025 BIGINT NOT NULL"),
    ("library_playlist_freshness_years", "position INTEGER NOT NULL PRIMARY KEY, year VARCHAR NOT NULL, count BIGINT NOT NULL"),
    ("library_playlist_growth_summary", "id INTEGER NOT NULL PRIMARY KEY, total_tracked_playlists BIGINT NOT NULL, total_append_events BIGINT NOT NULL, total_appended_items BIGINT NOT NULL"),
    ("library_playlist_growth_monthly", "month VARCHAR NOT NULL PRIMARY KEY, position INTEGER NOT NULL, append_events BIGINT NOT NULL, items_appended BIGINT NOT NULL, containers_updated BIGINT NOT NULL, containers_created BIGINT NOT NULL, containers_deleted BIGINT NOT NULL"),
    ("library_playlist_curves", "position INTEGER NOT NULL PRIMARY KEY, playlist_id VARCHAR NOT NULL, title VARCHAR NOT NULL, type VARCHAR NOT NULL, current_count BIGINT NOT NULL, added_date VARCHAR, last_modified_date VARCHAR, is_favorite BOOLEAN NOT NULL, is_shared BOOLEAN NOT NULL, edit_count BIGINT NOT NULL, append_events BIGINT NOT NULL, appended_items BIGINT NOT NULL, first_activity_date VARCHAR, last_activity_date VARCHAR, is_active_2026 BOOLEAN NOT NULL"),
    ("library_playlist_curve_points", "playlist_position INTEGER NOT NULL, point_position INTEGER NOT NULL, month VARCHAR NOT NULL, count BIGINT NOT NULL, delta BIGINT NOT NULL, edits BIGINT NOT NULL, has_snapshot BOOLEAN, PRIMARY KEY (playlist_position, point_position)"),
    ("library_playlist_chord_playlists", "position INTEGER NOT NULL PRIMARY KEY, playlist_id VARCHAR NOT NULL, title VARCHAR NOT NULL, count BIGINT NOT NULL"),
    ("library_playlist_chord_cells", "row_position INTEGER NOT NULL, col_position INTEGER NOT NULL, value BIGINT NOT NULL, PRIMARY KEY (row_position, col_position)"),
    ("library_playlist_collaboration_summary", "id INTEGER NOT NULL PRIMARY KEY, total BIGINT NOT NULL"),
    ("library_playlist_collaboration_types", "position INTEGER NOT NULL PRIMARY KEY, type VARCHAR NOT NULL, count BIGINT NOT NULL"),
    ("library_health_playback_engagement", "id INTEGER NOT NULL PRIMARY KEY, source VARCHAR NOT NULL, total_tracks BIGINT NOT NULL, played_tracks BIGINT NOT NULL, played_share DOUBLE NOT NULL, unplayed_tracks BIGINT NOT NULL, unplayed_share DOUBLE NOT NULL, played_duration_ms BIGINT NOT NULL, unplayed_duration_ms BIGINT NOT NULL, total_matched_listen_ms BIGINT NOT NULL, played_not_touched_180_days BIGINT NOT NULL, played_not_touched_365_days BIGINT NOT NULL"),
    ("library_health_playback_buckets", "position INTEGER NOT NULL PRIMARY KEY, label VARCHAR NOT NULL, count BIGINT NOT NULL, share DOUBLE NOT NULL, duration_ms BIGINT NOT NULL"),
    ("library_health_metadata_play_counts", "id INTEGER NOT NULL PRIMARY KEY, total_recorded_skips BIGINT NOT NULL, tracks_with_skips BIGINT NOT NULL, skipped_with_zero_plays BIGINT NOT NULL"),
    ("library_health_metadata_play_buckets", "position INTEGER NOT NULL PRIMARY KEY, label VARCHAR NOT NULL, count BIGINT NOT NULL, share DOUBLE NOT NULL"),
    ("library_health_genre_listening", "position INTEGER NOT NULL PRIMARY KEY, genre VARCHAR NOT NULL, saved_tracks BIGINT NOT NULL, library_share DOUBLE NOT NULL, listen_ms BIGINT NOT NULL, listening_share DOUBLE NOT NULL, listen_to_save_ratio DOUBLE"),
    ("library_health_favorites_cumulative", "month VARCHAR NOT NULL PRIMARY KEY, position INTEGER NOT NULL, added BIGINT NOT NULL, cumulative BIGINT NOT NULL"),
    ("library_devices_summary", "id INTEGER NOT NULL PRIMARY KEY, total_transactions BIGINT NOT NULL"),
    ("library_devices_models", "position INTEGER NOT NULL PRIMARY KEY, model VARCHAR NOT NULL, count BIGINT NOT NULL, share DOUBLE NOT NULL"),
    ("library_devices_os_versions", "position INTEGER NOT NULL PRIMARY KEY, os_name VARCHAR NOT NULL, count BIGINT NOT NULL, share DOUBLE NOT NULL"),
    ("library_devices_months", "position INTEGER NOT NULL PRIMARY KEY, month VARCHAR NOT NULL"),
    ("library_devices_month_counts", "month_position INTEGER NOT NULL, model_position INTEGER NOT NULL, model VARCHAR NOT NULL, count BIGINT NOT NULL, PRIMARY KEY (month_position, model_position)"),
)
def write_specs(connection: Any, specs: list[tuple[str, str, list[tuple[Any, ...]]]]) -> None:
    """Create/replace each ``(name, columns_ddl, rows)`` table and insert rows."""
    for name, columns, rows in specs:
        connection.execute(f"CREATE OR REPLACE TABLE {name} ({columns})")
        if rows:
            placeholders = ", ".join("?" for _ in rows[0])
            connection.executemany(f"INSERT INTO {name} VALUES ({placeholders})", rows)
def _mapping(value: Any) -> Mapping[str, Any] | None:
    return value if isinstance(value, Mapping) else None
def _items(value: Any) -> list[Any]:
    return value if isinstance(value, list) else []
def _extract(extended: Mapping[str, Any] | None) -> dict[str, list[tuple[Any, ...]]]:
    rows: dict[str, list[tuple[Any, ...]]] = {name: [] for name, _ in _SCHEMA}
    ext = _mapping(extended) or {}
    growth = _mapping(ext.get("growth"))
    if growth is not None:
        rows["library_growth_peak_days"] = [
            (pos, str(item["date"]), int(item["count"]))
            for pos, item in enumerate(_items(growth.get("peakAddDays")))
        ]
        rows["library_growth_peak_purge_months"] = [
            (pos, str(item["month"]), int(item["purged"]), int(item["added"]), int(item["net"]))
            for pos, item in enumerate(_items(growth.get("peakPurgeMonths")))
        ]
        stream = _mapping(growth.get("genreStreamgraph"))
        if stream is not None:
            series = [str(g) for g in _items(stream.get("series"))]
            rows["library_growth_genre_series"] = [
                (pos, genre) for pos, genre in enumerate(series)
            ]
            genre_pos = {genre: pos for pos, genre in enumerate(series)}
            for month_pos, point in enumerate(_items(stream.get("months"))):
                month = str(point["month"])
                counts = _mapping(point.get("counts")) or {}
                fallback = len(series)
                for genre_key, count in counts.items():
                    genre = str(genre_key)
                    pos = genre_pos.get(genre, fallback)
                    if genre not in genre_pos:
                        fallback += 1
                    rows["library_growth_genre_months"].append(
                        (month, genre, month_pos, pos, int(count))
                    )
    composition = _mapping(ext.get("composition"))
    if composition is not None:
        rows["library_composition_genres"] = [
            (pos, str(i["genre"]), int(i["count"]), float(i["share"]), int(i["durationMs"]))
            for pos, i in enumerate(_items(composition.get("genres")))
        ]
        rows["library_composition_release_decades"] = [
            (pos, str(i["decade"]), int(i["count"]), float(i["share"]))
            for pos, i in enumerate(_items(composition.get("releaseDecades")))
        ]
        rows["library_composition_release_years"] = [
            (str(i["year"]), pos, int(i["count"]))
            for pos, i in enumerate(_items(composition.get("releaseYears")))
        ]
        age = _mapping(composition.get("musicAge"))
        if age is not None:
            rows["library_composition_music_age"] = [(
                1, int(age["datedTracks"]),
                None if age.get("medianAgeYears") is None else int(age["medianAgeYears"]),
                None if age.get("averageAgeYears") is None else float(age["averageAgeYears"]),
                int(age["sameYear"]), float(age["sameYearShare"]),
                int(age["withinOneYear"]), float(age["withinOneYearShare"]),
                int(age["twoToFourYears"]), int(age["fiveToNineYears"]),
                int(age["tenPlusYears"]), float(age["tenPlusYearsShare"]),
                int(age["unknown"]),
            )]
        rows["library_composition_formats"] = [
            (pos, str(i["extension"]), int(i["count"]), float(i["share"]), int(i["durationMs"]))
            for pos, i in enumerate(_items(composition.get("formats")))
        ]
        rows["library_composition_top_saved_artists"] = [
            (pos, str(i["artist"]), int(i["trackCount"]), float(i["share"]),
             int(i["durationMs"]), int(i["albumCount"]))
            for pos, i in enumerate(_items(composition.get("topSavedArtists")))
        ]
        breadth = _mapping(composition.get("artistBreadth"))
        if breadth is not None:
            rows["library_composition_artist_breadth"] = [(
                1, int(breadth["totalArtists"]), int(breadth["oneTrackArtists"]),
                float(breadth["oneTrackShare"]), int(breadth["twoToFourTrackArtists"]),
                int(breadth["fiveToNineTrackArtists"]), int(breadth["tenPlusTrackArtists"]),
            )]
        rows["library_composition_top_saved_albums"] = [
            (pos, str(i["album"]), str(i["artist"]), int(i["trackCount"]),
             int(i["durationMs"]), None if i.get("year") is None else int(i["year"]))
            for pos, i in enumerate(_items(composition.get("topSavedAlbums")))
        ]
        flags = _mapping(composition.get("flags"))
        if flags is not None:
            rows["library_composition_flags"] = [(
                1, int(flags["purchasedCount"]), int(flags["playlistOnlyCount"]),
                int(flags["compilationCount"]), int(flags["checkedCount"]),
                int(flags["uncheckedCount"]),
            )]
    eco = _mapping(ext.get("playlistEcosystem"))
    if eco is not None:
        overlap = _mapping(eco.get("overlap"))
        if overlap is not None:
            rows["library_playlist_overlap"] = [(
                1, int(overlap["uniqueTracksInPlaylists"]),
                int(overlap["inTwoPlusPlaylists"]), float(overlap["inTwoPlusShare"]),
                int(overlap["inThreePlusPlaylists"]), int(overlap["maxPlaylistsPerTrack"]),
            )]
            rows["library_playlist_overlap_distribution"] = [
                (pos, str(i["playlists"]), int(i["count"]))
                for pos, i in enumerate(_items(overlap.get("distribution")))
            ]
        fresh = _mapping(eco.get("freshness"))
        if fresh is not None:
            rows["library_playlist_freshness"] = [(
                1, int(fresh["totalNonFolder"]), int(fresh["modifiedIn2026"]),
                int(fresh["modifiedLast90Days"]), int(fresh["modifiedLast365Days"]),
                int(fresh["dormantOverYear"]), int(fresh["dormantBefore2025"]),
            )]
            rows["library_playlist_freshness_years"] = [
                (pos, str(i["year"]), int(i["count"]))
                for pos, i in enumerate(_items(fresh.get("byLastModifiedYear")))
            ]
        pregrowth = _mapping(eco.get("growth"))
        if pregrowth is not None:
            rows["library_playlist_growth_summary"] = [(
                1, int(pregrowth["totalTrackedPlaylists"]),
                int(pregrowth["totalAppendEvents"]), int(pregrowth["totalAppendedItems"]),
            )]
            rows["library_playlist_growth_monthly"] = [
                (str(i["month"]), pos, int(i["appendEvents"]), int(i["itemsAppended"]),
                 int(i["containersUpdated"]), int(i["containersCreated"]),
                 int(i["containersDeleted"]))
                for pos, i in enumerate(_items(pregrowth.get("globalByMonth")))
            ]
            for pos, curve in enumerate(_items(pregrowth.get("playlists"))):
                rows["library_playlist_curves"].append((
                    pos, str(curve["id"]), str(curve["title"]), str(curve["type"]),
                    int(curve["currentCount"]), curve.get("addedDate"),
                    curve.get("lastModifiedDate"), bool(curve["isFavorite"]),
                    bool(curve["isShared"]), int(curve["editCount"]),
                    int(curve["appendEvents"]), int(curve["appendedItems"]),
                    curve.get("firstActivityDate"), curve.get("lastActivityDate"),
                    bool(curve["isActive2026"]),
                ))
                for point_pos, point in enumerate(_items(curve.get("monthlyPoints"))):
                    has_snapshot = point.get("hasSnapshot")
                    rows["library_playlist_curve_points"].append((
                        pos, point_pos, str(point["month"]), int(point["count"]),
                        int(point["delta"]), int(point["edits"]),
                        None if has_snapshot is None else bool(has_snapshot),
                    ))
        chord = _mapping(eco.get("chordMatrix"))
        if chord is not None:
            rows["library_playlist_chord_playlists"] = [
                (pos, str(i["id"]), str(i["title"]), int(i["count"]))
                for pos, i in enumerate(_items(chord.get("playlists")))
            ]
            for row_pos, matrix_row in enumerate(_items(chord.get("matrix"))):
                for col_pos, value in enumerate(_items(matrix_row)):
                    rows["library_playlist_chord_cells"].append(
                        (row_pos, col_pos, int(value))
                    )
        collab = _mapping(eco.get("collaborations"))
        if collab is not None:
            rows["library_playlist_collaboration_summary"] = [(1, int(collab["total"]))]
            rows["library_playlist_collaboration_types"] = [
                (pos, str(i["type"]), int(i["count"]))
                for pos, i in enumerate(_items(collab.get("byType")))
            ]
    health = _mapping(ext.get("health"))
    if health is not None:
        engagement = _mapping(health.get("playActivityEngagement"))
        if engagement is not None:
            rows["library_health_playback_engagement"] = [(
                1, str(engagement["source"]), int(engagement["totalTracks"]),
                int(engagement["playedTracks"]), float(engagement["playedShare"]),
                int(engagement["unplayedTracks"]), float(engagement["unplayedShare"]),
                int(engagement["playedDurationMs"]), int(engagement["unplayedDurationMs"]),
                int(engagement["totalMatchedListenMs"]),
                int(engagement["playedNotTouched180Days"]),
                int(engagement["playedNotTouched365Days"]),
            )]
            rows["library_health_playback_buckets"] = [
                (pos, str(i["label"]), int(i["count"]), float(i["share"]),
                 int(i["durationMs"]))
                for pos, i in enumerate(_items(engagement.get("playBuckets")))
            ]
        meta = _mapping(health.get("libraryMetadataPlayCounts"))
        if meta is not None:
            rows["library_health_metadata_play_counts"] = [(
                1, int(meta["totalRecordedSkips"]), int(meta["tracksWithSkips"]),
                int(meta["skippedWithZeroPlays"]),
            )]
            rows["library_health_metadata_play_buckets"] = [
                (pos, str(i["label"]), int(i["count"]), float(i["share"]))
                for pos, i in enumerate(_items(meta.get("buckets")))
            ]
        rows["library_health_genre_listening"] = [
            (pos, str(i["genre"]), int(i["savedTracks"]), float(i["libraryShare"]),
             int(i["listenMs"]), float(i["listeningShare"]),
             None if i.get("listenToSaveRatio") is None else float(i["listenToSaveRatio"]))
            for pos, i in enumerate(_items(health.get("genreListeningVsLibrary")))
        ]
        rows["library_health_favorites_cumulative"] = [
            (str(i["month"]), pos, int(i["added"]), int(i["cumulative"]))
            for pos, i in enumerate(_items(health.get("favoritesCumulativeByMonth")))
        ]
    devices = _mapping(ext.get("devices"))
    if devices is not None:
        rows["library_devices_summary"] = [(1, int(devices["totalTransactions"]))]
        rows["library_devices_models"] = [
            (pos, str(i["model"]), int(i["count"]), float(i["share"]))
            for pos, i in enumerate(_items(devices.get("byModel")))
        ]
        rows["library_devices_os_versions"] = [
            (pos, str(i["os"]), int(i["count"]), float(i["share"]))
            for pos, i in enumerate(_items(devices.get("byOSVersion")))
        ]
        for month_pos, item in enumerate(_items(devices.get("byMonth"))):
            rows["library_devices_months"].append((month_pos, str(item["month"])))
            counts = _mapping(item.get("counts")) or {}
            for model_pos, (model, count) in enumerate(counts.items()):
                rows["library_devices_month_counts"].append(
                    (month_pos, model_pos, str(model), int(count))
                )
    return rows
def write_extended(connection: Any, extended: Mapping[str, Any] | None) -> None:
    """Replace all extended-section tables on ``connection`` from ``extended``."""
    rows = _extract(extended)
    write_specs(connection, [(name, columns, rows[name]) for name, columns in _SCHEMA])
