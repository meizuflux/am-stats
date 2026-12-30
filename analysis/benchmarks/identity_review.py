#!/usr/bin/env python3
"""Hand-label song matches, then score any resolver build against the labels.

    PYTHONPATH=analysis python -m benchmarks.identity_review sample --database DB
    PYTHONPATH=analysis python -m benchmarks.identity_review review
    PYTHONPATH=analysis python -m benchmarks.identity_review score --database DB

Mentions and labelled targets are keyed by content (title/artist/album keys and
duration), never by row_id, so labels survive rebuilds. Label files contain song
names and live under the gitignored analysis/local/. ``score`` prints only
aggregate counts and rule codes.
"""

from __future__ import annotations

import argparse
import json
import random
import re
import sys
from pathlib import Path

_ANALYSIS_DIR = Path(__file__).resolve().parents[1]
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

import duckdb  # noqa: E402

from amstats.identity.match import strip_trailing_qual  # noqa: E402
from amstats.ingestion.library import normalize_text  # noqa: E402
from amstats.storage.file_io import write_json_atomic  # noqa: E402

VERSION = 1
DEFAULT_FILE = _ANALYSIS_DIR / "local" / "identity-review" / "sample.json"
SOURCE_ONLY = ("activity_only", "daily_only")
MAX_ALTS = 5
CATEGORIES = ("correct", "wrong", "missed", "correctly_unlinked", "undecided", "not_found")

_TARGETS_SQL = """
SELECT t.track_id, t.title, t.title_key, t.duration_ms, t.recording_id, t.recording_reason,
       al.title, al.title_key, coalesce(ar.name, ta.credited_as),
       coalesce(ar.name_key, lower(ta.credited_as))
FROM tracks t LEFT JOIN albums al USING (album_id)
LEFT JOIN track_artists ta ON ta.track_id = t.track_id
LEFT JOIN artists ar ON ar.artist_id = ta.artist_id
QUALIFY row_number() OVER (PARTITION BY t.track_id ORDER BY ta.credit_no) = 1"""

_ACTIVITY_SQL = """
SELECT o.title_key, o.artist_key, o.album_key, o.duration_ms, o.explicit_flag,
       any_value(o.title), any_value(o.artist), any_value(o.album),
       any_value(a.resolved_artist), a.match_reason, a.track_id, a.direct_recording_id, count(*), coalesce(sum(a.duration_ms), 0)
FROM activity_events a JOIN observations o ON o.row_id = a.event_id
GROUP BY o.title_key, o.artist_key, o.album_key, o.duration_ms, o.explicit_flag,
         a.match_reason, a.track_id, a.direct_recording_id"""

_DAILY_SQL = """
SELECT d.raw_track_id, o.description, any_value(o.title_key), any_value(o.artist_key),
       d.match_reason, d.track_id, d.direct_recording_id, coalesce(sum(d.plays), 0), coalesce(sum(d.reported_ms), 0)
FROM daily_track_counts d LEFT JOIN observations o ON o.row_id = d.count_id
GROUP BY d.raw_track_id, o.description, d.match_reason, d.track_id, d.direct_recording_id"""


def target_key(t):
    """Content identity of a target track (None means unlinked)."""
    return None if t is None else (t["title_key"], t["artist_key"], t["album_key"], t["duration_ms"])


def _loose(text):
    return re.sub(r"[^0-9a-z]+", "", (text or "").lower())


