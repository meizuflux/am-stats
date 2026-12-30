"""Aggregate-only audit of an extracted export and a published v2 snapshot.

Run from the repository root with PYTHONPATH=analysis. No bridge or live lookup.
Only --compare builds a temporary, unpublished generation. Source labels, IDs
and row keys stay in memory. Report keys come from fixed allowlists.
"""
import argparse
import csv
import json
import os
import random
import tempfile
from collections import Counter, defaultdict
from contextlib import closing, redirect_stderr, redirect_stdout
from itertools import combinations
from pathlib import Path
from unittest.mock import patch
from uuid import UUID

import duckdb

from amstats import common
from amstats.ingestion import library, timestamps
from amstats.metrics import statistics_export as stats
from amstats.reports import library_insights
from amstats.storage import private_io

norm = library.normalize_text
LOCAL = Path(__file__).resolve().parents[2] / "local"
DEFAULT_REPORT = Path(__file__).resolve().parents[2] / "local" / "identity-audit.json"
MEASURES = ("plays", "skips", "ms")
COUNTERS = ("Play Count", "Skip Count", "Play Duration Milliseconds")
ACTIVITY = (
    "Event Type", "Media Type", "Event Start Timestamp", "Event End Timestamp",
    "UTC Offset In Seconds", "Play Duration Milliseconds", "Song Name",
    "Artist Name", "Container Artist Name", "Album Name",
    "Media Duration In Milliseconds", "Container Type", "Container ID",
    "Container Name", "Container Playlist ID", "Container iTunes Playlist ID",
    "Device Type", "Shuffle Play", "Auto Play", "Transition Type",
    "User's Transition Type", "Item Type", "End Reason Type",
)
DAILY = (
    "Media type", "Date Played", "Track Description", "Track Identifier",
    "Track Reference", "Hours", "End Reason Type", "Source Type", *COUNTERS,
)
TRACKS = (
    "Title", "Album", "Artist", "Album Artist", "Genre", "Track Duration",
    "Apple Music Track Identifier", "Purchased Track Identifier",
    "Track Identifier", "Tag Matched Track Identifier", "Playlist Only Track",
    "ISRC ID", "Disc Number Of Album", "Track Number On Album", "Release Date",
    "Favorite Status - Track", "Date Added To Library", "Date Created In Library",
    "Catalog Identifiers - Track", "Match State", "Library State",
    "Last Played Date", "Track Year", "Audio File Extension", "Is Purchased",
    "Is Part of Compilation", "Is Checked", "Track Play Count", "Skip Count",
    "Matched IDs",
)
IMPORTS = (
    "Track Name", "Track Artist Name", "Album Name", "Album Artist Name",
    "Genre", "ISRC ID", "Track Duration", "Disc Number Of Album",
    "Track Number On Album", "Release Date", "Track ID", "External Track ID",
    "Imported Library Track ID", "Matched IDs", "Favorite Status - Track",
    "Date Added To Library", "Date Created In Library",
    "Catalog Identifiers - Import_Track", "Match State", "Library State",
    "Last Played Date", "Track Year", "Audio File Extension", "Is Purchased",
    "Playlist Only Track", "Is Part of Compilation", "Is Checked",
    "Track Play Count", "Skip Count",
)
PLAYLISTS = (
    "Container Identifier", "Parent Folder Identifier", "Title",
    "Container Type", "Added Date", "Playlist Items Modified Date",
    "Last Played Date",
    "Favorite Status - Playlist", "Playlist Is Shared", "Collaboration Type",
    "Playlist Item Identifiers",
)
IMPORT_PLAYLISTS = (
    "Imported Playlist ID", "Exported Playlist ID", "Parent Folder Identifier",
    "Playlist Name", "Container Type", "Created Date", "Last Modified Date",
    "Last Played Date", "Favorite Status - Playlist", "Playlist Is Shared",
    "Collaboration Type", "Playlist Item Identifiers", "Track Count",
)
ALBUMS = (
    "Album ID", "Title", "Artist Name", "Catalog Identifiers - Album",
    "Date Added To Library", "Date Created In Library", "Last Played Date",
    "Favorite Status - Album", "Match State", "Library State", "Track Year",
    "Audio File Extension", "Is Purchased", "Playlist Only Track",
    "Is Part of Compilation", "Is Checked", "Track Play Count", "Skip Count",
)
ARTISTS = (
    "Artist Identifier", "Artist Name", "Catalog Identifiers - Artist",
    "Date Added To Library", "Date Created In Library", "Last Played Date",
    "Favorite Artist - Status", "Match State", "Library State", "Track Year",
    "Audio File Extension", "Is Purchased", "Playlist Only Track",
    "Is Part of Compilation", "Is Checked", "Track Play Count", "Skip Count",
)
TRANSACTIONS = (
    "Transaction Date", "Transaction Type", "Track Identifiers",
    "Playlist Identifier", "UserAgent", "Tracks", "Albums", "Artists",
    "Playlist", "Playlists", "Playlist Item Identifiers Appended",
    "Modified Container Identifiers",
)
FAVORITES = (
    "Favorite Type", "Last Modified", "Item Reference", "Item Description",
    "Preference",
)
FIELD_ALLOWLISTS = {
    "tracks": TRACKS, "imports": IMPORTS, "playlists": PLAYLISTS,
    "import_playlists": IMPORT_PLAYLISTS, "albums": ALBUMS,
    "artists": ARTISTS, "transactions": TRANSACTIONS,
    "favorites": FAVORITES, "activity": ACTIVITY, "daily": DAILY,
}
NESTED_NOT_INVENTORIED = {
    "transactions": (
        "nested child keys: Track Identifier, Container Identifier, "
        "Artist Identifier, Album Identifier, Title, Playlist Item Identifiers",
    ),
}


