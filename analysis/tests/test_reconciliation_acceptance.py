#!/usr/bin/env python3
"""Adversarial synthetic acceptance tests for recording reconciliation.

Tests the shared offline reconciliation contract across:
- ``recording_sources.load_candidates(root)`` / ``load_supplemental(...)``
- ``recording_identity.Resolver(candidates).resolve(query)``
- ``reconcile`` CLI/pipeline (observed vs inferred separation, totals, privacy)
- ``recording_validation`` CLI (masking, negative controls, aggregate output)
- Isolation from ML training/evaluation modules (``ml_data``, ``ml_contract``)

All fixtures are isolated and synthetic. No network calls, private exports,
production snapshots, or real ML fits are used.
"""

from __future__ import annotations

import ast
import contextlib
import csv
import importlib
import io
import json
import re
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from typing import Any, Callable
from unittest import mock

ANALYSIS_DIR = Path(__file__).resolve().parent.parent
if str(ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(ANALYSIS_DIR))

from amstats.ingestion import library  # noqa: E402
from amstats.discovery import ml_data  # noqa: E402

CANDIDATE_KEYS = frozenset(
    {
        "title",
        "artist",
        "album",
        "genre",
        "duration_ms",
        "isrc",
        "catalog_id",
        "source",
    }
)
QUERY_KEYS = CANDIDATE_KEYS | {"item_type"}
RESULT_KEYS = frozenset(
    {
        "status",
        "artist",
        "genre",
        "recording_key",
        "reason",
        "evidence",
    }
)
VALID_STATUSES = frozenset({"confirmed", "probable", "ambiguous", "unresolved"})
STRUCTURAL_ITEM_TYPES = (
    "AGGREGATE_NON_CATALOG_PLAY_TIME",
    "STREAM",
    "TIMED_METADATA_PING",
)
DISLIKE_TERMS = ("dislike", "hated", "unwanted", "rejected_by_user")
ISRC_PATTERN = re.compile(r"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$")
ML_MODULES = frozenset(
    {"ml_contract", "ml_data", "ml_baselines", "ml_benchmark", "ml_lifecycle", "ml_vectors"}
)
SENTINEL_SECRETS = (
    "Synth Artist Alpha",
    "Synth Artist Beta",
    "Synth Track One",
    "Synth Track Two",
    "Synth Album One",
    "USZZZ2400001",
    "999000111222",
)


_MODULE_LOCATIONS = {
    "recording_sources": "amstats.ingestion.recording_sources",
    "recording_identity": "amstats.identity.recording_identity",
    "reconcile": "amstats.identity.reconcile",
    "recording_validation": "amstats.validation.recording_validation",
    "ml_contract": "amstats.discovery.ml_contract",
    "ml_data": "amstats.discovery.ml_data",
    "ml_vectors": "amstats.discovery.ml_vectors",
    "ml_baselines": "experiments.ml_baselines",
    "ml_benchmark": "experiments.ml_benchmark",
    "ml_lifecycle": "experiments.ml_lifecycle",
}


def _try_import(name: str) -> Any | None:
    target = _MODULE_LOCATIONS.get(name, name)
    try:
        return importlib.import_module(target)
    except ModuleNotFoundError as exc:
        if exc.name in {name, target}:
            return None
        raise


recording_sources = _try_import("recording_sources")
recording_identity = _try_import("recording_identity")
reconcile = _try_import("reconcile")
recording_validation = _try_import("recording_validation")


def normalize_isrc(value: str | None) -> str | None:
    """Return compact uppercase ISO-3901 ISRC or None when invalid."""
    if not isinstance(value, str):
        return None
    compact = re.sub(r"[\s-]+", "", value).upper()
    if not ISRC_PATTERN.fullmatch(compact):
        return None
    return compact


def make_candidate(
    *,
    title: str | None = "Synth Track One",
    artist: str | None = "Synth Artist Alpha",
    album: str | None = "Synth Album One",
    genre: str | None = "Synthpop",
    duration_ms: int | None = 200_000,
    isrc: str | None = "USZZZ2400001",
    catalog_id: str | None = "999000111222",
    source: str | None = "library_tracks",
) -> dict[str, Any]:
    return {
        "title": title,
        "artist": artist,
        "album": album,
        "genre": genre,
        "duration_ms": duration_ms,
        "isrc": isrc,
        "catalog_id": catalog_id,
        "source": source,
    }


def make_query(
    *,
    title: str | None = "Synth Track One",
    artist: str | None = None,
    album: str | None = "Synth Album One",
    genre: str | None = None,
    duration_ms: int | None = 200_000,
    isrc: str | None = None,
    catalog_id: str | None = None,
    source: str | None = "play_activity",
    item_type: str | None = "ITUNES_STORE_CONTENT",
) -> dict[str, Any]:
    row = make_candidate(
        title=title,
        artist=artist,
        album=album,
        genre=genre,
        duration_ms=duration_ms,
        isrc=isrc,
        catalog_id=catalog_id,
        source=source,
    )
    row["item_type"] = item_type
    return row


def _norm_basic(value: str | None) -> str:
    return library.normalize_text(value) if value is not None else ""


