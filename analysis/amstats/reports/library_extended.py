#!/usr/bin/env python3
"""Extended aggregate library analytics for the Library Analysis page.

Computes deep, bare-data metrics (playlist growth curves, pairwise playlist
overlap chord matrix, cumulative growth/churn by month and genre streamgraph,
release-decade & age composition, true Play Activity engagement vs. dust,
genre save-vs-play ratios, and curation devices) as an additive ``extended``
object attached to ``library_insights.json``.

Privacy: writes no stdout row details and stores only private aggregate data
inside the 0600 ``library_insights.json`` output written by ``library_insights.py``.
"""

from __future__ import annotations

import csv
import datetime as dt
import re
from collections import Counter, defaultdict
from collections.abc import Mapping
from pathlib import Path
from typing import Any, Callable

from amstats.ingestion import library, timestamps

TOP_GENRES_STREAMGRAPH = 7
TOP_CHORD_PLAYLISTS = 12
TOP_SAVED_ARTISTS = 50
TOP_SAVED_ALBUMS = 30
TOP_PEAK_DAYS = 15
TOP_PEAK_PURGE_MONTHS = 10

_IOS_RE = re.compile(r"iOS/([0-9.]+)")
_MACOS_RE = re.compile(r"macOS/([0-9.]+)")
_MODEL_RE = re.compile(r"model/([A-Za-z0-9,._-]+)")


def _month_of(parsed: dt.datetime | None) -> str | None:
    return parsed.strftime("%Y-%m") if parsed is not None else None


def _date_of(parsed: dt.datetime | None) -> str | None:
    return parsed.date().isoformat() if parsed is not None else None


def _int_or_zero(value: Any) -> int:
    if isinstance(value, bool):
        return 0
    if isinstance(value, int):
        return max(0, value)
    if isinstance(value, float):
        return max(0, int(value))
    if isinstance(value, str):
        text = value.strip()
        if text.isascii() and text.isdigit():
            return int(text)
    return 0


def _truthy(value: Any) -> bool:
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return value != 0
    if isinstance(value, str):
        return value.strip().lower() in ("true", "1", "yes")
    return False


def _share(part: int, total: int) -> float:
    return round(part / total, 6) if total > 0 else 0.0


def _decade_label(year: int) -> str:
    return f"{(year // 10) * 10}s"


def _parse_user_agent(ua: Any) -> tuple[str, str]:
    text = str(ua or "").strip()
    if not text:
        return "Unknown", "Unknown"
    if text.startswith("Internal"):
        return "Internal", "Internal"
    model_match = _MODEL_RE.search(text)
    model = model_match.group(1) if model_match else "Other"
    ios_match = _IOS_RE.search(text)
    macos_match = _MACOS_RE.search(text)
    if ios_match:
        os_label = f"iOS {ios_match.group(1)}"
    elif macos_match:
        os_label = f"macOS {macos_match.group(1)}"
    else:
        os_label = "Other"
    return model, os_label


def _track_ids_of(row: dict[str, Any]) -> list[str]:
    out: list[str] = []
    for key in (
        "Track Identifier",
        "Apple Music Track Identifier",
        "Purchased Track Identifier",
    ):
        cid = library.canonical_id(row.get(key))
        if cid:
            out.append(cid)
    return out


