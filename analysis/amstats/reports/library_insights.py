#!/usr/bin/env python3
"""Aggregate library insights computed from the v2 DuckDB snapshot.

All inputs come from v2 facts tables; no export files are re-parsed and no
standalone JSON cache/payload is produced. The payload is written into the
same staged ``library_*`` tables consumed by the macOS Library page.
"""

from __future__ import annotations

import datetime as dt
from collections import Counter, defaultdict
from collections.abc import Mapping
from typing import Any

from amstats.ingestion import library, timestamps
from amstats.reports import library_extended

SCHEMA_VERSION = 1
DEFAULT_TOP_ARTISTS = 10
TOP_LIST_LIMIT = 5
TOP_PLAYTIME_PLAYLIST_LIMIT = 10
KNOWN_TRANSACTION_TYPES = frozenset(
    {
        "addItems",
        "deleteItems",
        "addContainer",
        "addContainers",
        "subscribeToPlaylist",
        "deleteContainer",
        "updateItems",
        "updateContainer",
        "updatePlaylist",
    }
)

parse_datetime = timestamps.parse_datetime
iso_utc = timestamps.iso_utc
date_utc = timestamps.date_utc
normalize_bool = library.normalize_bool


def clean_text(value: Any) -> str:
    return library.clean_display(value)


def sorted_counts(counter: Counter[str], key_name: str) -> list[dict[str, Any]]:
    return [
        {key_name: key, "count": count}
        for key, count in sorted(counter.items(), key=lambda item: (-item[1], item[0]))
    ]


def sorted_key_counts(counter: Counter[str], key_name: str) -> list[dict[str, Any]]:
    return [{key_name: key, "count": counter[key]} for key in sorted(counter)]


def list_len(value: Any) -> int:
    if isinstance(value, (list, tuple)):
        return len(value)
    if isinstance(value, str):
        return len([part for part in value.split(",") if part.strip()])
    return 0


def build_additions(
    tracks: list[dict[str, Any]],
    albums: list[dict[str, Any]],
    artists: list[dict[str, Any]],
    playlists: list[dict[str, Any]],
    limitations: list[str],
) -> dict[str, Any]:
    def collect(
        rows: list[dict[str, Any]],
        field: str,
        label: str,
    ) -> dict[str, Any]:
        years: Counter[str] = Counter()
        months: Counter[str] = Counter()
        parsed_times: list[dt.datetime] = []
        missing = 0
        for row in rows:
            parsed = parse_datetime(row.get(field))
            if parsed is None:
                missing += 1
                continue
            parsed_times.append(parsed)
            years[f"{parsed.year:04d}"] += 1
            months[f"{parsed.year:04d}-{parsed.month:02d}"] += 1
        if missing:
            limitations.append(
                f"{label}: {missing} row(s) had a missing or unparseable date and were omitted from additions timelines."
            )
        return {
            "years": sorted_key_counts(years, "year"),
            "months": sorted_key_counts(months, "month"),
            "earliest": iso_utc(min(parsed_times)) if parsed_times else None,
            "latest": iso_utc(max(parsed_times)) if parsed_times else None,
        }

    track_info = collect(tracks, "Date Added To Library", "Tracks")
    album_info = collect(albums, "Date Created In Library", "Albums")
    artist_info = collect(artists, "Date Created In Library", "Artists")
    playlist_info = collect(playlists, "Added Date", "Playlists")

    return {
        "tracksByYear": track_info["years"],
        "tracksByMonth": track_info["months"],
        "albumsByYear": album_info["years"],
        "albumsByMonth": album_info["months"],
        "artistsByYear": artist_info["years"],
        "playlistsByYear": playlist_info["years"],
        "playlistsByMonth": playlist_info["months"],
        "earliestTrackAdded": track_info["earliest"],
        "latestTrackAdded": track_info["latest"],
        "earliestAlbumAdded": album_info["earliest"],
        "latestAlbumAdded": album_info["latest"],
    }


