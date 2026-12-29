"""Writer ownership for Library Extended staged DuckDB tables.

Contract (#7):
- Core library track membership and matched activity live in SQL views
  (``v_library_membership``, ``v_library_track_activity`` in ``views.sql``).
- All 7 Library Extended chart families (historical playlist reconstruction,
  edit deltas, overlap matrices, age distributions, purge months, genre ratios,
  and device timelines) are Python-computed staged tables written exclusively
  by ``duckdb_library.write_library(connection, report)`` (delegating the
  ``extended`` and detail tables to ``duckdb_library_details``) — never live
  Swift reconstruction.
- ``write_library_extended(connection, extended)`` exposes the extended-only
  entrypoint for v2 cutover (#8/#14) while preserving the full
  ``write_library`` entrypoint until ``LibraryDatabaseReader.swift`` migrates.

Dated per-bucket additions stay separate from reconstructed cumulative growth
(``library_growth_monthly``, only when ``extended.growth`` exists). Playlist
rankings preserve report order as keys; representative playback fields and any
provided ``artworkKey`` are nullable. No file IO or ``duckdb`` import occurs.
"""
from __future__ import annotations
from typing import Any, Mapping

from amstats.storage import duckdb_library_details
from amstats.storage.duckdb_bulk import insert_rows
_DDL = (
    "CREATE OR REPLACE TABLE library_summary (id INTEGER NOT NULL PRIMARY KEY, schema_version INTEGER NOT NULL, through_date VARCHAR, tracks BIGINT NOT NULL, albums BIGINT NOT NULL, artists BIGINT NOT NULL, playlists BIGINT NOT NULL, imported_tracks BIGINT NOT NULL, favorite_playlists BIGINT NOT NULL, favorites BIGINT NOT NULL, tracks_in_playlists BIGINT NOT NULL, tracks_in_no_playlist BIGINT NOT NULL, playlist_only_tracks BIGINT NOT NULL, playlist_item_references BIGINT NOT NULL, playlists_with_items BIGINT NOT NULL)",
    "CREATE OR REPLACE TABLE library_addition_bounds (id INTEGER NOT NULL PRIMARY KEY, earliest_track_added VARCHAR, latest_track_added VARCHAR, earliest_album_added VARCHAR, latest_album_added VARCHAR)",
    "CREATE OR REPLACE TABLE library_additions_yearly (entity VARCHAR NOT NULL, year VARCHAR NOT NULL, position INTEGER NOT NULL, count BIGINT NOT NULL, PRIMARY KEY (entity, year))",
    "CREATE OR REPLACE TABLE library_additions_monthly (entity VARCHAR NOT NULL, month VARCHAR NOT NULL, position INTEGER NOT NULL, count BIGINT NOT NULL, PRIMARY KEY (entity, month))",
    "CREATE OR REPLACE TABLE library_growth_summary (id INTEGER NOT NULL PRIMARY KEY, total_duration_ms BIGINT NOT NULL, total_hours DOUBLE NOT NULL)",
    "CREATE OR REPLACE TABLE library_growth_monthly (month VARCHAR NOT NULL PRIMARY KEY, position INTEGER NOT NULL, added BIGINT NOT NULL, tx_added BIGINT NOT NULL, purged BIGINT NOT NULL, net BIGINT NOT NULL, cumulative_tracks BIGINT NOT NULL, cumulative_duration_ms BIGINT NOT NULL)",
    "CREATE OR REPLACE TABLE library_playlist_summary (id INTEGER NOT NULL PRIMARY KEY, total BIGINT NOT NULL, with_items BIGINT NOT NULL, total_items BIGINT NOT NULL, average_items DOUBLE NOT NULL)",
    "CREATE OR REPLACE TABLE library_playlist_type_counts (type VARCHAR NOT NULL PRIMARY KEY, position INTEGER NOT NULL, count BIGINT NOT NULL)",
    "CREATE OR REPLACE TABLE library_playlist_largest (rank INTEGER NOT NULL PRIMARY KEY, title VARCHAR NOT NULL, track_count BIGINT NOT NULL, added_date VARCHAR, last_played_date VARCHAR, is_favorite BOOLEAN NOT NULL, is_shared BOOLEAN NOT NULL, artwork_key VARCHAR)",
    "CREATE OR REPLACE TABLE library_playlist_recently_added (rank INTEGER NOT NULL PRIMARY KEY, title VARCHAR NOT NULL, added_date VARCHAR NOT NULL, track_count BIGINT NOT NULL, artwork_key VARCHAR)",
    "CREATE OR REPLACE TABLE library_playlist_top_by_play_time (rank INTEGER NOT NULL PRIMARY KEY, title VARCHAR NOT NULL, track_count BIGINT NOT NULL, added_date VARCHAR, last_played_date VARCHAR, is_favorite BOOLEAN NOT NULL, is_shared BOOLEAN NOT NULL, listened_ms BIGINT NOT NULL, representative_song_id VARCHAR, representative_title VARCHAR, representative_artist VARCHAR, artwork_key VARCHAR)",
)
_INSERT_TABLES = (
    "library_summary",
    "library_addition_bounds",
    "library_additions_yearly",
    "library_additions_monthly",
    "library_growth_summary",
    "library_growth_monthly",
    "library_playlist_summary",
    "library_playlist_type_counts",
    "library_playlist_largest",
    "library_playlist_recently_added",
    "library_playlist_top_by_play_time",
)
_EXTRA_SCHEMA = (
    ("library_limitations", "position INTEGER NOT NULL PRIMARY KEY, limitation VARCHAR NOT NULL"),
    ("library_favorites_summary", "id INTEGER NOT NULL PRIMARY KEY, total BIGINT NOT NULL"),
    ("library_favorites_type_counts", "type VARCHAR NOT NULL PRIMARY KEY, position INTEGER NOT NULL, count BIGINT NOT NULL"),
    ("library_favorites_yearly", "year VARCHAR NOT NULL PRIMARY KEY, position INTEGER NOT NULL, count BIGINT NOT NULL"),
    ("library_favorites_monthly", "month VARCHAR NOT NULL PRIMARY KEY, position INTEGER NOT NULL, count BIGINT NOT NULL"),
    ("library_activity_summary", "id INTEGER NOT NULL PRIMARY KEY, first_date VARCHAR, last_date VARCHAR, added_tracks BIGINT NOT NULL, removed_tracks BIGINT NOT NULL, added_playlists BIGINT NOT NULL, removed_playlists BIGINT NOT NULL"),
    ("library_activity_yearly", "year VARCHAR NOT NULL PRIMARY KEY, position INTEGER NOT NULL, activity_events BIGINT NOT NULL, added_tracks BIGINT NOT NULL, removed_tracks BIGINT NOT NULL, added_playlists BIGINT NOT NULL, removed_playlists BIGINT NOT NULL"),
    ("library_activity_monthly", "month VARCHAR NOT NULL PRIMARY KEY, position INTEGER NOT NULL, activity_events BIGINT NOT NULL, added_tracks BIGINT NOT NULL, removed_tracks BIGINT NOT NULL, added_playlists BIGINT NOT NULL, removed_playlists BIGINT NOT NULL"),
    ("library_activity_transaction_types", "type VARCHAR NOT NULL PRIMARY KEY, position INTEGER NOT NULL, count BIGINT NOT NULL"),
    ("library_listening_summary", "id INTEGER NOT NULL PRIMARY KEY, in_library_ms BIGINT NOT NULL, not_in_library_ms BIGINT NOT NULL, in_library_share DOUBLE NOT NULL, library_tracks_played BIGINT NOT NULL, library_tracks_unplayed BIGINT NOT NULL, included_ms BIGINT NOT NULL, ambiguous_ms BIGINT NOT NULL, unmatched_ms BIGINT NOT NULL, included_rows BIGINT NOT NULL, library_matching_rows BIGINT NOT NULL, ambiguous_rows BIGINT NOT NULL, unmatched_rows BIGINT NOT NULL"),
    ("library_listening_top_artists", "rank INTEGER NOT NULL PRIMARY KEY, name VARCHAR NOT NULL, listened_ms BIGINT NOT NULL"),
)
def _extra_rows(report: Mapping[str, Any]) -> dict[str, list[tuple[Any, ...]]]:
    rows: dict[str, list[tuple[Any, ...]]] = {name: [] for name, _ in _EXTRA_SCHEMA}
    limitations = report.get("limitations")
    if isinstance(limitations, list):
        rows["library_limitations"] = [
            (pos, str(text)) for pos, text in enumerate(limitations)
        ]
    favorites = report.get("favorites")
    if isinstance(favorites, Mapping):
        rows["library_favorites_summary"] = [(1, int(favorites["total"]))]
        rows["library_favorites_type_counts"] = [
            (str(i["type"]), pos, int(i["count"]))
            for pos, i in enumerate(favorites.get("byType") or ())
        ]
        rows["library_favorites_yearly"] = [
            (str(i["year"]), pos, int(i["count"]))
            for pos, i in enumerate(favorites.get("byYear") or ())
        ]
        rows["library_favorites_monthly"] = [
            (str(i["month"]), pos, int(i["count"]))
            for pos, i in enumerate(favorites.get("byMonth") or ())
        ]
    activity = report.get("activity")
    if isinstance(activity, Mapping):
        rows["library_activity_summary"] = [(
            1, activity.get("firstDate"), activity.get("lastDate"),
            int(activity["addedTracks"]), int(activity["removedTracks"]),
            int(activity["addedPlaylists"]), int(activity["removedPlaylists"]),
        )]
        rows["library_activity_yearly"] = [
            (str(i["year"]), pos, int(i["activityEvents"]), int(i["addedTracks"]),
             int(i["removedTracks"]), int(i["addedPlaylists"]),
             int(i["removedPlaylists"]))
            for pos, i in enumerate(activity.get("byYear") or ())
        ]
        rows["library_activity_monthly"] = [
            (str(i["month"]), pos, int(i["activityEvents"]), int(i["addedTracks"]),
             int(i["removedTracks"]), int(i["addedPlaylists"]),
             int(i["removedPlaylists"]))
            for pos, i in enumerate(activity.get("byMonth") or ())
        ]
        rows["library_activity_transaction_types"] = [
            (str(i["type"]), pos, int(i["count"]))
            for pos, i in enumerate(activity.get("transactionTypes") or ())
        ]
    listening = report.get("listening")
    if isinstance(listening, Mapping):
        rows["library_listening_summary"] = [(
            1, int(listening["inLibraryMs"]), int(listening["notInLibraryMs"]),
            float(listening["inLibraryShare"]), int(listening["libraryTracksPlayed"]),
            int(listening["libraryTracksUnplayed"]), int(listening["includedMs"]),
            int(listening["ambiguousMs"]), int(listening["unmatchedMs"]),
            int(listening["includedRows"]), int(listening["libraryMatchingRows"]),
            int(listening["ambiguousRows"]), int(listening["unmatchedRows"]),
        )]
        rows["library_listening_top_artists"] = [
            (rank, str(i["name"]), int(i["listenedMs"]))
            for rank, i in enumerate(listening.get("topArtists") or (), start=1)
        ]
    return rows