def field_contract():
    """Fixed field allowlist and what this audit does or does not inventory."""
    return {
        kind: {
            "inventoried": list(names),
            "not_inventoried": [],
            "nested_not_inventoried": list(NESTED_NOT_INVENTORIED.get(kind, ())),
        }
        for kind, names in FIELD_ALLOWLISTS.items()
    }


def hours(raw):
    try:
        values = tuple(int(x) for x in raw.split(","))
    except (ValueError, AttributeError):
        return None
    return values if all(0 <= x <= 23 for x in values) else None


def totals(rows):
    result = Counter()
    for row in rows:
        result["rows"] += 1
        for name, value in zip(MEASURES, row, strict=True):
            if value is None:
                result["missing_" + name] += 1
            else:
                result[name] += value
    return {"rows": result["rows"], **{k: result.get(k) for k in MEASURES}, **result}


def contributions(daily, copies):
    result = Counter()
    for key, (plays, skips) in daily.items():
        n = copies.get(key, 0)
        result["no_detail" if not n else "unique" if n == 1 else "repeated"] += 1
        for name, value in (("plays", plays), ("skips", skips)):
            if value is None:
                continue
            result["extra_" + name] += max(0, n - 1) * value
            result["unlinked_" + name] += value if not n else 0
    return result


def timing(activity, daily):
    names = ("utc_start", "utc_end", "local_start", "local_end")
    result = {"pairs": 0, "missing_end": 0}
    for group in ("all", "hour", "midnight"):
        result[group] = Counter(dict.fromkeys((*names, "rows", "neither_utc"), 0))
    for key, events in activity.items():
        if len(events) != 1 or len(daily.get(key, ())) != 1:
            continue
        date, hs = daily[key][0]
        if not hs or len(hs) != 1:
            continue
        start, end, local, finish = events[0]
        if end is None:
            result["missing_end"] += 1
            continue
        result["pairs"] += 1
        for group, include in (
            ("all", True),
            ("hour", (start.date(), start.hour) != (end.date(), end.hour)),
            ("midnight", start.date() != end.date()),
        ):
            if not include:
                continue
            bucket = result[group]
            bucket["rows"] += 1
            matches = [dt.date() == date and (group == "midnight" or dt.hour == hs[0])
                       for dt in (start, end, local, finish)]
            for name, hit in zip(names, matches):
                bucket[name] += hit
            bucket["neither_utc"] += not any(matches[:2])
    return result


