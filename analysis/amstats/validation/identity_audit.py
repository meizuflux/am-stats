"""Aggregate-only audit of an extracted export and a published v1 snapshot.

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

from amstats.ingestion import library, timestamps
from amstats.metrics import statistics_export as stats
from amstats.reports import dashboard, library_insights
from amstats.storage import private_io

norm = library.normalize_text
LOCAL = Path(__file__).resolve().parents[2] / "local"
DEFAULT_REPORT = Path(__file__).resolve().parents[2] / "local" / "identity-audit.json"
MEASURES = ("plays", "skips", "ms")
COUNTERS = ("Play Count", "Skip Count", "Play Duration Milliseconds")
ACTIVITY = ("Event Type", "Media Type", "Event Start Timestamp", "Event End Timestamp",
            "UTC Offset In Seconds", "Play Duration Milliseconds", "Song Name",
            "Album Name", "Media Duration In Milliseconds", "Container ID")
DAILY = ("Media type", "Date Played", "Track Description", "Track Identifier",
         "Track Reference", "Hours", "End Reason Type", "Source Type", *COUNTERS)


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
            value = row.get(name)
            if name not in row:
                count["absent"] += 1
            elif value is None or value == "" or value == []:
                count["empty"] += 1
            elif value == "N/A":
                count["na"] += 1
            else:
                count["present"] += 1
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
        "tracks": (library.TRACKS_ZIP, ("Title", "Album", "Artist", "Genre",
            "Track Duration", "Apple Music Track Identifier", "Purchased Track Identifier",
            "Track Identifier", "Playlist Only Track")),
        "imports": (library_insights.IMPORT_TRACKS_ZIP, ("Matched IDs", "ISRC ID",
            "Library State", "Match State", "Track Duration")),
        "playlists": (library.PLAYLISTS_ZIP, ("Container Identifier", "Playlist Item Identifiers")),
        "import_playlists": (library_insights.IMPORT_PLAYLISTS_ZIP,
                             ("Exported Playlist ID", "Imported Playlist ID", "Track Count")),
        "albums": (library_insights.ALBUMS_ZIP, ("Album ID", "Title", "Catalog Identifiers - Album")),
        "artists": (library_insights.ARTISTS_ZIP,
                    ("Artist Identifier", "Artist Name", "Catalog Identifiers - Artist")),
        "transactions": (library_insights.ACTIVITY_ZIP, ("Transaction Date", "Transaction Type",
            "Track Identifiers", "Playlist Identifier")),
        "favorites": (library_insights.FAVORITES_CSV, ("Favorite Type", "Last Modified")),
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
        "SELECT local_date,local_hour,song_key,album_title,duration_ms,artist_key FROM activity_duration"
    ).fetchall():
        labels[day, hour, title or "", norm(album), ms].add(artist)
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
        offsets.append((start, local - start))
        counts["included"] += 1
        counts["ms"] += ms
        counts["missing_end"] += end is None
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
    for row in csv_rows(path, DAILY, inventory):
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
        pair = dashboard.split_artist_title(desc)
        key = None
        if pair:
            artist, title = map(norm, pair)
            if values[2]:
                anchors[title, values[2]].append((day, hs))
            if identifier:
                key = day.isoformat(), artist, title
                keys[key].add(identifier)
        eligible.append((day.isoformat(), key, values, hs))
    counts["conflicting_ids"] = sum(len(v) > 1 for v in labels.values())
    counts["multiple_ids_per_key"] = sum(len(v) > 1 for v in keys.values())
    groups = defaultdict(list)
    repeated = []
    by_rule = defaultdict(lambda: defaultdict(list))
    for day, key, values, hs in eligible:
        reason = ("invalid_counter" if None in values else "missing_id_or_unsplit" if key is None
                  else "ambiguous" if len(keys[key]) > 1 else "accepted")
        groups[reason].append(values)
        if reason == "accepted" and copies[key] > 1:
            repeated.append(values)
        n = len(hour_candidates(matches, key, hs))
        by_rule["utc_end_all_hours"][("unmatched", "unique", "ambiguous")[min(n, 2)]].append(values)
        for rule in ("local_start", "utc_start", "utc_end"):
            n = len(matches.get((rule, *key), ())) if key else 0
            by_rule[rule][("unmatched", "unique", "ambiguous")[min(n, 2)]].append(values)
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
    return Counter((day, norm(a), norm(t)) for day, a, t in db.execute(
        "SELECT local_date,artist,title FROM day_detail WHERE plays IS NOT NULL").fetchall())


def snapshot(db, days):
    def query(sql):
        return db.execute(sql).fetchall()

    result = {}
    for name, table, cols in (
        ("home", "home_daily", "plays,NULL,duration_ms"),
        ("daily", "daily_song_plays", "plays,skips,NULL"),
        ("songs", "songs_monthly", "plays,skips,milliseconds"),
        ("detail", "day_detail", "plays,skips,milliseconds"),
    ):
        result[name] = totals(query(f"SELECT {cols} FROM {table}"))
    daily = {(day, a, t): (p, s) for day, a, t, p, s in query(
        "SELECT local_date,artist_key,song_key,plays,skips FROM daily_song_plays")}
    result["detail_contributions"] = contributions(daily, detail_copies(db))
    zeros = query("SELECT local_date,duration_ms FROM home_daily WHERE plays=0")
    result["gaps"] = {"zero_days": len(zeros),
                      "without_source_rows": sum(day not in days for day, _ in zeros),
                      "with_local_activity_without_source_rows":
                          sum(day not in days and bool(ms) for day, ms in zeros)}
    result["activity"] = dict(zip(("events", "ms", "artist_rows", "genre_rows"), query(
        "SELECT count(*),sum(duration_ms),count(artist_key),count(genre) FROM activity_duration")[0]))
    result["library"] = None
    if query("SELECT 1 FROM information_schema.tables WHERE table_name='library_listening_summary'"):
        summary = query("SELECT in_library_ms,ambiguous_ms,unmatched_ms FROM library_listening_summary")
        if summary:
            result["library"] = dict(zip(("matched_ms", "ambiguous_ms", "unmatched_ms"), summary[0]))
    return result


def identity(db, aliases):
    groups = defaultdict(list)
    confirmed = Counter()
    by_status = defaultdict(list)
    accepted = []
    rows = db.execute("""
        SELECT id,artist,title,isrc,identity_status,recording_key,duration_ms,
               p,s,m FROM songs_catalog JOIN
        (SELECT song_id,sum(plays) p,sum(skips) s,sum(milliseconds) m
         FROM songs_monthly GROUP BY song_id) ON song_id=id ORDER BY id
    """).fetchall()
    for identifier, artist, title, isrc, status, key, length, plays, skips, ms in rows:
        if status not in ("confirmed", "probable", "ambiguous", "unresolved"):
            status = "unknown"
        by_status[status].append((plays, skips, ms))
        if status == "confirmed" and key:
            confirmed[key] += 1
        if status in ("confirmed", "probable"):
            accepted.append((identifier, norm(artist), norm(title)))
        if artist and title:
            groups[norm(artist), norm(title)].append((isrc, key, length, plays, ms))
    candidates = [g for g in groups.values() if len(g) > 1]
    # Sample independently of metadata agreement. These checks are proxies only.
    rng = random.Random(42)
    checks = Counter()
    for identifier, artist, title in rng.sample(accepted, min(100, len(accepted))):
        hits = set()
        for ns in ("Apple Music Track Identifier", "Purchased Track Identifier"):
            hits.update(aliases.get((ns, identifier), ()))
        checks["no_unique_reference" if len(hits) != 1 else
               "labels_agree" if next(iter(hits))[:2] == (title, artist) else "label_conflict"] += 1
    unlinked = [(a, b) for group in candidates for a, b in combinations(group, 2)
                if not a[1] or a[1] != b[1]]
    pairs = Counter()
    for a, b in rng.sample(unlinked, min(100, len(unlinked))):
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
        "candidate_plays": sum(v[3] for g in candidates for v in g),
        "candidate_reported_ms": sum(v[4] for g in candidates for v in g),
        "accepted_track_link_sample": checks, "unlinked_pair_sample": pairs,
        "independent_review": {"reviewed": 0, "correct": 0, "incorrect": 0,
                               "undecided": 0, "accuracy": None},
    }


def connect(path):
    return duckdb.connect(str(path), read_only=True,
                          config={"threads": 3, "enable_external_access": False})


def compare(root, db, days, aliases):
    from amstats.import_pipeline import run_pipeline
    cache = LOCAL / "itunes-lookup/cache.json"
    env = {"AM_STATS_EXPORT_CACHE": "off", "AM_STATS_EVENT_CACHE": "off", "UV_OFFLINE": "1"}
    with tempfile.TemporaryDirectory(dir=LOCAL) as temp, patch.dict(os.environ, env):
        with open(os.devnull, "w") as sink, redirect_stdout(sink), redirect_stderr(sink):
            rc = run_pipeline(input_path=root, output_dir=temp, profile="core",
                              itunes_cache=cache if cache.is_file() else None)
        if rc:
            raise RuntimeError("isolated import failed")
        with closing(connect(Path(temp) / "listening.duckdb")) as fresh:
            delta = {}
            for table in ("activity_duration", "daily_song_plays", "day_detail", "songs_catalog",
                          "songs_monthly", "home_daily", "home_summary", "home_top_artists",
                          "library_listening_summary", "day_play_coverage"):
                def bag(con):
                    if not con.execute("SELECT 1 FROM information_schema.tables WHERE table_name=?",
                                       [table]).fetchone():
                        return None
                    return Counter(con.execute(f"SELECT * FROM {table}").fetchall())
                old, new = bag(db), bag(fresh)
                if old is None or new is None:
                    delta[table] = {"published": old is not None, "fresh": new is not None}
                else:
                    delta[table] = {"published_only": (old - new).total(),
                                    "fresh_only": (new - old).total()}
            return {"itunes_cache": cache.is_file(), "bridge": False, "stage_cache": False,
                    "delta": delta, "metrics": snapshot(fresh, days),
                    "identity": identity(fresh, aliases)}


def audit(root, database, rebuild):
    root = Path(library.locate_activity_dir(root))
    inventory = {}
    aliases = catalog_inputs(root, inventory)
    inventory["activity"] = {}
    inventory["daily"] = {}
    with closing(connect(database)) as db:
        events, matches = activity_rows(root / library.PLAY_ACTIVITY_CSV, db, inventory["activity"])
        daily, days = daily_rows(root / library.DAILY_TRACKS_CSV, inventory["daily"],
                                 matches, detail_copies(db))
        report = {"inventory": inventory, "timing": timing(events, daily),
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
        raise SystemExit(f"Audit failed ({type(exc).__name__})") from None


if __name__ == "__main__":
    main()