def build_playlists(
    playlists: list[dict[str, Any]],
    tracks: list[dict[str, Any]],
    limitations: list[str],
    matched_key_ms: dict[tuple[str, str], int] | None = None,
    matched_track_ms: Mapping[Any, int] | None = None,
) -> tuple[dict[str, Any], dict[str, Any]]:
    identifier_map: dict[str, set[int]] = defaultdict(set)
    for index, track in enumerate(tracks):
        for field in (
            "Track Identifier",
            "Apple Music Track Identifier",
            "Purchased Track Identifier",
        ):
            identifier = library.canonical_id(track.get(field))
            if identifier:
                identifier_map[identifier].add(index)

    play_ms_by_key = matched_key_ms or {}
    types: Counter[str] = Counter()
    with_items = 0
    total_items = 0
    referenced: set[int] = set()
    largest_candidates: list[dict[str, Any]] = []
    playtime_candidates: list[dict[str, Any]] = []
    recent_candidates: list[tuple[dt.datetime, str, int, str]] = []
    favorite_playlists = 0
    unresolved_refs = 0

    for playlist in playlists:
        container_type = clean_text(playlist.get("Container Type")) or "unknown"
        types[container_type] += 1
        items = library.playlist_items(playlist)
        if items:
            with_items += 1
        total_items += len(items)
        resolved_indices: list[int] = []
        seen_indices: set[int] = set()
        for item in items:
            hits = identifier_map.get(item)
            if hits:
                referenced.update(hits)
                for hit in sorted(hits):
                    if hit not in seen_indices:
                        seen_indices.add(hit)
                        resolved_indices.append(hit)
            else:
                unresolved_refs += 1
        added = parse_datetime(playlist.get("Added Date"))
        last_played = parse_datetime(playlist.get("Last Played Date"))
        title = clean_text(playlist.get("Title")) or "Untitled"
        is_favorite = normalize_bool(playlist.get("Favorite Status - Playlist"))
        is_shared = normalize_bool(playlist.get("Playlist Is Shared"))
        if is_favorite:
            favorite_playlists += 1
        largest_candidates.append(
            {
                "title": title,
                "trackCount": len(items),
                "addedDate": iso_utc(added),
                "lastPlayedDate": iso_utc(last_played),
                "isFavorite": is_favorite,
                "isShared": is_shared,
                "_titleSort": title.casefold(),
            }
        )
        if container_type.casefold() != "folder" and resolved_indices:
            seen_track_ids: set[Any] = set()
            seen_keys: set[tuple[str, str]] = set()
            listened_ms = 0
            rep_track: dict[str, Any] | None = None
            rep_score: tuple[int, int] = (-1, -1)
            for track_index in resolved_indices:
                track = tracks[track_index]
                if matched_track_ms is not None:
                    track_id = track.get("_track_id")
                    track_ms = (
                        matched_track_ms.get(track_id, 0)
                        if track_id is not None
                        else 0
                    )
                    if track_id is not None and track_id not in seen_track_ids:
                        seen_track_ids.add(track_id)
                        listened_ms += track_ms
                else:
                    title_key = library.normalize_text(track.get("Title"))
                    album_key = library.normalize_text(track.get("Album"))
                    key = (title_key, album_key)
                    track_ms = (
                        play_ms_by_key.get(key, 0)
                        if (title_key and album_key)
                        else 0
                    )
                    if title_key and album_key and key not in seen_keys:
                        seen_keys.add(key)
                        listened_ms += track_ms
                rep_id = library.canonical_id(track.get("Apple Music Track Identifier"))
                has_metadata = bool(
                    rep_id or clean_text(track.get("Title")) or clean_text(track.get("Artist"))
                )
                score = (track_ms, 1 if rep_id else 0)
                if has_metadata and score > rep_score:
                    rep_score = score
                    rep_track = track
            if listened_ms > 0:
                entry: dict[str, Any] = {
                    "title": title,
                    "trackCount": len(items),
                    "addedDate": iso_utc(added),
                    "lastPlayedDate": iso_utc(last_played),
                    "isFavorite": is_favorite,
                    "isShared": is_shared,
                    "listenedMs": listened_ms,
                    "_titleSort": title.casefold(),
                }
                if rep_track is not None:
                    rep_song_id = library.canonical_id(
                        rep_track.get("Apple Music Track Identifier")
                    )
                    rep_title = clean_text(rep_track.get("Title"))
                    rep_artist = clean_text(rep_track.get("Artist"))
                    if rep_song_id:
                        entry["representativeSongID"] = rep_song_id
                    if rep_title:
                        entry["representativeTitle"] = rep_title
                    if rep_artist:
                        entry["representativeArtist"] = rep_artist
                playtime_candidates.append(entry)
        if added is not None:
            recent_candidates.append((added, title.casefold(), len(items), title))

    largest_candidates.sort(
        key=lambda item: (
            -item["trackCount"],
            item["_titleSort"],
            item["addedDate"] or "",
        )
    )
    largest = [
        {key: value for key, value in item.items() if key != "_titleSort"}
        for item in largest_candidates[:TOP_LIST_LIMIT]
    ]
    playtime_candidates.sort(
        key=lambda item: (
            -item["listenedMs"],
            item["_titleSort"],
            item["addedDate"] or "",
        )
    )
    top_by_play_time = [
        {key: value for key, value in item.items() if key != "_titleSort"}
        for item in playtime_candidates[:TOP_PLAYTIME_PLAYLIST_LIMIT]
    ]
    recent_candidates.sort(key=lambda item: (-item[0].timestamp(), item[1], item[3]))
    recently_added = [
        {
            "title": title,
            "addedDate": iso_utc(added),
            "trackCount": count,
        }
        for added, _folded, count, title in recent_candidates[:TOP_LIST_LIMIT]
    ]

    total = len(playlists)
    if unresolved_refs:
        limitations.append(
            f"Playlists: {unresolved_refs} item reference(s) did not resolve to a current library track."
        )
    playlist_only = sum(
        1 for track in tracks if library.is_explicit_true(track.get("Playlist Only Track"))
    )
    summary = {
        "playlistOnlyTracks": playlist_only,
        "favoritePlaylists": favorite_playlists,
        "tracksInPlaylists": len(referenced),
        "tracksInNoPlaylist": max(0, len(tracks) - len(referenced)),
        "playlistsWithItems": with_items,
        "playlistItemReferences": total_items,
    }
    section = {
        "total": total,
        "withItems": with_items,
        "totalItems": total_items,
        "averageItems": round(total_items / total, 4) if total else 0.0,
        "byType": sorted_counts(types, "type"),
        "largest": largest,
        "recentlyAdded": recently_added,
        "topByPlayTime": top_by_play_time,
    }
    return section, summary