def _build_play_activity_engagement(
    play_activity_path: Path,
    tracks: list[dict[str, Any]],
    latest_ref_date: dt.date | None,
    *,
    precomputed: Mapping[str, Any] | None = None,
) -> tuple[dict[str, Any], Counter[str]]:
    missing = object()
    clean_cache: dict[Any, str] = {}
    norm_cache: dict[Any, str] = {}
    normalize_text = library.normalize_text
    clean_display = library.clean_display

    def _cache_get(cache: dict[Any, str], value: Any, fn: Callable[[Any], str]) -> str:
        if type(value) not in (str, type(None), int, float, bool):
            return fn(value)
        cached = cache.get(value, missing)
        if cached is missing:
            cached = fn(value)
            cache[value] = cached
        return cached

    def norm(value: Any) -> str:
        return _cache_get(norm_cache, value, normalize_text)

    def clean(value: Any) -> str:
        return _cache_get(clean_cache, value, clean_display)

    key_to_indices: dict[tuple[str, str], list[int]] = defaultdict(list)
    track_genres: list[str] = []
    track_durations: list[int] = []
    for idx, t in enumerate(tracks):
        title = norm(t.get("Title"))
        album = norm(t.get("Album"))
        genre = clean(t.get("Genre")) or "Unknown"
        dur = _int_or_zero(t.get("Track Duration"))
        track_genres.append(genre)
        track_durations.append(dur)
        if title and album:
            key_to_indices[(title, album)].append(idx)

    play_counts: list[int] | None = None
    play_ms: list[int] | None = None
    last_played: list[str | None] | None = None
    genre_listen_ms: Counter[str] = Counter()
    if precomputed is not None:
        raw_counts = precomputed.get("playCounts") or []
        raw_ms = precomputed.get("playMs") or []
        raw_last = precomputed.get("lastPlayed") or []
        raw_genres = precomputed.get("genreListenMs") or {}
        if (
            isinstance(raw_genres, Mapping)
            and len(raw_counts) == len(tracks)
            and len(raw_ms) == len(tracks)
            and len(raw_last) == len(tracks)
        ):
            play_counts = list(raw_counts)
            play_ms = list(raw_ms)
            last_played = list(raw_last)
            genre_listen_ms = Counter(
                {str(key): int(value) for key, value in raw_genres.items()}
            )

    if play_counts is None or play_ms is None or last_played is None:
        play_counts = [0] * len(tracks)
        play_ms = [0] * len(tracks)
        last_played = [None] * len(tracks)
        genre_listen_ms = Counter()
        if play_activity_path.is_file():
            with play_activity_path.open(
                "r", encoding="utf-8-sig", newline=""
            ) as handle:
                reader = csv.reader(handle)
                try:
                    header = next(reader)
                except StopIteration:
                    header = None
                if header is not None:
                    column_index = {
                        name: index for index, name in enumerate(header)
                    }
                    needed = (
                        "Event Type",
                        "Media Type",
                        "Play Duration Milliseconds",
                        "Song Name",
                        "Album Name",
                        "Event Start Timestamp",
                        "UTC Offset In Seconds",
                    )
                    indices = [column_index.get(name) for name in needed]
                    all_present = all(index is not None for index in indices)
                    if all_present:
                        i0, i1, i2, i3, i4, i5, i6 = indices  # type: ignore[misc]
                        max_index = max(i0, i1, i2, i3, i4, i5, i6)
                    else:
                        i0 = i1 = i2 = i3 = i4 = i5 = i6 = None
                        max_index = -1
                    for raw in reader:
                        if not raw:
                            continue
                        if all_present:
                            if len(raw) <= max_index:
                                raw = raw + [""] * (max_index + 1 - len(raw))
                            event_raw = raw[i0]
                            media_raw = raw[i1]
                            duration_raw = raw[i2]
                            song_raw = raw[i3]
                            album_raw = raw[i4]
                            timestamp_raw = raw[i5]
                            offset_raw = raw[i6]
                        else:
                            length = len(raw)
                            event_raw = (
                                raw[i0]
                                if i0 is not None and i0 < length
                                else ""
                            )
                            media_raw = (
                                raw[i1]
                                if i1 is not None and i1 < length
                                else ""
                            )
                            duration_raw = (
                                raw[i2]
                                if i2 is not None and i2 < length
                                else ""
                            )
                            song_raw = (
                                raw[i3]
                                if i3 is not None and i3 < length
                                else ""
                            )
                            album_raw = (
                                raw[i4]
                                if i4 is not None and i4 < length
                                else ""
                            )
                            timestamp_raw = (
                                raw[i5]
                                if i5 is not None and i5 < length
                                else ""
                            )
                            offset_raw = (
                                raw[i6]
                                if i6 is not None and i6 < length
                                else ""
                            )
                        if event_raw.strip() != "PLAY_END":
                            continue
                        if media_raw.strip() != "AUDIO":
                            continue
                        dur_text = duration_raw.strip()
                        if not dur_text or not dur_text.isascii() or not dur_text.isdigit():
                            continue
                        ms = int(dur_text)
                        if ms <= 0:
                            continue
                        title = norm(song_raw)
                        album = norm(album_raw)
                        if not title or not album:
                            continue
                        matches = key_to_indices.get((title, album))
                        if not matches:
                            continue
                        local_dt, _ = timestamps.parse_local_event_start(
                            timestamp_raw, offset_raw
                        )
                        date_str = local_dt.date().isoformat() if local_dt is not None else ""
                        if len(matches) == 1:
                            ti = matches[0]
                            play_counts[ti] += 1
                            play_ms[ti] += ms
                            if date_str and (
                                last_played[ti] is None
                                or date_str > last_played[ti]
                            ):
                                last_played[ti] = date_str
                            genre_listen_ms[track_genres[ti]] += ms
                        else:
                            genres = {track_genres[ti] for ti in matches}
                            if len(genres) == 1:
                                genre_listen_ms[next(iter(genres))] += ms
                            share, rem = divmod(ms, len(matches))
                            for offset, ti in enumerate(matches):
                                play_ms[ti] += share + (1 if offset < rem else 0)
                                if date_str and (
                                    last_played[ti] is None
                                    or date_str > last_played[ti]
                                ):
                                    last_played[ti] = date_str

    labels = (
        "0 plays",
        "1 play",
        "2-5 plays",
        "6-20 plays",
        "21-50 plays",
        "51+ plays",
    )
    bucket_counts = [0] * len(labels)
    bucket_durations = [0] * len(labels)
    played = 0
    played_dur = 0
    unplayed_dur = 0
    total_matched_ms = 0
    for i, count in enumerate(play_counts):
        duration = track_durations[i]
        total_matched_ms += play_ms[i]
        if count == 0:
            bucket = 0
            unplayed_dur += duration
        elif count == 1:
            bucket = 1
            played += 1
            played_dur += duration
        elif count <= 5:
            bucket = 2
            played += 1
            played_dur += duration
        elif count <= 20:
            bucket = 3
            played += 1
            played_dur += duration
        elif count <= 50:
            bucket = 4
            played += 1
            played_dur += duration
        else:
            bucket = 5
            played += 1
            played_dur += duration
        bucket_counts[bucket] += 1
        bucket_durations[bucket] += duration
    total = len(tracks)
    buckets = [
        {
            "label": labels[index],
            "count": bucket_counts[index],
            "share": _share(bucket_counts[index], total),
            "durationMs": bucket_durations[index],
        }
        for index in range(len(labels))
    ]
    unplayed = total - played

    stale_180 = 0
    stale_365 = 0
    if latest_ref_date is not None:
        for i, lp in enumerate(last_played):
            if lp and play_counts[i] > 0:
                try:
                    age = (latest_ref_date - dt.date.fromisoformat(lp)).days
                    if age >= 180:
                        stale_180 += 1
                    if age >= 365:
                        stale_365 += 1
                except ValueError:
                    pass

    return (
        {
            "source": "play_activity_exact_title_album",
            "totalTracks": total,
            "playedTracks": played,
            "playedShare": _share(played, total),
            "unplayedTracks": unplayed,
            "unplayedShare": _share(unplayed, total),
            "playedDurationMs": played_dur,
            "unplayedDurationMs": unplayed_dur,
            "totalMatchedListenMs": total_matched_ms,
            "playBuckets": buckets,
            "playedNotTouched180Days": stale_180,
            "playedNotTouched365Days": stale_365,
        },
        genre_listen_ms,
    )