def _artwork_key(item: Mapping[str, Any]) -> str | None:
    if "artworkKey" in item:
        value = item["artworkKey"]
    elif "artwork_key" in item:
        value = item["artwork_key"]
    else:
        return None
    return None if value is None else str(value)
def _rows(report: Mapping[str, Any]) -> list[list[tuple[Any, ...]]]:
    summary = report["summary"]
    summary_rows = [(
        1, int(report["schemaVersion"]), report.get("throughDate"),
        int(summary["tracks"]), int(summary["albums"]), int(summary["artists"]),
        int(summary["playlists"]), int(summary["importedTracks"]),
        int(summary["favoritePlaylists"]), int(summary["favorites"]),
        int(summary["tracksInPlaylists"]), int(summary["tracksInNoPlaylist"]),
        int(summary["playlistOnlyTracks"]), int(summary["playlistItemReferences"]),
        int(summary["playlistsWithItems"]),
    )]
    additions = report["additions"]
    bounds_rows = [(
        1, additions.get("earliestTrackAdded"), additions.get("latestTrackAdded"),
        additions.get("earliestAlbumAdded"), additions.get("latestAlbumAdded"),
    )]
    yearly_rows: list[tuple[Any, ...]] = []
    monthly_rows: list[tuple[Any, ...]] = []
    for entity, year_key, month_key in (
        ("tracks", "tracksByYear", "tracksByMonth"),
        ("albums", "albumsByYear", "albumsByMonth"),
        ("artists", "artistsByYear", None),
        ("playlists", "playlistsByYear", "playlistsByMonth"),
    ):
        for position, item in enumerate(additions.get(year_key) or ()):
            yearly_rows.append((entity, str(item["year"]), position, int(item["count"])))
        if month_key is not None:
            for position, item in enumerate(additions.get(month_key) or ()):
                monthly_rows.append((entity, str(item["month"]), position, int(item["count"])))
    extended = report.get("extended")
    growth = extended.get("growth") if isinstance(extended, Mapping) else None
    growth_summary_rows: list[tuple[Any, ...]] = []
    growth_monthly_rows: list[tuple[Any, ...]] = []
    if isinstance(growth, Mapping):
        growth_summary_rows.append((
            1, int(growth["totalDurationMs"]), float(growth["totalHours"]),
        ))
        for position, point in enumerate(growth.get("cumulativeByMonth") or ()):
            growth_monthly_rows.append((
                str(point["month"]), position, int(point["added"]),
                int(point["txAdded"]), int(point["purged"]), int(point["net"]),
                int(point["cumulativeTracks"]), int(point["cumulativeDurationMs"]),
            ))
    playlists = report["playlists"]
    playlist_summary_rows = [(
        1, int(playlists["total"]), int(playlists["withItems"]),
        int(playlists["totalItems"]), float(playlists["averageItems"]),
    )]
    type_rows = [
        (str(item["type"]), position, int(item["count"]))
        for position, item in enumerate(playlists.get("byType") or ())
    ]
    largest_rows = [
        (rank, str(item["title"]), int(item["trackCount"]), item.get("addedDate"),
         item.get("lastPlayedDate"), bool(item["isFavorite"]), bool(item["isShared"]),
         _artwork_key(item))
        for rank, item in enumerate(playlists.get("largest") or (), start=1)
    ]
    recent_rows = [
        (rank, str(item["title"]), item["addedDate"], int(item["trackCount"]),
         _artwork_key(item))
        for rank, item in enumerate(playlists.get("recentlyAdded") or (), start=1)
    ]
    playback_rows = [
        (rank, str(item["title"]), int(item["trackCount"]), item.get("addedDate"),
         item.get("lastPlayedDate"), bool(item["isFavorite"]), bool(item["isShared"]),
         int(item["listenedMs"]), item.get("representativeSongID"),
         item.get("representativeTitle"), item.get("representativeArtist"),
         _artwork_key(item))
        for rank, item in enumerate(playlists.get("topByPlayTime") or (), start=1)
    ]
    return [
        summary_rows, bounds_rows, yearly_rows, monthly_rows, growth_summary_rows,
        growth_monthly_rows, playlist_summary_rows, type_rows, largest_rows,
        recent_rows, playback_rows,
    ]
def write_library_extended(connection: Any, extended: Mapping[str, Any] | None) -> None:
    """Single entrypoint for the 7 Python-computed Library Extended chart families."""
    duckdb_library_details.write_extended(connection, extended)


def write_library(connection: Any, report: Mapping[str, Any]) -> None:
    batches = _rows(report)
    extra = _extra_rows(report)
    for statement in _DDL:
        connection.execute(statement)
    for table, batch in zip(_INSERT_TABLES, batches):
        if batch:
            insert_rows(connection, table, batch)
    duckdb_library_details.write_specs(
        connection, [(name, columns, extra[name]) for name, columns in _EXTRA_SCHEMA]
    )
    write_library_extended(connection, report.get("extended"))