def build_favorites(
    rows: list[dict[str, Any]], limitations: list[str]
) -> dict[str, Any]:
    by_type: Counter[str] = Counter()
    by_year: Counter[str] = Counter()
    by_month: Counter[str] = Counter()
    by_preference: Counter[str] = Counter()
    undated = 0
    for row in rows:
        favorite_type = clean_text(row.get("Favorite Type")) or "Unknown"
        preference = clean_text(row.get("Preference")) or "unknown"
        by_type[favorite_type] += 1
        by_preference[preference.upper()] += 1
        parsed = parse_datetime(row.get("Last Modified"))
        if parsed is None:
            undated += 1
        else:
            by_year[f"{parsed.year:04d}"] += 1
            by_month[f"{parsed.year:04d}-{parsed.month:02d}"] += 1
    if undated:
        limitations.append(
            f"Favorites: {undated} row(s) had a missing or unparseable Last Modified date and were omitted from byYear and byMonth."
        )
    return {
        "total": len(rows),
        "byType": sorted_counts(by_type, "type"),
        "byYear": sorted_key_counts(by_year, "year"),
        "byMonth": sorted_key_counts(by_month, "month"),
        "byPreference": sorted_counts(by_preference, "preference"),
    }


def build_activity(
    rows: list[dict[str, Any]], limitations: list[str]
) -> tuple[dict[str, Any], str | None]:
    by_year: dict[str, dict[str, int]] = {}
    by_month: dict[str, dict[str, int]] = {}
    transaction_types: Counter[str] = Counter()
    parsed_dates: list[dt.datetime] = []
    undated = 0
    added_tracks = removed_tracks = added_playlists = removed_playlists = 0

    def empty_bucket() -> dict[str, int]:
        return {
            "activityEvents": 0,
            "addedTracks": 0,
            "removedTracks": 0,
            "addedPlaylists": 0,
            "removedPlaylists": 0,
        }

    for row in rows:
        transaction_type = clean_text(row.get("Transaction Type")) or "unknown"
        transaction_types[transaction_type] += 1
        parsed = parse_datetime(row.get("Transaction Date"))
        if parsed is None:
            undated += 1
            year_key = None
            month_key = None
        else:
            parsed_dates.append(parsed)
            year_key = f"{parsed.year:04d}"
            month_key = f"{parsed.year:04d}-{parsed.month:02d}"
        if year_key is not None:
            by_year.setdefault(year_key, empty_bucket())["activityEvents"] += 1
        if month_key is not None:
            by_month.setdefault(month_key, empty_bucket())["activityEvents"] += 1

        delta = {
            "addedTracks": 0,
            "removedTracks": 0,
            "addedPlaylists": 0,
            "removedPlaylists": 0,
        }
        if transaction_type == "addItems":
            delta["addedTracks"] = list_len(row.get("Tracks")) + list_len(
                row.get("Track Identifiers")
            )
        elif transaction_type == "deleteItems":
            delta["removedTracks"] = list_len(row.get("Track Identifiers")) + list_len(
                row.get("Tracks")
            )
        elif transaction_type == "addContainer":
            delta["addedPlaylists"] = 1
        elif transaction_type == "addContainers":
            delta["addedPlaylists"] = list_len(row.get("Playlists"))
        elif transaction_type == "subscribeToPlaylist":
            delta["addedPlaylists"] = 1
        elif transaction_type == "deleteContainer":
            delta["removedPlaylists"] = 1

        added_tracks += delta["addedTracks"]
        removed_tracks += delta["removedTracks"]
        added_playlists += delta["addedPlaylists"]
        removed_playlists += delta["removedPlaylists"]
        if year_key is not None:
            bucket = by_year[year_key]
            for key, value in delta.items():
                bucket[key] += value
        if month_key is not None:
            bucket = by_month[month_key]
            for key, value in delta.items():
                bucket[key] += value

    if undated:
        limitations.append(
            f"Activity: {undated} transaction(s) had a missing or unparseable date; they are counted in transactionTypes and top-level totals but omitted from byYear/byMonth."
        )
    if added_tracks == 0 and removed_tracks == 0 and rows:
        unrecognized = any(
            transaction_type not in KNOWN_TRANSACTION_TYPES
            for transaction_type in transaction_types
        )
        if unrecognized:
            limitations.append(
                "Activity: track add/remove deltas were not derivable from the observed Transaction Type values; track deltas are zero."
            )

    first_date = date_utc(min(parsed_dates)) if parsed_dates else None
    last_date = date_utc(max(parsed_dates)) if parsed_dates else None
    section = {
        "byYear": [
            {"year": year, **by_year[year]} for year in sorted(by_year)
        ],
        "byMonth": [
            {"month": month, **by_month[month]} for month in sorted(by_month)
        ],
        "firstDate": first_date,
        "lastDate": last_date,
        "transactionTypes": sorted_counts(transaction_types, "type"),
        "addedTracks": added_tracks,
        "removedTracks": removed_tracks,
        "addedPlaylists": added_playlists,
        "removedPlaylists": removed_playlists,
    }
    return section, last_date