def _build_playlist_ecosystem(
    playlists: list[dict[str, Any]],
    activity_rows: list[dict[str, Any]],
    parse_dt: Callable[[Any], dt.datetime | None],
    through_date: dt.date | None,
) -> dict[str, Any]:
    non_folders = [
        p for p in playlists if isinstance(p, dict) and p.get("Container Type") != "Folder"
    ]
    pid_to_meta: dict[str, dict[str, Any]] = {}
    membership: Counter[str] = Counter()
    pl_item_sets: dict[str, set[str]] = {}
    mod_by_year: Counter[str] = Counter()
    mod_2026 = 0
    mod_90 = 0
    mod_365 = 0
    dormant_over_year = 0
    dormant_before_2025 = 0

    active_year = through_date.year if through_date is not None else None
    dormant_before_year = (active_year - 1) if active_year is not None else None
    for idx, p in enumerate(non_folders):
        raw_pid = library.canonical_id(p.get("Container Identifier"))
        pid = raw_pid or ""
        map_key = raw_pid or f"__missing_{idx}"
        title = library.clean_display(p.get("Title")) or "Untitled"
        ctype = library.clean_display(p.get("Container Type")) or "Playlist"
        raw_items = p.get("Playlist Item Identifiers") or []
        item_ids = {
            cid for item in (raw_items if isinstance(raw_items, list) else [])
            if (cid := library.canonical_id(item))
        }
        pl_item_sets[map_key] = item_ids
        for tid in item_ids:
            membership[tid] += 1
        added_dt = parse_dt(p.get("Added Date"))
        mod_dt = parse_dt(p.get("Playlist Items Modified Date")) or parse_dt(
            p.get("Name or Description Modified Date")
        )
        if mod_dt is not None:
            yr = str(mod_dt.year)
            mod_by_year[yr] += 1
            if active_year is not None and mod_dt.year >= active_year:
                mod_2026 += 1
            if dormant_before_year is not None and mod_dt.year < dormant_before_year:
                dormant_before_2025 += 1
            if through_date is not None:
                age = (through_date - mod_dt.date()).days
                if age <= 90:
                    mod_90 += 1
                if age <= 365:
                    mod_365 += 1
                else:
                    dormant_over_year += 1
        pid_to_meta[map_key] = {
            "id": pid,
            "title": title,
            "type": ctype,
            "currentCount": len(raw_items) if isinstance(raw_items, list) else 0,
            "addedDate": _date_of(added_dt),
            "lastModifiedDate": _date_of(mod_dt),
            "isFavorite": _truthy(p.get("Favorite Status - Playlist")),
            "isShared": _truthy(p.get("Playlist Is Shared")),
        }

    unique_in_pl = len(membership)
    dist_counts = Counter()
    for cnt in membership.values():
        key = str(cnt) if cnt <= 4 else "5+"
        dist_counts[key] += 1
    in_two_plus = sum(1 for c in membership.values() if c >= 2)
    in_three_plus = sum(1 for c in membership.values() if c >= 3)

    pl_events: dict[str, list[tuple[str, str, int, int]]] = defaultdict(list)
    pl_stats: dict[str, dict[str, Any]] = defaultdict(
        lambda: {"edits": 0, "appendEvents": 0, "appendedItems": 0, "first": None, "last": None}
    )
    global_by_month: dict[str, dict[str, int]] = defaultdict(
        lambda: {
            "appendEvents": 0,
            "itemsAppended": 0,
            "containersUpdated": 0,
            "containersCreated": 0,
            "containersDeleted": 0,
        }
    )
    collab_counts: Counter[str] = Counter()

    sorted_activity = sorted(
        ((parse_dt(row.get("Transaction Date")), row)
         for row in activity_rows if isinstance(row, dict)),
        key=lambda event: (event[0] is None, event[0]),
    )
    for tx_dt, row in sorted_activity:
        ttype = library.clean_display(row.get("Transaction Type")) or ""
        if "Collaboration" in ttype:
            collab_counts[ttype] += 1
        if tx_dt is None:
            continue
        date_iso = tx_dt.date().isoformat()
        month = date_iso[:7]
        gm = global_by_month[month]
        if ttype == "appendContainerItems":
            pid = library.canonical_id(row.get("Playlist Identifier")) or ""
            items = row.get("Playlist Item Identifiers Appended")
            n = len(items) if isinstance(items, list) else 0
            gm["appendEvents"] += 1
            gm["itemsAppended"] += n
            if pid and isinstance(items, list):
                pl_events[pid].append((date_iso, "append", n, 1))
                st = pl_stats[pid]
                st["edits"] += 1
                st["appendEvents"] += 1
                st["appendedItems"] += n
                st["first"] = min(st["first"], date_iso) if st["first"] else date_iso
                st["last"] = max(st["last"], date_iso) if st["last"] else date_iso
        elif ttype == "updateContainer":
            gm["containersUpdated"] += 1
            pl_obj = row.get("Playlist")
            if isinstance(pl_obj, dict):
                pid = library.canonical_id(pl_obj.get("Container Identifier")) or ""
                items = pl_obj.get("Playlist Item Identifiers")
                if pid and isinstance(items, list):
                    pl_events[pid].append((date_iso, "snapshot", len(items), 1))
                    st = pl_stats[pid]
                    st["edits"] += 1
                    st["first"] = min(st["first"], date_iso) if st["first"] else date_iso
                    st["last"] = max(st["last"], date_iso) if st["last"] else date_iso
        elif ttype in ("addContainer", "addContainers", "subscribeToPlaylist"):
            gm["containersCreated"] += 1
        elif ttype == "deleteContainer":
            gm["containersDeleted"] += 1

    curves: list[dict[str, Any]] = []
    curve_keys: list[str] = []
    active_year_prefix = f"{active_year:04d}" if active_year is not None else None
    for map_key, meta in pid_to_meta.items():
        evs = pl_events.get(map_key) or []
        st = pl_stats.get(map_key)
        if not evs and meta["currentCount"] == 0:
            continue
        # Walk chronological events maintaining running track count per month.
        running = 0
        # Before the first snapshot we know only how many items were appended.
        # The current size cannot be backdated to the playlist's creation.
        has_snapshot = False
        month_end: dict[str, tuple[int, bool]] = {}
        month_edits: Counter[str] = Counter()
        for date_iso, kind, value, inc in evs:
            month = date_iso[:7]
            if kind == "snapshot":
                has_snapshot = True
                running = value
            else:
                running += value
            month_end[month] = (running, has_snapshot)
            month_edits[month] += inc
        monthly_points = []
        prev, prev_known = 0, False
        for m in sorted(month_end):
            cnt, known = month_end[m]
            monthly_points.append(
                {
                    "month": m,
                    "count": cnt,
                    "delta": cnt - prev if known == prev_known else 0,
                    "edits": month_edits[m],
                    "hasSnapshot": known,
                }
            )
            prev, prev_known = cnt, known
        curves.append(
            {
                **meta,
                "editCount": st["edits"] if st else 0,
                "appendEvents": st["appendEvents"] if st else 0,
                "appendedItems": st["appendedItems"] if st else 0,
                "firstActivityDate": st["first"] if st else meta["addedDate"],
                "lastActivityDate": st["last"] if st else meta["lastModifiedDate"],
                "isActive2026": bool(
                    active_year_prefix
                    and meta["lastModifiedDate"]
                    and meta["lastModifiedDate"].startswith(active_year_prefix)
                ),
                "monthlyPoints": monthly_points,
            }
        )
        curve_keys.append(map_key)
    order = sorted(
        range(len(curves)),
        key=lambda i: (-curves[i]["currentCount"], -curves[i]["editCount"], curves[i]["title"]),
    )
    curves = [curves[i] for i in order]
    curve_keys = [curve_keys[i] for i in order]

    chord_indices = [i for i, c in enumerate(curves) if c["currentCount"] > 0][:TOP_CHORD_PLAYLISTS]
    chord_targets = [curves[i] for i in chord_indices]
    chord_sets = [pl_item_sets.get(curve_keys[i], set()) for i in chord_indices]
    matrix: list[list[int]] = []
    for set_a in chord_sets:
        row_vals = []
        for set_b in chord_sets:
            if set_a is set_b:
                row_vals.append(len(set_a))
            else:
                row_vals.append(len(set_a & set_b))
        matrix.append(row_vals)

    return {
        "overlap": {
            "uniqueTracksInPlaylists": unique_in_pl,
            "inTwoPlusPlaylists": in_two_plus,
            "inTwoPlusShare": _share(in_two_plus, unique_in_pl),
            "inThreePlusPlaylists": in_three_plus,
            "maxPlaylistsPerTrack": max(membership.values()) if membership else 0,
            "distribution": [
                {"playlists": k, "count": dist_counts.get(k, 0)}
                for k in ("1", "2", "3", "4", "5+")
            ],
        },
        "freshness": {
            "totalNonFolder": len(non_folders),
            "modifiedIn2026": mod_2026,
            "modifiedLast90Days": mod_90,
            "modifiedLast365Days": mod_365,
            "dormantOverYear": dormant_over_year,
            "dormantBefore2025": dormant_before_2025,
            "byLastModifiedYear": [
                {"year": y, "count": c} for y, c in sorted(mod_by_year.items())
            ],
        },
        "growth": {
            "totalTrackedPlaylists": sum(1 for c in curves if c["editCount"] > 0),
            "totalAppendEvents": sum(v["appendEvents"] for v in global_by_month.values()),
            "totalAppendedItems": sum(v["itemsAppended"] for v in global_by_month.values()),
            "globalByMonth": [
                {"month": m, **vals} for m, vals in sorted(global_by_month.items())
            ],
            "playlists": curves,
        },
        "chordMatrix": {
            "playlists": [
                {"id": c["id"], "title": c["title"], "count": c["currentCount"]}
                for c in chord_targets
            ],
            "matrix": matrix,
        },
        "collaborations": {
            "total": sum(collab_counts.values()),
            "byType": [{"type": k, "count": v} for k, v in sorted(collab_counts.items())],
        },
    }