def fields(rows, names, inventory):
    counts = {name: Counter() for name in names}
    inventory["fields"] = counts
    inventory["rows"] = 0
    for row in rows:
        inventory["rows"] += 1
        if not isinstance(row, dict):
            inventory["malformed"] = inventory.get("malformed", 0) + 1
            continue
        for name, count in counts.items():
            if name not in row:
                count["absent"] += 1
                continue
            value = row[name]
            if value is None or value == [] or (
                    isinstance(value, str) and not value.strip()):
                count["empty"] += 1
            elif isinstance(value, str) and value.strip().casefold() == "n/a":
                count["na"] += 1
            else:
                count["present"] += 1
                if (
                    (isinstance(value, (int, float)) and not isinstance(value, bool)
                     and value == 0)
                    or (isinstance(value, str) and value.strip() == "0")
                ):
                    count["zero"] += 1
        yield row


def csv_rows(path, names, inventory):
    with path.open(encoding="utf-8-sig", newline="") as handle:
        reader = csv.reader(handle)
        header = next(reader)
        indices = {name: header.index(name) for name in names if name in header}
        rows = ({name: row[i] for name, i in indices.items() if i < len(row)}
                for row in reader)
        yield from fields(rows, names, inventory)


def catalog_inputs(root, inventory):
    specs = {
        "tracks": (library.TRACKS_ZIP, TRACKS),
        "imports": (library_insights.IMPORT_TRACKS_ZIP, IMPORTS),
        "playlists": (library.PLAYLISTS_ZIP, PLAYLISTS),
        "import_playlists": (library_insights.IMPORT_PLAYLISTS_ZIP, IMPORT_PLAYLISTS),
        "albums": (library_insights.ALBUMS_ZIP, ALBUMS),
        "artists": (library_insights.ARTISTS_ZIP, ARTISTS),
        "transactions": (library_insights.ACTIVITY_ZIP, TRANSACTIONS),
        "favorites": (library_insights.FAVORITES_CSV, FAVORITES),
    }
    aliases = defaultdict(list)
    for kind, (filename, names) in specs.items():
        path = root / filename
        info = inventory[kind] = {"available": path.is_file()}
        if not path.is_file():
            continue
        rows = (csv_rows(path, names, info) if path.suffix == ".csv"
                else fields(library.load_json_zip(path), names, info))
        for row in rows:
            if kind == "tracks":
                for ns in ("Apple Music Track Identifier", "Purchased Track Identifier"):
                    identifier = library.canonical_id(row.get(ns))
                    if identifier:
                        aliases[ns, identifier].append(tuple(norm(row.get(k))
                                                          for k in ("Title", "Artist", "Album")))
            if kind == "playlists":
                refs = row.get("Playlist Item Identifiers") or []
                if isinstance(refs, list):
                    info["repeat_occurrences"] = info.get("repeat_occurrences", 0) + len(refs) - len(set(map(str, refs)))
    inventory["tracks"].update(
        repeated_identifiers=sum(len(v) > 1 for v in aliases.values()),
        conflicting_identifiers=sum(len(set(v)) > 1 for v in aliases.values()))
    return aliases