_SOURCE_LABELS = {
    "tracks": "Library Tracks archive file",
    "albums": "Library Albums archive file",
    "artists": "Library Artists archive file",
    "playlists": "Library Playlists archive file",
    "imports": "Library Import Tracks archive file",
    "import_playlists": "Library Import Playlists archive file",
    "favorites": "Favorites CSV file",
    "transactions": "Library Activity archive file",
    "activity": "Play Activity CSV file",
}


def _rows(connection: Any, sql: str, params: tuple[Any, ...] = ()) -> list[dict[str, Any]]:
    cursor = connection.execute(sql, params)
    columns = [description[0] for description in cursor.description]
    return [dict(zip(columns, row)) for row in cursor.fetchall()]


def _source_limitations(connection: Any, limitations: list[str]) -> None:
    try:
        rows = _rows(connection, "SELECT source_kind, availability FROM sources ORDER BY source_id")
    except Exception:
        return
    for row in rows:
        availability = row["availability"]
        label = _SOURCE_LABELS.get(row["source_kind"])
        if not label or availability == "available":
            continue
        if availability == "partial":
            message = f"{label} was partially read; related counts may be incomplete."
        elif availability == "unsupported":
            message = f"{label} is unsupported; related counts are zero."
        else:
            message = f"{label} is {availability}; related counts are zero."
        limitations.append(message)