def validate_candidate_schema(candidate: Any) -> list[str]:
    """Return list of schema violations for a candidate dict."""
    errors: list[str] = []
    if not isinstance(candidate, dict):
        return [f"candidate must be dict, got {type(candidate).__name__}"]
    keys = set(candidate.keys())
    if keys != CANDIDATE_KEYS:
        missing = sorted(CANDIDATE_KEYS - keys)
        extra = sorted(keys - CANDIDATE_KEYS)
        errors.append(f"candidate keys mismatch: missing={missing} extra={extra}")
    for field in ("title", "artist", "album", "genre", "isrc", "catalog_id", "source"):
        if field in candidate and candidate[field] is not None and not isinstance(candidate[field], str):
            errors.append(
                f"candidate[{field!r}] must be str or None, got {type(candidate[field]).__name__}"
            )
    if "duration_ms" in candidate and candidate["duration_ms"] is not None:
        dur = candidate["duration_ms"]
        if isinstance(dur, bool) or not isinstance(dur, int):
            errors.append(f"candidate['duration_ms'] must be int or None, got {type(dur).__name__}")
    return errors


def validate_result_schema(result: Any) -> list[str]:
    """Return list of schema violations for a Resolver.resolve result dict."""
    errors: list[str] = []
    if not isinstance(result, dict):
        return [f"result must be dict, got {type(result).__name__}"]
    keys = set(result.keys())
    if keys != RESULT_KEYS:
        missing = sorted(RESULT_KEYS - keys)
        extra = sorted(keys - RESULT_KEYS)
        errors.append(f"result keys mismatch: missing={missing} extra={extra}")
    status = result.get("status")
    if status not in VALID_STATUSES:
        errors.append(f"invalid status: {status!r}")
    for field in ("artist", "genre", "recording_key"):
        val = result.get(field)
        if val is not None and not isinstance(val, str):
            errors.append(f"result[{field!r}] must be str or None, got {type(val).__name__}")
    reason = result.get("reason")
    if not isinstance(reason, str) or not reason.strip() or any(ch.isspace() for ch in reason):
        errors.append(f"reason must be non-empty short machine code, got {reason!r}")
    elif len(reason) > 80:
        errors.append(f"reason too long ({len(reason)} chars): {reason!r}")
    evidence = result.get("evidence")
    if not isinstance(evidence, list) or not all(isinstance(item, str) for item in evidence):
        errors.append(f"evidence must be list[str], got {type(evidence).__name__}")
    if status == "confirmed" and not result.get("recording_key"):
        errors.append("confirmed status requires non-empty recording_key")
    if status in ("ambiguous", "unresolved") and result.get("recording_key") is not None:
        errors.append(f"{status} status must not emit recording_key")
    return errors


def _assert_no_dislike_language(testcase: unittest.TestCase, result: dict[str, Any]) -> None:
    text = " ".join([result.get("reason") or "", *(result.get("evidence") or [])]).casefold()
    for term in DISLIKE_TERMS:
        testcase.assertNotIn(term, text, f"result must not infer dislike language ({term!r}): {result!r}")


def _assert_known_fields_preserved(
    testcase: unittest.TestCase,
    query: dict[str, Any],
    result: dict[str, Any],
) -> None:
    if query.get("artist") is not None:
        testcase.assertEqual(
            result.get("artist"),
            query["artist"],
            f"known artist overwritten: query={query!r} result={result!r}",
        )
    if query.get("genre") is not None:
        testcase.assertEqual(
            result.get("genre"),
            query["genre"],
            f"known genre overwritten: query={query!r} result={result!r}",
        )


def _assert_not_confirmed_without_key_leak(
    testcase: unittest.TestCase,
    result: dict[str, Any],
    msg: str = "",
) -> None:
    testcase.assertNotEqual(result["status"], "confirmed", f"{msg} result={result!r}")
    testcase.assertIsNone(result["recording_key"], f"{msg} result={result!r}")


def _imported_module_names(path: Path) -> set[str]:
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    names: set[str] = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                names.add(alias.name.split(".")[0])
                names.add(alias.name.split(".")[-1])
        elif isinstance(node, ast.ImportFrom):
            if node.module:
                names.add(node.module.split(".")[0])
                names.add(node.module.split(".")[-1])
            for alias in node.names:
                names.add(alias.name)
    return names


def _write_json_zip(path: Path, payload: object) -> None:
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.writestr(path.name[: -len(".zip")], json.dumps(payload))


def _write_synthetic_export(
    root: Path,
    *,
    tracks: list[dict[str, Any]],
    play_rows: list[dict[str, str]],
    daily_rows: list[dict[str, str]],
) -> Path:
    activity = root / "Apple Music Activity"
    activity.mkdir(parents=True, exist_ok=True)
    _write_json_zip(activity / library.TRACKS_ZIP, tracks)
    _write_json_zip(activity / library.PLAYLISTS_ZIP, [])

    play_header = [
        "Event Type",
        "Media Type",
        "Event Start Timestamp",
        "UTC Offset In Seconds",
        "Play Duration Milliseconds",
        "Media Duration In Milliseconds",
        "Song Name",
        "Album Name",
        "Item Type",
    ]
    with (activity / library.PLAY_ACTIVITY_CSV).open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=play_header)
        writer.writeheader()
        writer.writerows(play_rows)

    daily_header = [
        "Date Played",
        "Track Description",
        "Track Identifier",
        "Play Duration Milliseconds",
    ]
    with (activity / library.DAILY_TRACKS_CSV).open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=daily_header)
        writer.writeheader()
        writer.writerows(daily_rows)

    return root