def activity_rows(path, db, inventory):
    labels = defaultdict(set)
    for day, hour, title, album, ms, artist in db.execute(
        """SELECT CAST(a.local_day AS VARCHAR), hour(a.local_start), o.title_key,
                  o.album, a.duration_ms, a.resolved_artist
           FROM v_activity a JOIN observations o ON o.row_id=a.event_id"""
    ).fetchall():
        labels[day, hour, title or "", norm(album), ms].add(norm(artist))
    anchors = defaultdict(list)
    matches = defaultdict(set)
    counts = Counter()
    offsets = []
    for row in csv_rows(path, ACTIVITY, inventory):
        if row.get("Event Type", "").strip() != "PLAY_END":
            counts["other_event"] += 1
            continue
        if row.get("Media Type", "").strip() != "AUDIO":
            counts["non_audio"] += 1
            continue
        ms, reason = library.parse_duration_ms(row.get("Play Duration Milliseconds"))
        if ms is None:
            counts["duration_" + reason] += 1
            continue
        offset = row.get("UTC Offset In Seconds")
        local, start, reason = timestamps.parse_event_start(row.get("Event Start Timestamp"), offset)
        if not local:
            counts[reason] += 1
            counts["excluded_ms"] += ms
            continue
        finish, end, _ = timestamps.parse_event_start(row.get("Event End Timestamp"), offset)
        counts["missing_end"] += end is None
        if end is not None and end < start:
            counts["inverted_end"] += 1
            finish = end = None
        offsets.append((start, local - start))
        counts["included"] += 1
        counts["ms"] += ms
        title = norm(row.get("Song Name"))
        if not title:
            counts["missing_title"] += 1
            continue
        anchors[title, ms].append((start, end, local, finish))
        key = local.date().isoformat(), local.hour, title, norm(row.get("Album Name")), ms
        artists = labels.get(key, set())
        if len(artists) != 1 or not next(iter(artists)):
            counts["no_unique_snapshot_artist"] += 1
            continue
        artist = next(iter(artists))
        for rule, instant in (("utc_start", start), ("utc_end", end), ("local_start", local)):
            if instant:
                matches[rule, instant.date().isoformat(), artist, title].add(local.date())
        if end:
            matches["hour", end.date().isoformat(), artist, title, end.hour].add(local.date())
    offsets.sort()
    counts["offset_changes"] = sum(a[1] != b[1] for a, b in zip(offsets, offsets[1:]))
    inventory["eligibility"] = counts
    return anchors, matches

def hour_candidates(matches, key, hs):
    if not key or not hs:
        return set()
    possible = [matches.get(("hour", *key, hour)) for hour in hs]
    return set().union(*possible) if all(possible) else set()


def daily_rows(path, inventory, matches, copies):
    anchors = defaultdict(list)
    labels = defaultdict(set)
    keys = defaultdict(set)
    eligible = []
    counts = Counter()
    repeated = []
    for ordinal, row in enumerate(csv_rows(path, DAILY, inventory), 1):
        if library.clean_display(row.get("Media type")).upper() != "AUDIO":
            counts["non_audio"] += 1
            continue
        desc = library.clean_display(row.get("Track Description"))
        if desc in stats.EXPLICIT_APPLE_RADIO_STATIONS:
            counts["radio"] += 1
            continue
        values = tuple(stats.parse_nonnegative_int(row.get(k)) for k in COUNTERS)
        day = stats.parse_day(row.get("Date Played"))
        if not day:
            counts["invalid_date"] += 1
            continue
        values = tuple(v if v is not None and v < 2**63 else None for v in values)
        if all(v is None for v in values):
            counts["no_valid_counters"] += 1
            continue
        hs = hours(row.get("Hours"))
        counts["missing_hours" if not hs else "single_hour" if len(hs) == 1 else "multi_hour"] += 1
        identifier = library.clean_display(row.get("Track Identifier"))
        if identifier:
            labels[identifier].add(desc)
        pair = stats.split_description(desc)
        key = None
        if pair:
            artist, title = map(norm, pair)
            if values[2]:
                anchors[title, values[2]].append((day, hs))
            if identifier:
                key = day.isoformat(), artist, title
                keys[key].add(identifier)
        if copies[ordinal] > 1:
            repeated.append(values)
        eligible.append((day.isoformat(), key, values, hs))
    counts["conflicting_ids"] = sum(len(v) > 1 for v in labels.values())
    counts["multiple_ids_per_key"] = sum(len(v) > 1 for v in keys.values())
    groups = defaultdict(list)
    by_rule = defaultdict(lambda: defaultdict(list))
    for day, key, values, hs in eligible:
        reason = ("invalid_counter" if None in values else "missing_id_or_unsplit" if key is None
                  else "ambiguous" if len(keys[key]) > 1 else "accepted")
        groups[reason].append(values)
        rule_counts = {
            "utc_end_all_hours": len(hour_candidates(matches, key, hs)),
            "local_start": len(matches.get(("local_start", *key), ())) if key else 0,
            "utc_start": len(matches.get(("utc_start", *key), ())) if key else 0,
            "utc_end": len(matches.get(("utc_end", *key), ())) if key else 0,
        }
        for rule, n in rule_counts.items():
            by_rule[rule][("unmatched", "unique", "ambiguous")[min(n, 2)]].append(values)
            if n:
                by_rule[rule]["candidate"].append(values)
    inventory["diagnostics"] = counts
    inventory["eligible"] = overall = totals(v for _, _, v, _ in eligible)
    inventory["home_partition"] = {k: totals(v) for k, v in groups.items()}
    inventory["source_rows_with_repeated_detail"] = totals(repeated)
    coverage = {}
    for rule, buckets in by_rule.items():
        coverage[rule] = {}
        for label, rows in buckets.items():
            measure = totals(rows)
            measure["shares"] = {k: round(measure[k] / overall[k], 6)
                                 for k in ("rows", "plays", "ms")
                                 if overall[k] and measure[k] is not None}
            coverage[rule][label] = measure
    inventory["candidate_local_days"] = coverage
    return anchors, {day for day, _, _, _ in eligible}