def _tracks(connection: Any) -> list[dict[str, Any]]:
    rows = _rows(
        connection,
        """
        SELECT li.row_id, li.library_ref, li.added_at, li.playlist_only,
               li.release_year, li.file_format, li.purchased, li.compilation,
               li.checked_flag, li.metadata_plays, li.metadata_skips,
               li.track_id, o.title, o.artist, o.album, o.genre, o.duration_ms
        FROM library_items li
        LEFT JOIN observations o ON o.row_id = li.row_id
        WHERE li.item_kind = 'track'
        ORDER BY li.item_id
        """,
    )
    identifiers: dict[int, dict[str, str]] = defaultdict(dict)
    for row in _rows(
        connection,
        """
        SELECT ti.row_id, ti.namespace, ti.external_id
        FROM track_identifiers ti
        JOIN library_items li ON li.row_id = ti.row_id AND li.item_kind = 'track'
        """,
    ):
        identifiers[row["row_id"]][row["namespace"]] = row["external_id"]
    tracks: list[dict[str, Any]] = []
    for row in rows:
        ident = identifiers.get(row["row_id"], {})
        tracks.append(
            {
                "Content Type": "Song",
                "Track Identifier": row["library_ref"] or ident.get("library"),
                "Apple Music Track Identifier": ident.get("apple_music"),
                "Purchased Track Identifier": ident.get("purchased"),
                "Title": row["title"] or "",
                "Artist": row["artist"] or "",
                "Album": row["album"] or "",
                "Genre": row["genre"] or "",
                "Track Duration": row["duration_ms"] or 0,
                "Date Added To Library": row["added_at"],
                "Playlist Only Track": row["playlist_only"],
                "Track Year": row["release_year"],
                "Audio File Extension": row["file_format"],
                "Is Purchased": row["purchased"],
                "Is Part of Compilation": row["compilation"],
                "Is Checked": row["checked_flag"],
                "Track Play Count": row["metadata_plays"],
                "Skip Count": row["metadata_skips"],
                "_track_id": row["track_id"],
            }
        )
    return tracks


def _albums(connection: Any) -> list[dict[str, Any]]:
    return [
        {"Album ID": row["library_ref"], "Date Created In Library": row["added_at"]}
        for row in _rows(
            connection,
            """
            SELECT library_ref, added_at FROM library_items
            WHERE item_kind = 'album' ORDER BY item_id
            """,
        )
    ]


def _artists(connection: Any) -> list[dict[str, Any]]:
    return [
        {"Artist Identifier": row["library_ref"], "Date Created In Library": row["added_at"]}
        for row in _rows(
            connection,
            """
            SELECT library_ref, added_at FROM library_items
            WHERE item_kind = 'artist' ORDER BY item_id
            """,
        )
    ]


def _playlists(connection: Any) -> list[dict[str, Any]]:
    items: dict[int, list[Any]] = defaultdict(list)
    for row in _rows(
        connection,
        """SELECT pi.playlist_id, pi.item_ref
        FROM playlist_items pi JOIN playlists p USING(playlist_id)
        WHERE NOT p.imported
        ORDER BY pi.playlist_id, pi.position""",
    ):
        items[row["playlist_id"]].append(row["item_ref"])
    playlists: list[dict[str, Any]] = []
    for row in _rows(
        connection,
        """
        SELECT playlist_id, playlist_ref, title, container_type, added_at,
               modified_at, last_played_at, favorite, shared, collaboration_type
        FROM playlists WHERE NOT imported ORDER BY playlist_id
        """,
    ):
        playlists.append(
            {
                "Container Identifier": row["playlist_ref"],
                "Title": row["title"],
                "Container Type": row["container_type"],
                "Playlist Item Identifiers": items.get(row["playlist_id"], []),
                "Added Date": row["added_at"],
                "Favorite Status - Playlist": row["favorite"],
                "Playlist Is Shared": row["shared"],
                "Last Played Date": row["last_played_at"],
                "Playlist Items Modified Date": row["modified_at"],
                "Collaboration Type": row["collaboration_type"],
            }
        )
    return playlists


def _favorites(connection: Any) -> list[dict[str, Any]]:
    return [
        {
            "Favorite Type": row["favorite_type"],
            "Preference": row["preference"],
            "Last Modified": row["modified_at"],
            "Item Reference": row["target_ref"],
        }
        for row in _rows(
            connection,
            """
            SELECT favorite_type, preference, modified_at, target_ref
            FROM favorites ORDER BY row_id
            """,
        )
    ]


def _user_agent(row: Mapping[str, Any]) -> str:
    model = row.get("device_model") or "Unknown"
    family = row.get("os_family") or "Unknown"
    version = row.get("os_version")
    if model == "Unknown" and family == "Unknown":
        return ""
    if model == "Internal" or family == "Internal":
        return "Internal"
    parts: list[str] = []
    if model != "Other":
        parts.append(f"model/{model}")
    if family != "Other":
        parts.append(f"{family}/{version}" if version else family)
    return " ".join(parts)