def _write_synthetic_music_snapshot(path: Path, tracks: list[dict[str, Any]]) -> Path:
    path.write_text(json.dumps({"schemaVersion": 1, "tracks": tracks}), encoding="utf-8")
    return path


def _write_synthetic_itunes_cache(path: Path, entries: dict[str, dict[str, Any]]) -> Path:
    path.write_text(
        json.dumps(
            {
                "schemaVersion": 1,
                "provider": "itunes-lookup",
                "entries": entries,
            }
        ),
        encoding="utf-8",
    )
    return path


class _CompliantMockResolver:
    """Minimal reference resolver used only to self-test the acceptance harness."""

    def __init__(self, candidates: list[dict[str, Any]]) -> None:
        self._candidates = [dict(c) for c in candidates]

    def resolve(self, query: dict[str, Any]) -> dict[str, Any]:
        artist = query.get("artist")
        genre = query.get("genre")
        item_type = (query.get("item_type") or "").strip().upper()
        if item_type in STRUCTURAL_ITEM_TYPES:
            return self._out("unresolved", artist, genre, None, "non_catalog_item", [])
        if not self._candidates:
            return self._out("unresolved", artist, genre, None, "no_candidates", [])

        q_title = _norm_basic(query.get("title"))
        q_album = _norm_basic(query.get("album"))
        q_artist = _norm_basic(artist)
        q_genre = _norm_basic(genre)
        q_dur = query.get("duration_ms")
        q_isrc = normalize_isrc(query.get("isrc"))

        if not q_title:
            return self._out("unresolved", artist, genre, None, "missing_title", [])
        if not q_album and not q_isrc:
            return self._out("unresolved", artist, genre, None, "missing_album", [])

        if q_isrc:
            isrc_hits = [c for c in self._candidates if normalize_isrc(c.get("isrc")) == q_isrc]
            if not isrc_hits:
                return self._out("unresolved", artist, genre, None, "isrc_no_match", [])
            valid_hits = []
            for cand in isrc_hits:
                c_title = _norm_basic(cand.get("title"))
                c_artist = _norm_basic(cand.get("artist"))
                c_dur = cand.get("duration_ms")
                if c_title != q_title:
                    return self._out("unresolved", artist, genre, None, "isrc_title_conflict", ["isrc_mismatch"])
                if q_artist and c_artist and c_artist != q_artist:
                    return self._out("unresolved", artist, genre, None, "isrc_artist_conflict", ["isrc_mismatch"])
                if isinstance(q_dur, int) and q_dur > 0 and isinstance(c_dur, int) and c_dur > 0:
                    if abs(q_dur - c_dur) > 1000:
                        return self._out("unresolved", artist, genre, None, "isrc_duration_conflict", ["isrc_mismatch"])
                if q_genre and _norm_basic(cand.get("genre")) and _norm_basic(cand.get("genre")) != q_genre:
                    return self._out("unresolved", artist, genre, None, "genre_conflict", ["isrc_mismatch"])
                valid_hits.append(cand)
            distinct_identities = {
                (_norm_basic(c.get("artist")), _norm_basic(c.get("title")))
                for c in valid_hits
            }
            if len(distinct_identities) > 1:
                return self._out("ambiguous", artist, genre, None, "isrc_collision", ["collision"])
            chosen = valid_hits[0]
            if q_artist and not _norm_basic(chosen.get("artist")):
                return self._out("unresolved", artist, genre, None, "artist_missing", [])
            out_artist = artist if artist is not None else chosen.get("artist")
            out_genre = genre if genre is not None else chosen.get("genre")
            if q_album and _norm_basic(chosen.get("album")) != q_album:
                return self._out("probable", out_artist, out_genre, None, "alternate_edition", ["isrc_exact"])
            if not q_dur or q_dur <= 0 or not chosen.get("duration_ms"):
                return self._out("probable", out_artist, out_genre, None, "missing_duration", ["isrc_exact"])
            return self._out("confirmed", out_artist, out_genre, f"isrc:{q_isrc}", "isrc_corroborated", ["isrc_exact"])

        matches = [
            c
            for c in self._candidates
            if _norm_basic(c.get("title")) == q_title and _norm_basic(c.get("album")) == q_album
        ]
        if not matches:
            return self._out("unresolved", artist, genre, None, "no_match", [])
        artists = {_norm_basic(c.get("artist")) for c in matches}
        if len(artists) > 1 and not q_artist:
            return self._out("ambiguous", artist, genre, None, "artist_collision", ["multiple_artists"])
        if q_artist:
            matches = [c for c in matches if _norm_basic(c.get("artist")) == q_artist]
            if not matches:
                return self._out("unresolved", artist, genre, None, "artist_conflict", ["artist_mismatch"])
        if isinstance(q_dur, int) and q_dur > 0:
            dur_matches = [
                c
                for c in matches
                if not isinstance(c.get("duration_ms"), int)
                or c["duration_ms"] <= 0
                or abs(c["duration_ms"] - q_dur) <= 1000
            ]
            if not dur_matches:
                return self._out("unresolved", artist, genre, None, "duration_conflict", ["duration_mismatch"])
            matches = dur_matches
        genres = {_norm_basic(c.get("genre")) for c in matches if _norm_basic(c.get("genre"))}
        if q_genre and any(g != q_genre for g in genres):
            return self._out("unresolved", artist, genre, None, "genre_conflict", ["genre_mismatch"])
        if len(genres) > 1:
            return self._out("ambiguous", artist, genre, None, "genre_collision", ["multiple_genres"])
        isrcs = {normalize_isrc(c.get("isrc")) for c in matches if normalize_isrc(c.get("isrc"))}
        if len(isrcs) > 1:
            return self._out("ambiguous", artist, genre, None, "isrc_conflict", ["multiple_isrcs"])
        chosen = matches[0]
        out_artist = artist if artist is not None else chosen.get("artist")
        out_genre = genre if genre is not None else chosen.get("genre")
        return self._out("probable", out_artist, out_genre, None, "metadata_probable", ["exact_title_album"])

    @staticmethod
    def _out(
        status: str,
        artist: str | None,
        genre: str | None,
        recording_key: str | None,
        reason: str,
        evidence: list[str],
    ) -> dict[str, Any]:
        return {
            "status": status,
            "artist": artist,
            "genre": genre,
            "recording_key": recording_key,
            "reason": reason,
            "evidence": evidence,
        }