def detail_copies(db):
    # The raw Daily CSV is a single input part. Count occurrences by source
    # position so different songs sharing the same labels cannot collide.
    return Counter(row[0] for row in db.execute("""
        SELECT r.ordinal FROM v_local_song_facts f
        JOIN source_rows r ON r.row_id=f.row_id
        JOIN sources s USING(source_id) WHERE s.source_kind='daily'
    """).fetchall())


def snapshot(db, days):
    result = {}
    for name, relation in (
        ("daily", "daily_track_counts"),
        ("home", "v_home_daily_counts"),
        ("songs", "v_song_months"),
        ("unattributed", "v_counts WHERE recording_id IS NULL AND track_id IS NULL"),
        ("detail", "v_local_song_facts WHERE day_status IS NOT NULL"),
        ("unallocated", "v_counts WHERE local_day IS NULL"),
    ):
        result[name] = totals(db.execute(
            f"SELECT plays, skips, reported_ms FROM {relation}").fetchall())
    daily = {rid: (p, s) for rid, p, s in db.execute(
        "SELECT count_id, plays, skips FROM daily_track_counts").fetchall()}
    copies = Counter(row[0] for row in db.execute(
        "SELECT row_id FROM v_local_song_facts WHERE day_status IS NOT NULL").fetchall())
    result["detail_contributions"] = contributions(daily, copies)
    zeros = db.execute("""
        SELECT CAST(c.day AS VARCHAR), a.activity_ms FROM v_home_daily_counts c
        LEFT JOIN v_home_daily_activity a USING(day) WHERE c.plays=0
    """).fetchall()
    result["gaps"] = {"zero_days": len(zeros),
                      "without_source_rows": sum(day not in days for day, _ in zeros),
                      "with_local_activity_without_source_rows":
                          sum(day not in days and bool(ms) for day, ms in zeros)}
    result["activity"] = dict(zip(("events", "ms", "artist_rows", "genre_rows"), db.execute(
        """SELECT count(*),sum(duration_ms),count(resolved_artist),count(resolved_genre)
           FROM activity_events""").fetchone()))
    result["library"] = dict(zip(("unique_ms", "shared_ms", "matched_ms"), db.execute(
        "SELECT unique_activity_ms, shared_activity_ms, matched_activity_ms FROM v_library_summary"
    ).fetchone()))
    return result