def _activity_rows(connection: Any) -> list[dict[str, Any]]:
    item_rows = _rows(
        connection,
        """
        SELECT ti.transaction_id, ti.operation, ti.position, ti.parent_subrow,
               ti.item_ref, sr.subrow AS child_subrow, o.title
        FROM transaction_items ti
        JOIN source_rows sr ON sr.row_id = ti.row_id
        LEFT JOIN observations o ON o.row_id = ti.row_id
        ORDER BY ti.transaction_id, sr.subrow, ti.position
        """,
    )
    by_tx: dict[int, list[dict[str, Any]]] = defaultdict(list)
    for row in item_rows:
        by_tx[row["transaction_id"]].append(row)
    result: list[dict[str, Any]] = []
    for tx in _rows(
        connection,
        """
        SELECT row_id, playlist_ref, transaction_type, occurred_at,
               device_model, os_family, os_version
        FROM library_transactions ORDER BY row_id
        """,
    ):
        items = by_tx.get(tx["row_id"], [])
        nested: dict[int, list[Any]] = defaultdict(list)
        for item in items:
            if item["operation"] == "playlist_item":
                nested[item["parent_subrow"]].append(item["item_ref"])
        row: dict[str, Any] = {
            "Transaction Type": tx["transaction_type"],
            "Transaction Date": tx["occurred_at"],
            "UserAgent": _user_agent(tx),
        }
        tracks: list[dict[str, Any]] = []
        track_refs: list[Any] = []
        albums: list[dict[str, Any]] = []
        artists: list[dict[str, Any]] = []
        playlist_items: list[dict[str, Any]] = []
        single_playlist: dict[str, Any] | None = None
        appended: list[Any] = []
        modified: list[Any] = []
        for item in items:
            op = item["operation"]
            ref = item["item_ref"]
            if op == "track":
                tracks.append({"Track Identifier": ref})
            elif op == "track_ref":
                track_refs.append(ref)
            elif op == "album":
                albums.append({"Album Identifier": ref})
            elif op == "artist":
                artists.append({"Artist Identifier": ref})
            elif op in ("single_playlist", "playlist"):
                child: dict[str, Any] = {"Container Identifier": ref}
                if item.get("title"):
                    child["Title"] = item["title"]
                child["Playlist Item Identifiers"] = list(
                    nested.get(item["child_subrow"], [])
                )
                if op == "single_playlist":
                    single_playlist = child
                else:
                    playlist_items.append(child)
            elif op == "append":
                appended.append(ref)
            elif op == "modified_container":
                modified.append(ref)
        if tracks:
            row["Tracks"] = tracks
        if track_refs:
            row["Track Identifiers"] = track_refs
        if albums:
            row["Albums"] = albums
        if artists:
            row["Artists"] = artists
        if single_playlist is not None:
            row["Playlist"] = single_playlist
        if playlist_items:
            row["Playlists"] = playlist_items
        if appended:
            row["Playlist Identifier"] = tx["playlist_ref"]
            row["Playlist Item Identifiers Appended"] = appended
        if modified:
            row["Modified Container Identifiers"] = modified
        result.append(row)
    return result