def _run_resolver_adversarial_suite(
    testcase: unittest.TestCase,
    resolver_cls: Callable[[list[dict[str, Any]]], Any],
    *,
    use_subtests: bool = True,
) -> None:
    """Shared adversarial contract checks executed against any Resolver."""

    def case_ctx(**kwargs: Any) -> Any:
        return testcase.subTest(**kwargs) if use_subtests else contextlib.nullcontext()

    def resolve(candidates: list[dict[str, Any]], query: dict[str, Any]) -> dict[str, Any]:
        cand_snapshot = json.dumps(candidates, sort_keys=True)
        query_snapshot = json.dumps(query, sort_keys=True)
        result = resolver_cls(candidates).resolve(query)
        testcase.assertEqual(json.dumps(candidates, sort_keys=True), cand_snapshot, "Resolver mutated candidates")
        testcase.assertEqual(json.dumps(query, sort_keys=True), query_snapshot, "Resolver mutated query")
        errors = validate_result_schema(result)
        testcase.assertEqual(errors, [], f"schema errors {errors} for result={result!r}")
        _assert_known_fields_preserved(testcase, query, result)
        _assert_no_dislike_language(testcase, result)
        return result

    # 1. False ISRC matches: artist, title, version/remix, duration (>1000ms)
    base_cand = make_candidate(
        title="Synth Track One",
        artist="Synth Artist Alpha",
        album="Synth Album One",
        genre="Synthpop",
        duration_ms=200_000,
        isrc="USZZZ2400001",
    )
    false_isrc_queries = [
        ("artist_conflict", make_query(artist="Synth Artist Beta", isrc="USZZZ2400001")),
        ("title_conflict", make_query(title="Completely Different Song", artist="Synth Artist Alpha", isrc="USZZZ2400001")),
        ("remix_conflict", make_query(title="Synth Track One (Club Remix)", artist="Synth Artist Alpha", isrc="USZZZ2400001")),
        ("live_conflict", make_query(title="Synth Track One (Live)", artist="Synth Artist Alpha", isrc="USZZZ2400001")),
        ("duration_over_1s", make_query(artist="Synth Artist Alpha", duration_ms=201_001, isrc="USZZZ2400001")),
        ("duration_under_1s", make_query(artist="Synth Artist Alpha", duration_ms=198_999, isrc="USZZZ2400001")),
    ]
    for label, query in false_isrc_queries:
        with case_ctx(case=f"false_isrc_{label}"):
            res = resolve([base_cand], query)
            _assert_not_confirmed_without_key_leak(testcase, res, msg=label)
            if query.get("genre") is None:
                testcase.assertIsNone(res["genre"], f"false ISRC leaked genre in {label}: {res!r}")

    # 2. Invalid/placeholder ISRCs must never produce confirmed recording_key
    for bad_isrc in ("", "   ", "INVALID", "000000000000", "123456789012", "USZZZ240000", "USZZZ24000011", "USZZZ240000A"):
        with case_ctx(case="invalid_isrc", isrc=bad_isrc):
            cand = make_candidate(isrc=bad_isrc)
            query = make_query(artist="Synth Artist Alpha", isrc=bad_isrc)
            res = resolve([cand], query)
            _assert_not_confirmed_without_key_leak(testcase, res, msg=f"invalid ISRC {bad_isrc!r}")

    # 3. ISRC collision across distinct artists or titles
    collision_cands = [
        make_candidate(artist="Synth Artist Alpha", isrc="USZZZ2400001", source="src_a"),
        make_candidate(artist="Synth Artist Beta", isrc="USZZZ2400001", source="src_b"),
    ]
    res = resolve(collision_cands, make_query(artist=None, isrc="USZZZ2400001"))
    _assert_not_confirmed_without_key_leak(testcase, res, msg="isrc_collision")
    testcase.assertIsNone(res["artist"])
    testcase.assertIsNone(res["genre"])

    # 4. Missing album must never merge on title alone
    for query in (
        make_query(album=None, artist=None, duration_ms=None, isrc=None),
        make_query(album="", artist=None, duration_ms=200_000, isrc=None),
    ):
        with case_ctx(case="missing_album", album=query["album"], duration=query["duration_ms"]):
            res = resolve([base_cand], query)
            _assert_not_confirmed_without_key_leak(testcase, res, msg="missing_album")
            testcase.assertIsNone(res["artist"])
            testcase.assertIsNone(res["genre"])

    # 5. Same title, different artist (both unattributed and conflicting)
    same_title_cands = [
        make_candidate(title="Echoes", artist="Synth Artist Alpha", album="Shared Album", genre="Rock", isrc="USZZZ2400002"),
        make_candidate(title="Echoes", artist="Synth Artist Beta", album="Shared Album", genre="Jazz", isrc="USZZZ2400003"),
    ]
    res = resolve(same_title_cands, make_query(title="Echoes", album="Shared Album", artist=None))
    _assert_not_confirmed_without_key_leak(testcase, res, msg="same_title_diff_artist_ambiguous")
    testcase.assertIsNone(res["artist"])
    testcase.assertIsNone(res["genre"])

    res = resolve(
        [same_title_cands[0]],
        make_query(title="Echoes", album="Shared Album", artist="Synth Artist Beta"),
    )
    _assert_not_confirmed_without_key_leak(testcase, res, msg="same_title_diff_artist_conflict")
    testcase.assertEqual(res["artist"], "Synth Artist Beta")
    testcase.assertIsNone(res["genre"])

    # 6. Remix / version / edition qualifiers never stripped
    version_variants = (
        "Synth Track One (Club Remix)",
        "Synth Track One (Radio Edit)",
        "Synth Track One (Extended Mix)",
        "Synth Track One (Live at Hall)",
        "Synth Track One (Acoustic)",
        "Synth Track One (Instrumental)",
        "Synth Track One (Clean)",
        "Synth Track One (Explicit)",
        "Synth Track One [Remastered 2024]",
        "Synth Track One (feat. Synth Guest)",
    )
    for variant in version_variants:
        with case_ctx(case="version_qualifier", variant=variant):
            res = resolve([base_cand], make_query(title=variant, artist="Synth Artist Alpha"))
            _assert_not_confirmed_without_key_leak(testcase, res, msg=f"stripped {variant!r}")
            testcase.assertIsNone(res["genre"])

    # 7. Alternate release / edition preserved (never silently confirmed as same release)
    deluxe_cand = make_candidate(
        title="Synth Track One",
        artist="Synth Artist Alpha",
        album="Synth Album One (Deluxe Edition)",
        genre="Synthpop",
        duration_ms=200_000,
        isrc="USZZZ2400001",
    )
    res = resolve(
        [deluxe_cand],
        make_query(
            title="Synth Track One",
            artist="Synth Artist Alpha",
            album="Synth Album One",
            duration_ms=200_000,
            isrc="USZZZ2400001",
        ),
    )
    _assert_not_confirmed_without_key_leak(testcase, res, msg="alternate_edition_must_not_confirm")

    # 8. Conflicting duration (>1000ms) without ISRC
    res = resolve([base_cand], make_query(artist="Synth Artist Alpha", duration_ms=201_001))
    _assert_not_confirmed_without_key_leak(testcase, res, msg="duration_conflict_no_isrc")
    testcase.assertIsNone(res["genre"])

    # 9. Known genre conflict must never override query genre
    res = resolve([base_cand], make_query(artist="Synth Artist Alpha", genre="Classical", isrc="USZZZ2400001"))
    _assert_not_confirmed_without_key_leak(testcase, res, msg="genre_conflict")
    testcase.assertEqual(res["genre"], "Classical")

    # 10. Structural non-catalog item types never confirm or leak metadata
    for item_type in STRUCTURAL_ITEM_TYPES:
        with case_ctx(case="structural_item_type", item_type=item_type):
            res = resolve(
                [base_cand],
                make_query(
                    artist="Synth Artist Alpha",
                    duration_ms=200_000,
                    isrc="USZZZ2400001",
                    item_type=item_type,
                ),
            )
            _assert_not_confirmed_without_key_leak(testcase, res, msg=f"noncatalog {item_type}")
            testcase.assertIsNone(res["genre"])

    # 11. Empty library never implies dislike
    res = resolve([], make_query(title="Not In Library", album="Unknown Album"))
    testcase.assertEqual(res["status"], "unresolved")
    testcase.assertIsNone(res["recording_key"])
    testcase.assertIsNone(res["artist"])
    testcase.assertIsNone(res["genre"])

    # 12. Valid corroborated ISRC with exact boundary 1000ms confirms
    res = resolve(
        [base_cand],
        make_query(artist="Synth Artist Alpha", duration_ms=201_000, isrc="us-zzz-24-00001"),
    )
    testcase.assertEqual(res["status"], "confirmed", f"valid corroborated ISRC failed: {res!r}")
    testcase.assertTrue(bool(res["recording_key"]))
    testcase.assertEqual(res["genre"], "Synthpop")

    # 13. Conflicting multiple ISRCs on same metadata must not confirm
    conflicting_isrcs = [
        make_candidate(isrc="USZZZ2400010", source="src_a"),
        make_candidate(isrc="USZZZ2400011", source="src_b"),
    ]
    res = resolve(conflicting_isrcs, make_query(artist="Synth Artist Alpha", duration_ms=200_000))
    _assert_not_confirmed_without_key_leak(testcase, res, msg="conflicting_isrcs")