def identity(db, aliases):
    groups = defaultdict(list)
    confirmed = Counter()
    by_status = defaultdict(list)
    accepted = []
    rows = db.execute("""
        WITH heard AS (
            SELECT track_id, list(DISTINCT raw_track_id ORDER BY raw_track_id) AS ids,
                   sum(plays) AS p, sum(skips) AS s, sum(reported_ms) AS ms
            FROM daily_track_counts WHERE track_id IS NOT NULL GROUP BY track_id
        )
        SELECT h.ids, o.artist, t.title, coalesce(r.isrc,o.isrc), t.recording_status,
               t.recording_id, t.duration_ms, h.p, h.s, h.ms
        FROM heard h JOIN tracks t USING(track_id)
        JOIN observations o ON o.row_id=t.source_row
        LEFT JOIN recordings r ON r.recording_id=t.recording_id ORDER BY t.track_id
    """).fetchall()
    for identifiers, artist, title, isrc, status, key, length, plays, skips, ms in rows:
        if status not in ("confirmed", "probable", "ambiguous", "unresolved"):
            status = "unknown"
        by_status[status].append((plays, skips, ms))
        if status == "confirmed" and key:
            confirmed[key] += 1
        if status in ("confirmed", "probable"):
            accepted.extend((identifier, norm(artist), norm(title))
                            for identifier in identifiers if identifier)
        if artist and title:
            groups[norm(artist), norm(title)].append((isrc, key, length, plays, skips, ms))
    candidates = [g for g in groups.values() if len(g) > 1]
    candidate_totals = totals(v[3:] for g in candidates for v in g)
    # Sample independently of metadata agreement. These checks are proxies only.
    rng = random.Random(42)
    accepted_sample = rng.sample(accepted, min(100, len(accepted)))
    checks = Counter(sample_size=len(accepted_sample), population=len(accepted))
    for identifier, artist, title in accepted_sample:
        hits = set()
        for ns in ("Apple Music Track Identifier", "Purchased Track Identifier"):
            hits.update(aliases.get((ns, identifier), ()))
        checks["no_unique_reference" if len(hits) != 1 else
               "labels_agree" if next(iter(hits))[:2] == (title, artist) else "label_conflict"] += 1
    unlinked = [(a, b) for group in candidates for a, b in combinations(group, 2)
                if not a[1] or a[1] != b[1]]
    pair_sample = rng.sample(unlinked, min(100, len(unlinked)))
    pairs = Counter(sample_size=len(pair_sample), population=len(unlinked))
    for a, b in pair_sample:
        if a[0] and b[0]:
            pairs["same_isrc" if a[0] == b[0] else "different_isrc"] += 1
        elif a[2] and b[2] and abs(a[2] - b[2]) > 1000:
            pairs["duration_conflict"] += 1
        else:
            pairs["insufficient_evidence"] += 1
    return {
        "status": {status: totals(v) for status, v in by_status.items()},
        "repeated_confirmed_keys": sum(n > 1 for n in confirmed.values()),
        "same_label_groups": len(candidates),
        "no_isrc": sum(not any(v[0] for v in g) for g in candidates),
        "candidate_tracks": sum(map(len, candidates)),
        "candidate_plays": candidate_totals["plays"],
        "candidate_reported_ms": candidate_totals["ms"],
        "accepted_track_link_sample": checks, "unlinked_pair_sample": pairs,
        "independent_review": {
            "reviewed": 0, "correct": 0, "incorrect": 0, "undecided": 0,
            "denominator": 0, "accuracy": None, "available": False,
        },
    }


def connect(path):
    return duckdb.connect(str(path), read_only=True,
                          config={"threads": 3, "enable_external_access": False})


# Ignore generation-local surrogate IDs. Keep duplicate rows and compare
# attribution separately from quantities. No row values leave this process.
COMPARISONS = {
    "activity_events": ("start_utc, end_utc, offset_s, duration_ms, resolved_artist, "
                        "resolved_genre, library_match, match_reason"),
    "daily_track_counts": ("source_day, raw_track_id, plays, skips, reported_ms, "
                           "local_day, day_status, day_reason, match_reason"),
    "tracks": "title_key, duration_ms, explicit_flag, recording_status, recording_reason",
    "recordings": "title_key, isrc, duration_ms",
    "v_day_detail_events": "local_start, duration_ms, artist, title, album, resolved_genre",
    "v_song_months": "month_start, plays, skips, reported_ms, attribution_complete",
    "v_home_daily_counts": "*",
    "v_home_daily_activity": "*",
    "v_library_summary": "*",
    "coverage": "day, basis, measure, state, reason",
    "sources": "source_kind, part, availability, rows_seen",
    "v_song_facts": "basis, day, activity_ms, plays, skips, reported_ms, match_reason",
}