def _build_listening(
    connection: Any,
    tracks: list[dict[str, Any]],
    top_n: int,
) -> tuple[dict[str, Any], dict[str, Any]]:
    event_rows = connection.execute(
        """
        SELECT duration_ms, local_start, library_match,
               track_id, resolved_artist, resolved_genre
        FROM activity_events
        ORDER BY event_id
        """
    ).fetchall()
    by_track_id: dict[Any, list[int]] = defaultdict(list)
    for index, track in enumerate(tracks):
        if track.get("_track_id") is not None:
            by_track_id[track["_track_id"]].append(index)

    in_library_ms = ambiguous_ms = unmatched_ms = 0
    included_rows = library_matching_rows = ambiguous_rows = unmatched_rows = 0
    played_indices: set[int] = set()
    artist_ms: Counter[str] = Counter()
    artist_display: dict[str, str] = {}
    matched_track_ms: Counter[Any] = Counter()
    latest_date: str | None = None
    play_counts = [0] * len(tracks)
    play_ms = [0] * len(tracks)
    last_played: list[str | None] = [None] * len(tracks)
    genre_listen_ms: Counter[str] = Counter()
    track_genres = [clean_text(t.get("Genre")) or "Unknown" for t in tracks]

    for duration_raw, local_start, membership, track_id, resolved_artist, resolved_genre in event_rows:
        duration = int(duration_raw or 0)
        included_rows += 1
        local_date = local_start.date().isoformat() if local_start else None
        if local_date and (latest_date is None or local_date > latest_date):
            latest_date = local_date
        matched_indices = by_track_id.get(track_id, []) if track_id is not None else []
        if membership in ("unique", "shared") and matched_indices:
            in_library_ms += duration
            library_matching_rows += 1
            matched_track_ms[track_id] += duration
            played_indices.update(matched_indices)
            artist = clean_text(resolved_artist)
            if not artist:
                if len(matched_indices) == 1:
                    artist = clean_text(tracks[matched_indices[0]].get("Artist"))
                else:
                    candidate_artists = {
                        cleaned
                        for idx in matched_indices
                        if (cleaned := clean_text(tracks[idx].get("Artist")))
                    }
                    if len(candidate_artists) == 1:
                        artist = next(iter(candidate_artists))
            if artist:
                key = library.normalize_text(artist)
                artist_ms[key] += duration
                artist_display[key] = artist

            date_str = local_date or ""
            if len(matched_indices) == 1:
                idx = matched_indices[0]
                play_counts[idx] += 1
                play_ms[idx] += duration
                if date_str and (last_played[idx] is None or date_str > last_played[idx]):
                    last_played[idx] = date_str
                genre = clean_text(resolved_genre) or track_genres[idx]
                genre_listen_ms[genre] += duration
            else:
                share, rem = divmod(duration, len(matched_indices))
                for offset, idx in enumerate(matched_indices):
                    play_counts[idx] += 1
                    play_ms[idx] += share + (1 if offset < rem else 0)
                    if date_str and (last_played[idx] is None or date_str > last_played[idx]):
                        last_played[idx] = date_str
                genre = clean_text(resolved_genre)
                if not genre:
                    genres = {track_genres[i] for i in matched_indices}
                    genre = next(iter(genres)) if len(genres) == 1 else "Unknown"
                genre_listen_ms[genre] += duration
        elif membership == "ambiguous":
            ambiguous_ms += duration
            ambiguous_rows += 1
        else:
            unmatched_ms += duration
            unmatched_rows += 1

    not_in_library_ms = ambiguous_ms + unmatched_ms
    included_ms = in_library_ms + not_in_library_ms
    top_artists = [
        {"name": artist_display.get(key, "Unknown"), "listenedMs": value}
        for key, value in sorted(
            artist_ms.items(),
            key=lambda item: (-item[1], artist_display.get(item[0], "Unknown").casefold()),
        )
    ][: max(0, top_n)]
    unplayed = max(0, len(tracks) - len(played_indices))
    listening = {
        "inLibraryMs": in_library_ms,
        "notInLibraryMs": not_in_library_ms,
        "inLibraryShare": round(in_library_ms / included_ms, 4) if included_ms else 0.0,
        "topArtists": top_artists,
        "libraryTracksPlayed": len(played_indices),
        "libraryTracksUnplayed": unplayed,
        "includedMs": included_ms,
        "ambiguousMs": ambiguous_ms,
        "unmatchedMs": unmatched_ms,
        "includedRows": included_rows,
        "libraryMatchingRows": library_matching_rows,
        "ambiguousRows": ambiguous_rows,
        "unmatchedRows": unmatched_rows,
    }
    meta = {
        "latestDate": latest_date,
        "matchedTrackMs": dict(matched_track_ms),
        "engagement": {
            "playCounts": play_counts,
            "playMs": play_ms,
            "lastPlayed": last_played,
            "genreListenMs": dict(genre_listen_ms),
        },
    }
    return listening, meta