class AcceptanceHarnessSelfTest(unittest.TestCase):
    """Prove schema validators and adversarial checks pass valid mocks and catch bugs."""

    def test_compliant_mock_passes_full_adversarial_suite(self) -> None:
        fake_identity = mock.Mock(Resolver=_CompliantMockResolver)
        fake_sources = mock.Mock(load_candidates=lambda _root: [make_candidate()])
        with mock.patch.dict(
            sys.modules,
            {"recording_identity": fake_identity, "recording_sources": fake_sources},
        ):
            loaded = sys.modules["recording_sources"].load_candidates(Path("unused"))
            self.assertEqual(len(loaded), 1)
            for row in loaded:
                self.assertEqual(validate_candidate_schema(row), [])
            _run_resolver_adversarial_suite(self, sys.modules["recording_identity"].Resolver)

    def test_schema_validator_rejects_bad_candidate_types(self) -> None:
        bad_cases = [
            ("missing_key", {k: v for k, v in make_candidate().items() if k != "source"}),
            ("int_isrc", make_candidate(isrc=123456)),  # type: ignore[arg-type]
            ("int_catalog_id", make_candidate(catalog_id=999)),  # type: ignore[arg-type]
            ("bool_duration", make_candidate(duration_ms=True)),  # type: ignore[arg-type]
            ("float_duration", make_candidate(duration_ms=200.5)),  # type: ignore[arg-type]
            ("str_duration", make_candidate(duration_ms="200000")),  # type: ignore[arg-type]
        ]
        for label, bad in bad_cases:
            with self.subTest(case=label):
                self.assertTrue(validate_candidate_schema(bad), f"missed bad candidate {label}")

    def test_schema_validator_rejects_bad_result_shapes(self) -> None:
        valid = _CompliantMockResolver._out("unresolved", None, None, None, "no_match", [])
        self.assertEqual(validate_result_schema(valid), [])
        bad_cases = [
            ("bad_status", {**valid, "status": "exact"}),
            ("confirmed_null_key", {**valid, "status": "confirmed", "recording_key": None}),
            ("unresolved_with_key", {**valid, "recording_key": "isrc:USZZZ2400001"}),
            ("str_evidence", {**valid, "evidence": "exact"}),
            ("non_str_evidence", {**valid, "evidence": [123]}),
            ("space_in_reason", {**valid, "reason": "bad reason"}),
            ("missing_key", {k: v for k, v in valid.items() if k != "evidence"}),
        ]
        for label, bad in bad_cases:
            with self.subTest(case=label):
                self.assertTrue(validate_result_schema(bad), f"missed bad result {label}")

    def test_adversarial_suite_catches_buggy_resolvers(self) -> None:
        class TitleOnlyMerger(_CompliantMockResolver):
            def resolve(self, query: dict[str, Any]) -> dict[str, Any]:
                if not query.get("album"):
                    return self._out("confirmed", "Synth Artist Alpha", "Synthpop", "isrc:USZZZ2400001", "title_only", ["title"])
                return super().resolve(query)

        class RemixStripper(_CompliantMockResolver):
            def resolve(self, query: dict[str, Any]) -> dict[str, Any]:
                stripped = dict(query)
                if isinstance(stripped.get("title"), str):
                    stripped["title"] = stripped["title"].split("(")[0].strip()
                return super().resolve(stripped)

        class FalseIsrcTrust(_CompliantMockResolver):
            def resolve(self, query: dict[str, Any]) -> dict[str, Any]:
                if query.get("isrc") == "USZZZ2400001":
                    return self._out("confirmed", "Synth Artist Alpha", "Synthpop", "isrc:USZZZ2400001", "blind_isrc", ["isrc"])
                return super().resolve(query)

        class GenreOverrider(_CompliantMockResolver):
            def resolve(self, query: dict[str, Any]) -> dict[str, Any]:
                res = super().resolve(query)
                if query.get("genre") == "Classical":
                    res["genre"] = "Synthpop"
                return res

        class DislikeInferencer(_CompliantMockResolver):
            def resolve(self, query: dict[str, Any]) -> dict[str, Any]:
                res = super().resolve(query)
                if not self._candidates:
                    res["evidence"] = ["absent_library_implies_dislike"]
                return res

        for name, buggy_cls in (
            ("title_only", TitleOnlyMerger),
            ("remix_stripper", RemixStripper),
            ("false_isrc", FalseIsrcTrust),
            ("genre_override", GenreOverrider),
            ("dislike_inferencer", DislikeInferencer),
        ):
            with self.subTest(buggy=name):
                with self.assertRaises(AssertionError, msg=f"suite failed to catch {name}"):
                    _run_resolver_adversarial_suite(self, buggy_cls, use_subtests=False)