# Compare the same export across builds. A reassignment can preserve every
# aggregate, so also compare the input coordinates of each fact and placement.
LINKS = """
    SELECT src.source_kind, src.part, fact.ordinal, fact.subrow,
           dest.source_kind, dest.part, placement.ordinal, placement.subrow,
           r.isrc, ar.name
    FROM v_song_facts f
    JOIN source_rows fact ON fact.row_id=f.row_id
    JOIN sources src ON src.source_id=fact.source_id
    LEFT JOIN tracks t ON t.track_id=f.track_id
    LEFT JOIN source_rows placement ON placement.row_id=t.source_row
    LEFT JOIN sources dest ON dest.source_id=placement.source_id
    LEFT JOIN recordings r ON r.recording_id=f.recording_id
    LEFT JOIN artists ar ON ar.artist_id=f.artist_id
"""


def row_bag(db, sql):
    cursor = db.execute(sql)
    rows = Counter()
    while batch := cursor.fetchmany(4096):
        rows.update(batch)
    return rows


def compare(root, db, days, aliases):
    from amstats.import_pipeline import run_pipeline
    cache = LOCAL / "itunes-lookup/cache.json"
    env = {"AM_STATS_EXPORT_CACHE": "off", "AM_STATS_EVENT_CACHE": "off", "UV_OFFLINE": "1"}
    private_io.ensure_private_parent(LOCAL / DEFAULT_REPORT.name)
    with tempfile.TemporaryDirectory(dir=LOCAL) as temp, patch.dict(os.environ, env):
        with open(os.devnull, "w") as sink, redirect_stdout(sink), redirect_stderr(sink):
            rc = run_pipeline(input_path=root, output_dir=temp, profile="core",
                              itunes_cache=cache if cache.is_file() else None)
        if rc:
            raise RuntimeError("isolated import failed")
        with closing(connect(Path(temp) / "listening.duckdb")) as fresh:
            delta = {}
            queries = {name: f"SELECT {columns} FROM {name}"
                       for name, columns in COMPARISONS.items()}
            queries["fact_links"] = LINKS
            for table, sql in queries.items():
                old = row_bag(db, sql)
                new = row_bag(fresh, sql)
                delta[table] = {"published_only": (old - new).total(),
                                "fresh_only": (new - old).total()}
                del old, new
            return {"itunes_cache": cache.is_file(), "bridge": False, "stage_cache": False,
                    "delta": delta, "metrics": snapshot(fresh, days),
                    "identity": identity(fresh, aliases)}


def audit(root, database, rebuild):
    root = common.locate_activity_dir(root, (library.PLAY_ACTIVITY_CSV, library.TRACKS_ZIP))
    inventory = {"field_contract": field_contract()}
    aliases = catalog_inputs(root, inventory)
    inventory["activity"] = {}
    daily_path = root / library.DAILY_TRACKS_CSV
    inventory["daily"] = {"available": daily_path.is_file()}
    with closing(connect(database)) as db:
        if db.execute("SELECT value FROM metadata WHERE key='schema_version'").fetchone() != ("2",):
            raise ValueError("Expected a v2 snapshot")
        events, matches = activity_rows(root / library.PLAY_ACTIVITY_CSV, db, inventory["activity"])
        if inventory["daily"]["available"]:
            daily, days = daily_rows(daily_path, inventory["daily"], matches, detail_copies(db))
        else:
            daily, days = {}, set()
            inventory["daily"]["eligible"] = totals([])
        report = {"schema_version": 2, "inventory": inventory, "timing": timing(events, daily),
                  "published": snapshot(db, days), "identity": identity(db, aliases)}
        del events, matches, daily
        if rebuild:
            report["comparison"] = compare(root, db, days, aliases)
        return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", type=Path, default=Path("temp"))
    parser.add_argument("--database", type=Path)
    parser.add_argument("--compare", action="store_true")
    args = parser.parse_args()
    try:
        database = args.database
        if database is None:
            snapshot_id = json.loads((LOCAL / "current.json").read_text())["id"]
            UUID(snapshot_id)
            database = LOCAL / "snapshots" / snapshot_id / "listening.duckdb"
        result = audit(args.input, database, args.compare)
        private_io.write_json_atomic(DEFAULT_REPORT, result)
        print("Aggregate report saved to analysis/local/identity-audit.json")
    except Exception as exc:
        raise SystemExit(f"Audit failed ({type(exc).__name__}: {exc})") from None


if __name__ == "__main__":
    main()