def build_insights(
    connection: Any,
    top_artists: int = DEFAULT_TOP_ARTISTS,
) -> dict[str, Any]:
    """Build the Library Insights payload from an open v2 DuckDB connection."""
    limitations: list[str] = []
    _source_limitations(connection, limitations)
    tracks = _tracks(connection)
    albums = _albums(connection)
    artists = _artists(connection)
    playlists = _playlists(connection)
    activity_rows = _activity_rows(connection)
    favorites_rows = _favorites(connection)
    imported_tracks = int(
        connection.execute(
            "SELECT COUNT(*) FROM library_items WHERE item_kind = 'import_track'"
        ).fetchone()[0]
    )

    additions = build_additions(tracks, albums, artists, playlists, limitations)
    favorites = build_favorites(favorites_rows, limitations)
    activity, activity_last_date = build_activity(activity_rows, limitations)
    listening, listening_meta = _build_listening(connection, tracks, top_artists)
    playlists_section, playlist_summary = build_playlists(
        playlists,
        tracks,
        limitations,
        matched_track_ms=listening_meta.get("matchedTrackMs"),
    )

    through_candidates = [
        value
        for value in (listening_meta.get("latestDate"), activity_last_date)
        if value
    ]
    through_date = max(through_candidates) if through_candidates else None

    limitations.append(
        "throughDate is the maximum of included listening local dates and library activity UTC transaction dates."
    )
    limitations.append(
        "Additions use Date Added To Library for tracks, Date Created In Library for albums/artists, and Added Date for playlists, bucketed by UTC year and month; missing dates are omitted."
    )
    limitations.append(
        "Playlist item references resolve against current Track Identifier, Apple Music Track Identifier, or Purchased Track Identifier; raw references include duplicates and unresolved entries."
    )
    limitations.append(
        "playlists.topByPlayTime sums matched (unique or shared) Play Activity duration for deduplicated tracks currently in each non-folder playlist; Play Activity does not record which playlist initiated playback."
    )
    limitations.append(
        "playlistOnlyTracks counts the Playlist Only Track flag independently of current playlist membership; favoritePlaylists counts playlists with Favorite Status - Playlist true."
    )
    limitations.append(
        "Activity maps addItems Tracks entries to addedTracks, deleteItems Track Identifiers to removedTracks, addContainer/addContainers/subscribeToPlaylist to addedPlaylists, and deleteContainer to removedPlaylists; other transaction types contribute only to activityEvents and transactionTypes."
    )

    summary = {
        "tracks": len(tracks),
        "albums": len(albums),
        "artists": len(artists),
        "playlists": len(playlists),
        "importedTracks": imported_tracks,
        "favoritePlaylists": playlist_summary["favoritePlaylists"],
        "favorites": favorites["total"],
        "tracksInPlaylists": playlist_summary["tracksInPlaylists"],
        "tracksInNoPlaylist": playlist_summary["tracksInNoPlaylist"],
        "playlistOnlyTracks": playlist_summary["playlistOnlyTracks"],
        "playlistItemReferences": playlist_summary["playlistItemReferences"],
        "playlistsWithItems": playlist_summary["playlistsWithItems"],
    }
    extended = library_extended.build_extended_insights(
        tracks=tracks,
        playlists=playlists,
        activity_rows=activity_rows,
        favorites_section=favorites,
        parse_dt=parse_datetime,
        through_date_str=through_date,
        play_activity_summary={"engagement": listening_meta["engagement"]},
    )
    engagement = extended.get("health", {}).get("playActivityEngagement")
    if isinstance(engagement, dict):
        engagement["source"] = "v2_activity_events_track_match"
    return {
        "schemaVersion": SCHEMA_VERSION,
        "throughDate": through_date,
        "summary": summary,
        "additions": additions,
        "playlists": playlists_section,
        "favorites": favorites,
        "activity": activity,
        "listening": listening,
        "extended": extended,
        "limitations": limitations,
    }


def write_library_staged(connection: Any, _report: Mapping[str, Any] | None = None) -> None:
    """Compute Library Insights from v2 tables and write the staged library_* tables."""
    from amstats.storage import duckdb_bulk, duckdb_library

    report = build_insights(connection)
    duckdb_library.write_library(connection, report)
    connection.execute(
        "INSERT OR REPLACE INTO metadata (key, value) "
        "VALUES ('library_playback_available', ?)",
        ["1" if (report.get("playlists") or {}).get("topByPlayTime") is not None else "0"],
    )
    connection.execute(
        "CREATE OR REPLACE TABLE library_stream_months "
        "(position INTEGER PRIMARY KEY, month VARCHAR NOT NULL)"
    )
    growth = (report.get("extended") or {}).get("growth") or {}
    months = (growth.get("genreStreamgraph") or {}).get("months") or []
    if months:
        duckdb_bulk.insert_rows(
            connection,
            "library_stream_months",
            [(index, str(point["month"])) for index, point in enumerate(months)],
        )