def load_resolution(db):
    """Return (mentions, targets, recordings) describing how ``db`` resolves every mention.

    mentions: {(kind, key tuple): {"info": ..., "outcomes": {target_key|None: outcome}}}
    targets: {target_key: target dict}; recordings: {target_key: {recording_id}}
    Tracks on one recording share a single canonical target (the smallest member by
    content), so track-linked and recording-linked outcomes of one song collapse.
    """
    rows = db.execute(_TARGETS_SQL).fetchall()
    members, by_id, own = {}, {}, {}
    for tid, title, tkey, dur, rec, reason, album, akey, artist, arkey in rows:
        target = {"title": title, "artist": artist, "album": album, "duration_ms": dur,
                  "title_key": tkey, "artist_key": arkey, "album_key": akey}
        if reason in SOURCE_ONLY:
            by_id[tid] = None
            continue
        own[tid] = target
        if rec is not None:
            members.setdefault(rec, []).append(target)
    rec_target = {r: min(m, key=lambda t: str(target_key(t))) for r, m in members.items()}
    for rid, title, tkey, dur in db.execute("SELECT recording_id, title, title_key, duration_ms FROM recordings").fetchall():
        rec_target.setdefault(rid, {"title": title, "artist": None, "album": None, "duration_ms": dur,
                                    "title_key": tkey, "artist_key": None, "album_key": None})
    targets, recordings = {}, {}
    for rid, t in rec_target.items():
        targets[target_key(t)] = t
        recordings.setdefault(target_key(t), set()).add(rid)
    for tid, t in own.items():
        tk = target_key(t)
        targets.setdefault(tk, t)
    for tid, title, tkey, dur, rec, reason, album, akey, artist, arkey in rows:
        if tid in own:
            by_id[tid] = rec_target[rec] if rec is not None else own[tid]
    for rec, ms in members.items():
        for t in ms:
            recordings.setdefault(target_key(t), set()).add(rec)
    mentions = {}

    def add(kind, key, info, rule, tid, rid, plays, ms):
        target = by_id.get(tid) if tid is not None else rec_target.get(rid)
        entry = mentions.setdefault((kind, key), {"info": info, "outcomes": {}})
        out = entry["outcomes"].setdefault(target_key(target), {"target": target, "shown": None, "rules": {}, "plays": 0, "ms": 0})
        # Show the release actually matched, not the canonical one used for scoring.
        # Prefer the album heard, then content order, so output is deterministic.
        options = [t for t in (out["shown"], own.get(tid)) if t]
        if options:
            out["shown"] = min(options, key=lambda t: (t["album_key"] != info.get("album_key"), str(target_key(t))))
        out["plays"] += plays
        out["ms"] += ms
        out["rules"][rule] = out["rules"].get(rule, 0) + plays

    for tk, ak, bk, dur, expl, title, artist, album, resolved, rule, tid, rid, plays, ms in db.execute(_ACTIVITY_SQL).fetchall():
        info = {"title": title, "artist": artist, "album": album, "duration_ms": dur, "explicit": expl,
                "title_key": tk, "artist_key": ak, "album_key": bk, "resolved_artist": resolved}
        add("activity", (tk, ak, bk, dur, expl), info, rule, tid, rid, plays, ms)
    for raw, desc, tk, ak, rule, tid, rid, plays, ms in db.execute(_DAILY_SQL).fetchall():
        info = {"raw_track_id": raw, "description": desc, "title_key": tk, "artist_key": ak}
        add("daily", (raw, desc), info, rule, tid, rid, int(plays), int(ms))
    return mentions, targets, recordings


def majority(entry):
    """Majority outcome of a mention: (target_key, outcome, rule, split)."""
    best = max(entry["outcomes"].items(), key=lambda kv: (kv[1]["plays"], kv[1]["ms"], str(kv[0])))
    rule = max(best[1]["rules"].items(), key=lambda kv: (kv[1], kv[0]))[0]
    return best[0], best[1], rule, len(entry["outcomes"]) > 1


def _alternatives(info, proposed_key, indexes, targets, recordings):
    by_artist, by_title, by_stripped, by_album = indexes
    title = info.get("title_key") or normalize_text((info.get("description") or "").split(" - ", 1)[-1]
                                                    if info.get("description") else info.get("title"))
    if not title:
        return []
    stripped = strip_trailing_qual(title) or title
    artist = info.get("artist_key") or normalize_text(info.get("resolved_artist")) or None
    album, dur = info.get("album_key"), info.get("duration_ms")
    loose = _loose(title)

    def similar(t):
        cand = _loose(t["title_key"] or t["title"])
        return bool(cand) and min(len(cand), len(loose)) >= 3 and (cand.startswith(loose[:6]) or loose.startswith(cand[:6]))

    pool = set(by_title.get(title, ())) | set(by_stripped.get(stripped, ()))
    pool |= {tk for tk in by_artist.get(artist, ()) if similar(targets[tk])} if artist else set()
    pool |= {tk for tk in by_album.get(album, ()) if similar(targets[tk])} if album else set()
    skip = set(recordings.get(proposed_key, ()))
    scored = []
    for tk in pool:
        t = targets[tk]
        same_album = album is not None and t["album_key"] == album
        if tk == proposed_key or recordings.get(tk, set()) & skip and skip:
            continue
        if t["title_key"] == title:
            rank = 0 if same_album else 1
        elif strip_trailing_qual(t["title_key"]) == stripped:
            rank = 2 if same_album else 3
        else:
            rank = 3
        gap = abs(t["duration_ms"] - dur) if dur is not None and t["duration_ms"] is not None else 10**12
        scored.append((rank, gap, str(tk), tk))
    out, seen = [], set()
    for *_, tk in sorted(scored):
        recs = recordings.get(tk, set())
        if recs & seen:
            continue
        seen |= recs
        out.append(targets[tk])
        if len(out) == MAX_ALTS:
            break
    return out