@unittest.skipUnless(recording_identity is not None, "recording_identity module not integrated yet")
class RecordingIdentityAcceptanceTest(unittest.TestCase):
    def test_adversarial_contract(self) -> None:
        _run_resolver_adversarial_suite(self, recording_identity.Resolver)

    def test_order_independence_on_conflicts(self) -> None:
        cands = [
            make_candidate(artist="Synth Artist Alpha", genre="Rock", isrc="USZZZ2400020", source="s1"),
            make_candidate(artist="Synth Artist Beta", genre="Jazz", isrc="USZZZ2400021", source="s2"),
        ]
        query = make_query(artist=None, genre=None, duration_ms=200_000)
        forward = recording_identity.Resolver(cands).resolve(query)
        reverse = recording_identity.Resolver(list(reversed(cands))).resolve(query)
        self.assertEqual(forward["status"], reverse["status"])
        self.assertEqual(forward["artist"], reverse["artist"])
        self.assertEqual(forward["genre"], reverse["genre"])
        self.assertEqual(forward["recording_key"], reverse["recording_key"])
        _assert_not_confirmed_without_key_leak(self, forward, msg="order_independence")


@unittest.skipUnless(recording_sources is not None, "recording_sources module not integrated yet")
class RecordingSourcesAcceptanceTest(unittest.TestCase):
    def test_load_candidates_schema_and_provenance_on_synthetic_export(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = _write_synthetic_export(
                Path(tmp),
                tracks=[
                    {
                        "Title": "Synth Track One",
                        "Artist": "Synth Artist Alpha",
                        "Album": "Synth Album One",
                        "Genre": "Synthpop",
                        "Track Duration": 200_000,
                        "Apple Music Track Identifier": 999000111222,
                    },
                    {
                        "Title": "Synth Track One",
                        "Artist": "Synth Artist Beta",
                        "Album": "Synth Album One",
                        "Genre": "Jazz",
                        "Track Duration": 205_000,
                        "Apple Music Track Identifier": 999000111333,
                    },
                ],
                play_rows=[],
                daily_rows=[
                    {
                        "Date Played": "20240101",
                        "Track Description": "Synth Artist Alpha - Synth Track One",
                        "Track Identifier": "999000111222",
                        "Play Duration Milliseconds": "200000",
                    }
                ],
            )
            candidates = recording_sources.load_candidates(root)
            self.assertIsInstance(candidates, list)
            self.assertGreaterEqual(len(candidates), 2)
            for row in candidates:
                self.assertEqual(validate_candidate_schema(row), [])
            artists = {row["artist"] for row in candidates if row["title"] == "Synth Track One"}
            self.assertIn("Synth Artist Alpha", artists)
            self.assertIn("Synth Artist Beta", artists)

    def test_load_supplemental_empty_and_synthetic(self) -> None:
        self.assertEqual(recording_sources.load_supplemental(), [])
        with tempfile.TemporaryDirectory() as tmp:
            snap = _write_synthetic_music_snapshot(
                Path(tmp) / "music.json",
                [
                    {
                        "title": "Synth Track One",
                        "album": "Synth Album One",
                        "artist": "Synth Artist Alpha",
                        "genre": "Synthpop",
                        "durationMs": 200_000,
                        "isCloud": True,
                        "hasLocalFile": False,
                    }
                ],
            )
            cache = _write_synthetic_itunes_cache(
                Path(tmp) / "itunes.json",
                {
                    "itunes-lookup:us:999000111222": {
                        "provider": "itunes-lookup",
                        "scope": "us",
                        "catalogId": "999000111222",
                        "status": "ok",
                        "attributes": {
                            "trackId": "999000111222",
                            "kind": "song",
                            "country": "USA",
                            "trackName": "Synth Track One",
                            "collectionName": "Synth Album One",
                            "artistName": "Synth Artist Alpha",
                            "trackTimeMillis": 200_000,
                            "primaryGenreName": "Synthpop",
                        },
                    },
                    "itunes-lookup:gb:999000111444": {
                        "provider": "itunes-lookup",
                        "scope": "gb",
                        "catalogId": "999000111444",
                        "status": "ok",
                        "attributes": {
                            "trackId": "999000111444",
                            "kind": "song",
                            "country": "GBR",
                            "trackName": "Wrong Storefront Track",
                            "collectionName": "Wrong Album",
                            "artistName": "Wrong Artist",
                            "trackTimeMillis": 200_000,
                            "primaryGenreName": "Pop",
                        },
                    },
                },
            )
            rows = recording_sources.load_supplemental(music_path=snap, itunes_cache=cache)
            self.assertIsInstance(rows, list)
            for row in rows:
                self.assertEqual(validate_candidate_schema(row), [])
            sources = {row["source"] for row in rows}
            self.assertEqual(sources, {"music_library", "itunes_lookup_us"})
            titles = {row["title"] for row in rows}
            self.assertIn("Synth Track One", titles)
            self.assertNotIn("Wrong Storefront Track", titles)


@unittest.skipUnless(reconcile is not None, "reconcile module not integrated yet")
class ReconcilePipelineAcceptanceTest(unittest.TestCase):
    def test_no_ml_imports_in_reconcile(self) -> None:
        reconcile_path = Path(reconcile.__file__).resolve()
        self.assertEqual(_imported_module_names(reconcile_path) & ML_MODULES, set())

    def test_cli_preserves_totals_and_prints_aggregate_only(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = _write_synthetic_export(
                Path(tmp),
                tracks=[
                    {
                        "Title": "Synth Track One",
                        "Artist": "Synth Artist Alpha",
                        "Album": "Synth Album One",
                        "Genre": "Synthpop",
                        "Track Duration": 200_000,
                        "Apple Music Track Identifier": 999000111222,
                    }
                ],
                play_rows=[
                    {
                        "Event Type": "PLAY_END",
                        "Media Type": "AUDIO",
                        "Event Start Timestamp": "2024-10-28T12:00:00Z",
                        "UTC Offset In Seconds": "0",
                        "Play Duration Milliseconds": "120000",
                        "Media Duration In Milliseconds": "200000",
                        "Song Name": "Synth Track One",
                        "Album Name": "Synth Album One",
                        "Item Type": "ITUNES_STORE_CONTENT",
                    },
                    {
                        "Event Type": "PLAY_END",
                        "Media Type": "AUDIO",
                        "Event Start Timestamp": "2024-10-28T12:10:00Z",
                        "UTC Offset In Seconds": "0",
                        "Play Duration Milliseconds": "45000",
                        "Media Duration In Milliseconds": "180000",
                        "Song Name": "Unresolved Synth Track",
                        "Album Name": "",
                        "Item Type": "ITUNES_STORE_CONTENT",
                    },
                ],
                daily_rows=[],
            )
            out_path = Path(tmp) / "reconciliation.json"
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = reconcile.main(["--input", str(root), "--output", str(out_path)])
            self.assertIn(rc, (0, None))
            self.assertTrue(out_path.is_file())
            stdout = buf.getvalue()
            for secret in SENTINEL_SECRETS:
                self.assertNotIn(secret, stdout, f"stdout leaked private value {secret!r}")
            payload = json.loads(out_path.read_text(encoding="utf-8"))
            self.assertIsInstance(payload, dict)


@unittest.skipUnless(recording_validation is not None, "recording_validation module not integrated yet")
class RecordingValidationAcceptanceTest(unittest.TestCase):
    def test_no_ml_imports_in_validation(self) -> None:
        val_path = Path(recording_validation.__file__).resolve()
        self.assertEqual(_imported_module_names(val_path) & ML_MODULES, set())

    def test_cli_outputs_aggregate_only_on_synthetic_export(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fixture = recording_validation.build_synthetic_fixture()
            fixture_path = Path(tmp) / "validation_fixture.json"
            fixture_path.write_text(json.dumps(fixture), encoding="utf-8")
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = recording_validation.main(["--input", str(fixture_path), "--strict"])
            self.assertEqual(rc, 0)
            stdout = buf.getvalue()
            payload = json.loads(stdout)
            self.assertEqual(payload["overall"]["contract_violation_cases"], 0)
            self.assertEqual(payload["overall"]["false_merges"], 0)
            self.assertEqual(payload["overall"]["correct"], payload["total_cases"])
            fixture_secrets = {
                value
                for row in fixture["candidates"]
                for field in ("title", "artist", "album", "isrc", "catalog_id")
                if isinstance((value := row.get(field)), str) and value
            }
            for secret in (*SENTINEL_SECRETS, *sorted(fixture_secrets)):
                self.assertNotIn(secret, stdout, f"validation stdout leaked {secret!r}")


class MlIsolationAcceptanceTest(unittest.TestCase):
    """Ensure speculative reconciliation cannot propagate into ML modules."""

    RECONCILIATION_MODULES = frozenset(
        {"recording_identity", "recording_sources", "reconcile", "recording_validation"}
    )

    def test_ml_modules_do_not_import_reconciliation(self) -> None:
        for mod_name in sorted(ML_MODULES):
            fq_name = _MODULE_LOCATIONS[mod_name]
            path = ANALYSIS_DIR.joinpath(*fq_name.split(".")).with_suffix(".py")
            self.assertTrue(path.is_file(), f"missing ML module {path}")
            overlap = _imported_module_names(path) & self.RECONCILIATION_MODULES
            self.assertEqual(overlap, set(), f"{mod_name} imports reconciliation: {overlap}")

    def test_ml_selection_notes_forbid_library_membership_inference(self) -> None:
        notes = " ".join(ml_data.selection_notes()).casefold()
        self.assertIn("library membership", notes)


if __name__ == "__main__":
    unittest.main()