def build_extended_insights(
    *,
    tracks: list[dict[str, Any]],
    playlists: list[dict[str, Any]],
    activity_rows: list[dict[str, Any]],
    favorites_section: dict[str, Any],
    play_activity_path: Path,
    parse_dt: Callable[[Any], dt.datetime | None],
    through_date_str: str | None,
    play_activity_summary: Mapping[str, Any] | None = None,
) -> dict[str, Any]:
    total_tracks = len(tracks)
    through_date = None
    if through_date_str:
        try:
            through_date = dt.date.fromisoformat(through_date_str[:10])
        except ValueError:
            through_date = None
    clean_missing = object()
    clean_cache: dict[Any, str] = {}

    def clean(value: Any) -> str:
        if type(value) not in (str, type(None), int, float, bool):
            return library.clean_display(value)
        cached = clean_cache.get(value, clean_missing)
        if cached is clean_missing:
            cached = library.clean_display(value)
            clean_cache[value] = cached
        return cached

    added_by_month: Counter[str] = Counter()
    added_dur_by_month: Counter[str] = Counter()
    added_by_day: Counter[str] = Counter()
    genre_counts: Counter[str] = Counter()
    genre_durations: Counter[str] = Counter()
    genre_month_adds: dict[str, Counter[str]] = defaultdict(Counter)
    decade_counts: Counter[str] = Counter()
    year_counts: Counter[str] = Counter()
    ext_counts: Counter[str] = Counter()
    ext_durations: Counter[str] = Counter()
    artist_counts: Counter[str] = Counter()
    artist_durations: Counter[str] = Counter()
    artist_albums: dict[str, set[str]] = defaultdict(set)
    album_counts: Counter[tuple[str, str]] = Counter()
    album_durations: Counter[tuple[str, str]] = Counter()
    album_years: dict[tuple[str, str], int] = {}

    ages: list[int] = []
    age_buckets: Counter[str] = Counter()
    total_duration_ms = 0
    meta_play_buckets: Counter[str] = Counter()
    total_meta_skips = 0
    tracks_with_skips = 0
    skipped_zero_plays = 0

    purchased_count = 0
    playlist_only_count = 0
    compilation_count = 0
    checked_count = 0

    for t in tracks:
        if not isinstance(t, dict):
            continue
        dur = _int_or_zero(t.get("Track Duration"))
        total_duration_ms += dur
        added_dt = parse_dt(t.get("Date Added To Library"))
        month = _month_of(added_dt)
        day = _date_of(added_dt)
        if month:
            added_by_month[month] += 1
            added_dur_by_month[month] += dur
        if day:
            added_by_day[day] += 1

        genre = clean(t.get("Genre")) or "Unknown"
        genre_counts[genre] += 1
        genre_durations[genre] += dur
        if month:
            genre_month_adds[genre][month] += 1

        yr = t.get("Track Year")
        yr_raw: int | None = None
        if isinstance(yr, int) and not isinstance(yr, bool):
            yr_raw = yr
        elif isinstance(yr, str):
            yr_text = yr.strip()
            if yr_text.isascii() and yr_text.isdigit():
                yr_raw = int(yr_text)
        max_year = (through_date.year + 1) if through_date is not None else 2100
        yr_int = yr_raw if yr_raw is not None and 1 <= yr_raw <= max_year else None
        if yr_int is not None:
            decade_counts[_decade_label(yr_int)] += 1
            year_counts[str(yr_int)] += 1
            if added_dt is not None:
                age = added_dt.year - yr_int
                ages.append(max(0, age))
                if age <= 0:
                    age_buckets["sameYear"] += 1
                elif age == 1:
                    age_buckets["withinOneYear"] += 1
                elif age <= 4:
                    age_buckets["twoToFourYears"] += 1
                elif age <= 9:
                    age_buckets["fiveToNineYears"] += 1
                else:
                    age_buckets["tenPlusYears"] += 1
        else:
            decade_counts["Unknown"] += 1

        ext = (clean(t.get("Audio File Extension")) or "cloud/none").lower()
        ext_counts[ext] += 1
        ext_durations[ext] += dur

        artist = clean(t.get("Artist")) or ""
        album = clean(t.get("Album")) or ""
        if artist:
            artist_counts[artist] += 1
            artist_durations[artist] += dur
            if album:
                artist_albums[artist].add(album)
        if album:
            ak = (album, artist or "Unknown")
            album_counts[ak] += 1
            album_durations[ak] += dur
            if yr_int is not None and ak not in album_years:
                album_years[ak] = yr_int

        pc = _int_or_zero(t.get("Track Play Count"))
        sc = _int_or_zero(t.get("Skip Count"))
        total_meta_skips += sc
        if sc > 0:
            tracks_with_skips += 1
            if pc == 0:
                skipped_zero_plays += 1
        if pc == 0:
            meta_play_buckets["0 plays"] += 1
        elif pc == 1:
            meta_play_buckets["1 play"] += 1
        elif pc <= 5:
            meta_play_buckets["2-5 plays"] += 1
        elif pc <= 20:
            meta_play_buckets["6-20 plays"] += 1
        else:
            meta_play_buckets["21+ plays"] += 1

        if _truthy(t.get("Is Purchased")):
            purchased_count += 1
        if _truthy(t.get("Playlist Only Track")):
            playlist_only_count += 1
        if _truthy(t.get("Is Part of Compilation")):
            compilation_count += 1
        if _truthy(t.get("Is Checked")):
            checked_count += 1

    purged_by_month: Counter[str] = Counter()
    added_tx_by_month: Counter[str] = Counter()
    device_counts: Counter[str] = Counter()
    os_counts: Counter[str] = Counter()
    device_by_month: dict[str, Counter[str]] = defaultdict(Counter)
    ua_missing = object()
    ua_cache: dict[Any, tuple[str, str]] = {}
    for row in activity_rows:
        if not isinstance(row, dict):
            continue
        tx_dt = parse_dt(row.get("Transaction Date"))
        month = _month_of(tx_dt)
        ttype = clean(row.get("Transaction Type")) or ""
        if month:
            if ttype == "addItems":
                tr = row.get("Tracks")
                ti = row.get("Track Identifiers")
                added_tx_by_month[month] += (
                    (len(tr) if isinstance(tr, list) else 0)
                    + (len(ti) if isinstance(ti, list) else 0)
                )
            elif ttype == "deleteItems":
                ti = row.get("Track Identifiers")
                tr = row.get("Tracks")
                purged_by_month[month] += (
                    (len(ti) if isinstance(ti, list) else 0)
                    + (len(tr) if isinstance(tr, list) else 0)
                )
        ua_raw = row.get("UserAgent")
        if type(ua_raw) not in (str, type(None), int, float, bool):
            parsed_ua = _parse_user_agent(ua_raw)
        else:
            parsed_ua = ua_cache.get(ua_raw, ua_missing)
            if parsed_ua is ua_missing:
                parsed_ua = _parse_user_agent(ua_raw)
                ua_cache[ua_raw] = parsed_ua
        model, os_label = parsed_ua
        device_counts[model] += 1
        os_counts[os_label] += 1
        if month:
            device_by_month[month][model] += 1

    all_months = sorted(
        set(added_by_month) | set(purged_by_month) | set(added_tx_by_month)
    )
    cumulative_by_month = []
    cum_tracks = 0
    cum_dur = 0
    for m in all_months:
        added = added_by_month.get(m, 0)
        purged = purged_by_month.get(m, 0)
        cum_tracks += added
        cum_dur += added_dur_by_month.get(m, 0)
        cumulative_by_month.append(
            {
                "month": m,
                "added": added,
                "txAdded": added_tx_by_month.get(m, 0),
                "purged": purged,
                "net": added - purged,
                "cumulativeTracks": cum_tracks,
                "cumulativeDurationMs": cum_dur,
            }
        )

    top_genres = [g for g, _ in genre_counts.most_common(TOP_GENRES_STREAMGRAPH)]
    genre_running: Counter[str] = Counter()
    streamgraph = []
    for m in all_months:
        row_values: dict[str, int] = {}
        other_add = 0
        for g in top_genres:
            genre_running[g] += genre_month_adds[g].get(m, 0)
            row_values[g] = genre_running[g]
        for g, counter in genre_month_adds.items():
            if g not in top_genres:
                other_add += counter.get(m, 0)
        genre_running["Other"] += other_add
        row_values["Other"] = genre_running["Other"]
        streamgraph.append({"month": m, "counts": row_values})

    peak_purge_months = [
        {
            "month": m,
            "purged": cnt,
            "added": added_by_month.get(m, 0),
            "net": added_by_month.get(m, 0) - cnt,
        }
        for m, cnt in purged_by_month.most_common(TOP_PEAK_PURGE_MONTHS)
    ]

    total_artists = len(artist_counts)
    one_track = sum(1 for c in artist_counts.values() if c == 1)
    two_to_four = sum(1 for c in artist_counts.values() if 2 <= c <= 4)
    five_to_nine = sum(1 for c in artist_counts.values() if 5 <= c <= 9)
    ten_plus = sum(1 for c in artist_counts.values() if c >= 10)

    ages_sorted = sorted(ages)
    median_age = (
        ages_sorted[len(ages_sorted) // 2] if ages_sorted else None
    )
    avg_age = round(sum(ages_sorted) / len(ages_sorted), 2) if ages_sorted else None
    dated_age_total = len(ages_sorted)

    precomputed_engagement: Mapping[str, Any] | None = None
    if isinstance(play_activity_summary, Mapping):
        candidate = play_activity_summary.get("engagement")
        if isinstance(candidate, Mapping):
            precomputed_engagement = candidate
    engagement, genre_listen_ms = _build_play_activity_engagement(
        play_activity_path,
        tracks,
        through_date,
        precomputed=precomputed_engagement,
    )
    total_listen_ms = sum(genre_listen_ms.values())
    all_compare_genres = [
        g for g, _ in genre_counts.most_common(12)
    ]
    genre_vs_listening = []
    for g in all_compare_genres:
        lib_share = _share(genre_counts[g], total_tracks)
        listen_share = _share(genre_listen_ms.get(g, 0), total_listen_ms)
        ratio = round(listen_share / lib_share, 3) if lib_share > 0 else None
        genre_vs_listening.append(
            {
                "genre": g,
                "savedTracks": genre_counts[g],
                "libraryShare": lib_share,
                "listenMs": genre_listen_ms.get(g, 0),
                "listeningShare": listen_share,
                "listenToSaveRatio": ratio,
            }
        )

    fav_cum = []
    running_fav = 0
    for item in favorites_section.get("byMonth") or []:
        cnt = int(item.get("count") or 0)
        running_fav += cnt
        fav_cum.append(
            {"month": item.get("month"), "added": cnt, "cumulative": running_fav}
        )

    return {
        "growth": {
            "totalDurationMs": total_duration_ms,
            "totalHours": round(total_duration_ms / 3_600_000, 2),
            "cumulativeByMonth": cumulative_by_month,
            "peakAddDays": [
                {"date": d, "count": c} for d, c in added_by_day.most_common(TOP_PEAK_DAYS)
            ],
            "peakPurgeMonths": peak_purge_months,
            "genreStreamgraph": {
                "series": top_genres + ["Other"],
                "months": streamgraph,
            },
        },
        "composition": {
            "genres": [
                {
                    "genre": g,
                    "count": c,
                    "share": _share(c, total_tracks),
                    "durationMs": genre_durations[g],
                }
                for g, c in genre_counts.most_common()
            ],
            "releaseDecades": [
                {
                    "decade": dec,
                    "count": c,
                    "share": _share(c, total_tracks),
                }
                for dec, c in sorted(decade_counts.items())
            ],
            "releaseYears": [
                {"year": y, "count": c} for y, c in sorted(year_counts.items())
            ],
            "musicAge": {
                "datedTracks": dated_age_total,
                "medianAgeYears": median_age,
                "averageAgeYears": avg_age,
                "sameYear": age_buckets.get("sameYear", 0),
                "sameYearShare": _share(age_buckets.get("sameYear", 0), dated_age_total),
                "withinOneYear": age_buckets.get("sameYear", 0) + age_buckets.get("withinOneYear", 0),
                "withinOneYearShare": _share(
                    age_buckets.get("sameYear", 0) + age_buckets.get("withinOneYear", 0),
                    dated_age_total,
                ),
                "twoToFourYears": age_buckets.get("twoToFourYears", 0),
                "fiveToNineYears": age_buckets.get("fiveToNineYears", 0),
                "tenPlusYears": age_buckets.get("tenPlusYears", 0),
                "tenPlusYearsShare": _share(age_buckets.get("tenPlusYears", 0), dated_age_total),
                "unknown": total_tracks - dated_age_total,
            },
            "formats": [
                {
                    "extension": ext,
                    "count": c,
                    "share": _share(c, total_tracks),
                    "durationMs": ext_durations[ext],
                }
                for ext, c in ext_counts.most_common()
            ],
            "topSavedArtists": [
                {
                    "artist": a,
                    "trackCount": c,
                    "share": _share(c, total_tracks),
                    "durationMs": artist_durations[a],
                    "albumCount": len(artist_albums[a]),
                }
                for a, c in artist_counts.most_common(TOP_SAVED_ARTISTS)
            ],
            "artistBreadth": {
                "totalArtists": total_artists,
                "oneTrackArtists": one_track,
                "oneTrackShare": _share(one_track, total_artists),
                "twoToFourTrackArtists": two_to_four,
                "fiveToNineTrackArtists": five_to_nine,
                "tenPlusTrackArtists": ten_plus,
            },
            "topSavedAlbums": [
                {
                    "album": alb,
                    "artist": art,
                    "trackCount": c,
                    "durationMs": album_durations[(alb, art)],
                    "year": album_years.get((alb, art)),
                }
                for (alb, art), c in album_counts.most_common(TOP_SAVED_ALBUMS)
            ],
            "flags": {
                "purchasedCount": purchased_count,
                "playlistOnlyCount": playlist_only_count,
                "compilationCount": compilation_count,
                "checkedCount": checked_count,
                "uncheckedCount": total_tracks - checked_count,
            },
        },
        "playlistEcosystem": _build_playlist_ecosystem(
            playlists, activity_rows, parse_dt, through_date
        ),
        "health": {
            "playActivityEngagement": engagement,
            "libraryMetadataPlayCounts": {
                "buckets": [
                    {
                        "label": label,
                        "count": meta_play_buckets.get(label, 0),
                        "share": _share(meta_play_buckets.get(label, 0), total_tracks),
                    }
                    for label in ("0 plays", "1 play", "2-5 plays", "6-20 plays", "21+ plays")
                ],
                "totalRecordedSkips": total_meta_skips,
                "tracksWithSkips": tracks_with_skips,
                "skippedWithZeroPlays": skipped_zero_plays,
            },
            "genreListeningVsLibrary": genre_vs_listening,
            "favoritesCumulativeByMonth": fav_cum,
        },
        "devices": {
            "totalTransactions": sum(device_counts.values()),
            "byModel": [
                {"model": m, "count": c, "share": _share(c, sum(device_counts.values()))}
                for m, c in device_counts.most_common(12)
            ],
            "byOSVersion": [
                {"os": o, "count": c, "share": _share(c, sum(os_counts.values()))}
                for o, c in os_counts.most_common(12)
            ],
            "byMonth": [
                {"month": m, "counts": dict(counts.most_common(6))}
                for m, counts in sorted(device_by_month.items())
            ],
        },
    }