def build_sample(db, per_rule=15, seed=0):
    mentions, targets, recordings = load_resolution(db)
    indexes = ({}, {}, {}, {})
    for tk in sorted(targets, key=str):
        t = targets[tk]
        for index, k in zip(indexes, (tk[1], tk[0], strip_trailing_qual(tk[0]) or tk[0], tk[2])):
            if k:
                index.setdefault(k, []).append(tk)
    strata = {}
    for (kind, key), entry in mentions.items():
        tk, out, rule, split = majority(entry)
        plays = sum(o["plays"] for o in entry["outcomes"].values())
        ms = sum(o["ms"] for o in entry["outcomes"].values())
        strata.setdefault((kind, rule), []).append((plays, ms, str(key), kind, key, entry, tk, out, rule, split))
    items = []
    for stratum in sorted(strata):
        rows = sorted(strata[stratum], key=lambda r: (-r[0], -r[1], r[2]))
        head = rows[: (per_rule + 1) // 2]
        rest = rows[len(head):]
        rng = random.Random(f"{seed}:{stratum[0]}:{stratum[1]}")
        chosen = head + rng.sample(rest, min(len(rest), per_rule - len(head)))
        for plays, ms, _, kind, key, entry, tk, out, rule, split in chosen:
            items.append({"kind": kind, "key": list(key), "mention": entry["info"], "plays": plays,
                          "ms": ms, "rule": rule, "split": split, "proposed": out["target"],
                              "shown": out["shown"] or out["target"],
                          "alternatives": _alternatives(entry["info"], tk, indexes, targets, recordings),
                          "label": None})
    return items


def item_id(item):
    return json.dumps([item["kind"], item["key"]], sort_keys=True)


def load_file(path):
    path = Path(path)
    if not path.exists():
        return {"version": VERSION, "items": []}
    data = json.loads(path.read_text("utf-8"))
    if data.get("version") != VERSION:
        raise SystemExit(f"unsupported label file version: {data.get('version')!r}")
    return data


def save_file(path, data):
    write_json_atomic(path, data, indent=1)


def merge(existing, fresh):
    """Fresh sample items, but keep every labelled item from ``existing`` unchanged."""
    labelled = {item_id(i): i for i in existing if i.get("label")}
    merged = dict(labelled)
    for item in fresh:
        merged.setdefault(item_id(item), item)
    return list(merged.values())


def _describe(t):
    if t is None:
        return "(unlinked)"
    return f"{t['title']} | {t['artist']} | {t['album']} | {_dur(t['duration_ms'])}"


def _dur(ms):
    return "?" if ms is None else f"{ms / 1000:.1f}s"


def _show(item, n, total, out):
    m = item["mention"]
    out(f"\n[{n}/{total}] {item['kind']}  rule={item['rule']}  plays={item['plays']}  "
        f"time={_dur(item['ms'])}" + ("  SPLIT" if item["split"] else ""))
    if item["kind"] == "activity":
        out(f"  heard   : {m['title']} | {m['artist']} | {m['album']} | {_dur(m['duration_ms'])}")
    else:
        out(f"  daily   : {m['raw_track_id']} | {m['description']}")
    out(f"  matched : {_describe(item.get('shown') or item['proposed'])}")
    for i, alt in enumerate(item["alternatives"], 1):
        out(f"  {i}) {_describe(alt)}")
    out("  y correct, n wrong (none fit), 1-5 alternative, u unsure, s skip, q quit")


def review(path, input_fn=input, out=print):
    data = load_file(path)
    items = data["items"]
    skipped = set()
    while True:
        todo = [i for i, it in enumerate(items) if not it["label"] and i not in skipped]
        if not todo:
            out("nothing left to label")
            return
        idx = todo[0]
        item = items[idx]
        _show(item, sum(1 for it in items if it["label"]) + 1, len(items), out)
        while True:
            try:
                key = input_fn("> ").strip().lower()
            except EOFError:
                key = "q"
            if key == "q":
                return
            if key == "s":
                skipped.add(idx)
                break
            label = None
            if key == "y":
                label = {"verdict": "correct", "target": item["proposed"]}
            elif key == "n":
                label = {"verdict": "wrong", "target": None}
            elif key == "u":
                label = {"verdict": "unsure", "target": None}
            elif key.isdigit() and 1 <= int(key) <= len(item["alternatives"]):
                label = {"verdict": "alt", "target": item["alternatives"][int(key) - 1]}
            if label:
                item["label"] = label
                save_file(path, data)
                break


def classify(item, now, recordings):
    """Return the scoring category for one labelled item given the current resolution."""
    label = item["label"]
    if label["verdict"] == "unsure":
        return "undecided"
    if now is None:
        return "not_found"
    cur, _, _, _ = majority(now)

    def same(a, b):
        return a == b or (a is not None and b is not None and bool(recordings.get(a, set()) & recordings.get(b, set())))

    if label["verdict"] == "wrong":
        if cur is None:
            return "correctly_unlinked" if item["proposed"] is not None else "undecided"
        return "wrong" if same(cur, target_key(item["proposed"])) else "undecided"
    truth = target_key(label["target"])
    if truth is None:
        return "correctly_unlinked" if cur is None else "wrong"
    if cur is None:
        return "missed"
    return "correct" if same(cur, truth) else "wrong"


def score(path, db):
    data = load_file(path)
    mentions, _, recordings = load_resolution(db)
    per_rule, regressions, split = {}, 0, 0
    items = data["items"]
    for item in items:
        if not item["label"]:
            continue
        now = mentions.get((item["kind"], tuple(item["key"])))
        cat = classify(item, now, recordings)
        row = per_rule.setdefault(item["rule"], dict.fromkeys(CATEGORIES, 0) | {"labelled": 0, "split": 0})
        row[cat] += 1
        row["labelled"] += 1
        if now is not None and majority(now)[3]:
            row["split"] += 1
        was_correct = item["label"]["verdict"] == "correct"
        if was_correct and cat in ("wrong", "missed"):
            regressions += 1
    total = dict.fromkeys(CATEGORIES, 0) | {"labelled": 0, "split": 0}
    for row in per_rule.values():
        for k, v in row.items():
            total[k] += v
    return {"items": len(items), "labelled": total["labelled"], "regressions": regressions,
            "overall": total, "rules": dict(sorted(per_rule.items()))}


def format_score(result):
    def line(name, row):
        n = row["labelled"]
        parts = " ".join(f"{c}={row[c]}/{n}" for c in CATEGORIES)
        return f"{name:<32} labelled={n} {parts} split={row['split']}/{n}"

    lines = [f"labelled {result['labelled']} of {result['items']} items; "
             f"regressions {result['regressions']}/{result['labelled']}"]
    lines += [line(rule, row) for rule, row in result["rules"].items()]
    lines.append(line("OVERALL", result["overall"]))
    return "\n".join(lines)


def _connect(path):
    return duckdb.connect(str(path), read_only=True)


def cmd_sample(args):
    db = _connect(args.database)
    try:
        fresh = build_sample(db, args.per_rule, args.seed)
    finally:
        db.close()
    existing = load_file(args.out)["items"]
    items = merge(existing, fresh)
    save_file(args.out, {"version": VERSION, "items": items})
    counts = {}
    for it in items:
        counts[(it["kind"], it["rule"])] = counts.get((it["kind"], it["rule"]), 0) + 1
    for (kind, rule), n in sorted(counts.items()):
        print(f"{kind:<9} {rule:<32} {n}")
    print(f"{len(items)} items -> {args.out}")


def cmd_review(args):
    review(args.file)


def cmd_score(args):
    db = _connect(args.database)
    try:
        result = score(args.file, db)
    finally:
        db.close()
    print(json.dumps(result, indent=1) if args.json else format_score(result))
    return 1 if args.fail_on_regression and result["regressions"] else 0


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("sample")
    s.add_argument("--database", required=True)
    s.add_argument("--out", default=str(DEFAULT_FILE))
    s.add_argument("--per-rule", type=int, default=15)
    s.add_argument("--seed", type=int, default=0)
    s.set_defaults(func=cmd_sample)
    r = sub.add_parser("review")
    r.add_argument("--file", default=str(DEFAULT_FILE))
    r.set_defaults(func=cmd_review)
    c = sub.add_parser("score")
    c.add_argument("--file", default=str(DEFAULT_FILE))
    c.add_argument("--database", required=True)
    c.add_argument("--json", action="store_true")
    c.add_argument("--fail-on-regression", action="store_true")
    c.set_defaults(func=cmd_score)
    args = p.parse_args(argv)
    return args.func(args) or 0


if __name__ == "__main__":
    sys.exit(main())
