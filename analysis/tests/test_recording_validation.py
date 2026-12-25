#!/usr/bin/env python3
"""Synthetic offline tests for analysis/recording_validation.py.

Uses temporary synthetic fixtures and mock resolver modules only: no live API,
no production snapshot, no personal data, and no real ML fit.
"""

from __future__ import annotations

import copy
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

_THIS_DIR = Path(__file__).resolve().parent.parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats.validation import recording_validation as rv  # noqa: E402


def _norm_text(value: object) -> str:
    if not isinstance(value, str):
        return ""
    return " ".join(value.casefold().split())


class MockResolver:
    """Small deterministic in-test resolver implementing the shared contract."""

    def __init__(self, candidates: list[dict[str, object]]) -> None:
        self.candidates = [dict(candidate) for candidate in candidates]

    @staticmethod
    def _response(
        status: str,
        *,
        artist: str | None = None,
        genre: str | None = None,
        key: str | None = None,
        reason: str = "mock",
    ) -> dict[str, object]:
        return {
            "status": status,
            "artist": artist,
            "genre": genre,
            "recording_key": key,
            "reason": reason,
            "evidence": ["synthetic"],
        }

    def resolve(self, query: dict[str, object]) -> dict[str, object]:
        known_artist = query.get("artist") if isinstance(query.get("artist"), str) and str(query.get("artist")).strip() else None
        known_genre = query.get("genre") if isinstance(query.get("genre"), str) and str(query.get("genre")).strip() else None
        query_isrc_raw = query.get("isrc")
        if isinstance(query_isrc_raw, str) and query_isrc_raw.strip():
            query_isrc = rv.normalize_isrc(query_isrc_raw)
            if query_isrc is None:
                return self._response(
                    "unresolved",
                    artist=known_artist,
                    genre=known_genre,
                    reason="invalid_isrc",
                )
        else:
            query_isrc = None

        if query_isrc is not None:
            isrc_matches = [
                candidate
                for candidate in self.candidates
                if rv.normalize_isrc(candidate.get("isrc")) == query_isrc
            ]
            if len(isrc_matches) == 1:
                candidate = isrc_matches[0]
                query_title = _norm_text(query.get("title"))
                candidate_title = _norm_text(candidate.get("title"))
                if query_title and candidate_title and query_title != candidate_title:
                    return self._response(
                        "ambiguous",
                        artist=known_artist,
                        genre=known_genre,
                        reason="isrc_title_conflict",
                    )
                candidate_genre = candidate.get("genre")
                if (
                    known_genre is not None
                    and isinstance(candidate_genre, str)
                    and candidate_genre.strip()
                    and _norm_text(candidate_genre) != _norm_text(known_genre)
                ):
                    return self._response(
                        "unresolved",
                        artist=known_artist,
                        genre=known_genre,
                        reason="genre_conflict",
                    )
                return self._response(
                    "confirmed",
                    artist=known_artist or candidate.get("artist"),
                    genre=known_genre or candidate.get("genre"),
                    key=f"isrc:{query_isrc}",
                    reason="isrc_match",
                )
            if len(isrc_matches) > 1:
                return self._response(
                    "ambiguous", artist=known_artist, genre=known_genre, reason="isrc_collision"
                )
            return self._response(
                "unresolved", artist=known_artist, genre=known_genre, reason="isrc_unknown"
            )

        query_title = _norm_text(query.get("title"))
        if not query_title:
            return self._response(
                "unresolved", artist=known_artist, genre=known_genre, reason="no_title"
            )
        matches = [
            candidate
            for candidate in self.candidates
            if _norm_text(candidate.get("title")) == query_title
        ]
        if not matches:
            return self._response(
                "unresolved", artist=known_artist, genre=known_genre, reason="no_title_match"
            )
        if known_artist is not None:
            matches = [
                candidate
                for candidate in matches
                if _norm_text(candidate.get("artist")) == _norm_text(known_artist)
            ]
            if not matches:
                return self._response(
                    "unresolved", artist=known_artist, genre=known_genre, reason="artist_conflict"
                )
        query_album = query.get("album")
        if isinstance(query_album, str) and query_album.strip():
            matches = [
                candidate
                for candidate in matches
                if _norm_text(candidate.get("album")) == _norm_text(query_album)
            ]
            if not matches:
                return self._response(
                    "unresolved", artist=known_artist, genre=known_genre, reason="album_conflict"
                )
        if query.get("duration_ms") is not None and len(matches) > 1:
            matches = [
                candidate
                for candidate in matches
                if candidate.get("duration_ms") == query.get("duration_ms")
            ]
        if len(matches) > 1:
            return self._response(
                "ambiguous", artist=known_artist, genre=known_genre, reason="multiple_matches"
            )
        if len(matches) == 0:
            return self._response(
                "unresolved", artist=known_artist, genre=known_genre, reason="no_match"
            )
        if known_artist is None and not query.get("album") and query.get("duration_ms") is None:
            return self._response(
                "ambiguous", artist=known_artist, genre=known_genre, reason="title_only"
            )
        candidate = matches[0]
        return self._response(
            "probable",
            artist=known_artist or candidate.get("artist"),
            genre=known_genre or candidate.get("genre"),
            key=None,
            reason="metadata_match",
        )


def _minimal_candidate(fixture_id: str = "C1", **overrides: object) -> dict[str, object]:
    record: dict[str, object] = {
        "fixture_id": fixture_id,
        "title": "Song One",
        "artist": "Artist One",
        "album": "Album One",
        "genre": "Pop",
        "duration_ms": 180000,
        "isrc": "USAAA2600001",
        "catalog_id": "cat-one",
        "source": "library",
    }
    record.update(overrides)
    return record


def _minimal_query(**overrides: object) -> dict[str, object]:
    query: dict[str, object] = {
        "title": "Song One",
        "artist": "Artist One",
        "album": "Album One",
        "genre": "Pop",
        "duration_ms": 180000,
        "isrc": "USAAA2600001",
        "catalog_id": "cat-one",
        "source": "library",
        "item_type": "ITUNES_STORE_CONTENT",
    }
    query.update(overrides)
    return query


class RecordingValidationTests(unittest.TestCase):
    def test_isrc_helpers(self) -> None:
        self.assertEqual(rv.normalize_isrc("us-aaa-26-00001"), "USAAA2600001")
        self.assertEqual(rv.normalize_isrc("USAAA2600001"), "USAAA2600001")
        self.assertIsNone(rv.normalize_isrc("USAAA260001"))
        self.assertIsNone(rv.normalize_isrc("1SAAA2600001"))
        self.assertIsNone(rv.normalize_isrc(None))
        self.assertFalse(rv.is_valid_isrc("NOT-AN-ISRC"))
        self.assertTrue(rv.keys_equivalent("isrc:USAAA2600001", "USAAA2600001"))
        self.assertFalse(rv.keys_equivalent("opaque-one", "opaque-two"))
        self.assertEqual(rv.isrcs_in_key("recording:us-aaa-26-00001:release"), frozenset({"USAAA2600001"}))

    def test_sanitize_removes_identity_leakage_and_applies_masks(self) -> None:
        raw_query = _minimal_query(
            expected_status="confirmed",
            expected_artist="Artist One",
            recording_key="isrc:USAAA2600001",
            fixture_id="leak",
        )
        sanitized = rv.sanitize_query(raw_query, mask_fields=("artist", "isrc"))
        self.assertEqual(tuple(sanitized), rv.QUERY_FIELDS)
        self.assertIsNone(sanitized["artist"])
        self.assertIsNone(sanitized["isrc"])
        self.assertEqual(sanitized["title"], "Song One")
        for leak in ("expected_status", "expected_artist", "recording_key", "fixture_id"):
            self.assertNotIn(leak, sanitized)

        raw_candidate = _minimal_candidate(expected_genre="Pop", recording_key="leak", label="x")
        candidate = rv.sanitize_candidate(raw_candidate)
        self.assertEqual(tuple(candidate), rv.CANDIDATE_FIELDS)
        for leak in ("fixture_id", "expected_genre", "recording_key", "label"):
            self.assertNotIn(leak, candidate)
        self.assertIsNone(rv.sanitize_candidate(_minimal_candidate(source=None))["source"])
        with self.assertRaises(rv.ValidationError):
            rv.sanitize_query(_minimal_query(), mask_fields=("recording_key",))
        with self.assertRaises(rv.ValidationError):
            rv.sanitize_candidate(_minimal_candidate(duration_ms="180000"))
        with self.assertRaises(rv.ValidationError):
            rv.sanitize_candidate(_minimal_candidate(duration_ms=True))

    def test_response_contract_checks(self) -> None:
        query = rv.sanitize_query(_minimal_query())
        candidates = [rv.sanitize_candidate(_minimal_candidate())]
        good = {
            "status": "confirmed",
            "artist": "Artist One",
            "genre": "Pop",
            "recording_key": "isrc:USAAA2600001",
            "reason": "isrc_match",
            "evidence": ["isrc"],
        }
        _, violations = rv.validate_response(good, query, candidates)
        self.assertEqual(violations, [])

        uncorroborated = rv.sanitize_query(_minimal_query(isrc="USBBB2600009"))
        _, violations = rv.validate_response(good, uncorroborated, candidates)
        self.assertIn("confirmed_key_not_corroborated", violations)

        probable_with_key = dict(good, status="probable")
        _, violations = rv.validate_response(probable_with_key, query, candidates)
        self.assertIn("recording_key_not_confirmed", violations)

        overridden = dict(good, artist="Someone Else")
        _, violations = rv.validate_response(overridden, query, candidates)
        self.assertIn("known_artist_overridden", violations)

        dropped_artist = dict(good, artist=None)
        _, violations = rv.validate_response(dropped_artist, query, candidates)
        self.assertIn("known_artist_overridden", violations)

        dropped_genre = dict(good, genre=None)
        _, violations = rv.validate_response(dropped_genre, query, candidates)
        self.assertIn("known_genre_overridden", violations)

        confirmed_missing_key = dict(good, recording_key=None)
        _, violations = rv.validate_response(confirmed_missing_key, query, candidates)
        self.assertIn("confirmed_key_missing", violations)

        confirmed_blank_key = dict(good, recording_key="   ")
        _, violations = rv.validate_response(confirmed_blank_key, query, candidates)
        self.assertIn("invalid_recording_key", violations)
        self.assertIn("confirmed_key_missing", violations)

        missing_fields = {"status": "unresolved"}
        _, violations = rv.validate_response(missing_fields, query, candidates)
        self.assertIn("missing_response_fields", violations)
        self.assertIn("invalid_reason", violations)
        self.assertIn("invalid_evidence", violations)

        _, violations = rv.validate_response("not-a-mapping", query, candidates)
        self.assertEqual(violations, ["response_not_mapping"])

    def test_synthetic_fixture_is_sanitized_and_scores_perfectly(self) -> None:
        fixture = rv.build_synthetic_fixture()
        self.assertEqual(fixture["fixture_format"], rv.FIXTURE_FORMAT)
        tiers = {case["tier"] for case in fixture["cases"]}
        self.assertTrue(
            {
                "isrc_confirmed",
                "metadata_probable",
                "alternative_edition",
                "collision_control",
                "negative_control",
                "known_fields",
            }.issubset(tiers)
        )
        case_types = {case["case_type"] for case in fixture["cases"]}
        self.assertIn("alternative_edition_missing", case_types)
        self.assertIn("collision_control", case_types)
        self.assertIn("negative_control", case_types)

        seen_queries: list[dict[str, object]] = []
        seen_candidates: list[dict[str, object]] = []

        def factory(candidates: list[dict[str, object]]) -> MockResolver:
            seen_candidates.extend(candidates)
            resolver = MockResolver(candidates)

            original_resolve = resolver.resolve

            def checked_resolve(query: dict[str, object]) -> dict[str, object]:
                self.assertEqual(tuple(query), rv.QUERY_FIELDS)
                seen_queries.append(dict(query))
                return original_resolve(query)

            resolver.resolve = checked_resolve  # type: ignore[method-assign]
            return resolver

        report = rv.validate_fixture(fixture, resolver_factory=factory)
        self.assertEqual(report["total_cases"], len(fixture["cases"]))
        self.assertEqual(report["overall"]["contract_violation_events"], 0)
        self.assertEqual(report["overall"]["false_merges"], 0)
        self.assertEqual(report["overall"]["correct"], report["total_cases"])
        self.assertEqual(report["overall"]["accuracy"], 1.0)
        self.assertEqual(report["overall"]["resolution_precision"], 1.0)
        self.assertEqual(report["overall"]["coverage"], 1.0)
        self.assertEqual(report["overall"]["abstention_accuracy"], 1.0)
        for tier in (
            "isrc_confirmed",
            "metadata_probable",
            "alternative_edition",
            "collision_control",
            "negative_control",
            "known_fields",
        ):
            self.assertIn(tier, report["by_tier"])
        self.assertEqual(report["by_tier"]["negative_control"]["false_merges"], 0)
        self.assertEqual(report["by_tier"]["collision_control"]["false_merges"], 0)

        self.assertTrue(seen_queries)
        for query in seen_queries:
            for leak in (
                "expected_status",
                "recording_key",
                "fixture_id",
                "fixture_truth_id",
                "recording_key_isrc",
            ):
                self.assertNotIn(leak, query)
        self.assertTrue(seen_candidates)
        for candidate in seen_candidates:
            for leak in ("fixture_id", "expected_genre", "recording_key", "label"):
                self.assertNotIn(leak, candidate)

        masked_query = [
            case
            for case in fixture["cases"]
            if case["case_type"] == "probable_metadata"
            and case["query"].get("title") == "Harbor Lights"
            and "isrc" in case["mask_fields"]
        ]
        self.assertTrue(masked_query)
        self.assertEqual(masked_query[0]["mask_fields"].count("isrc"), 1)

        serialized = json.dumps(report, sort_keys=True)
        self.assertNotIn("Aurora Lines", serialized)
        self.assertNotIn("cat-001", serialized)
        self.assertNotIn("fixture_truth_id", serialized)

    def test_deterministic_reports(self) -> None:
        fixture = rv.build_synthetic_fixture()
        with self.assertRaises(rv.ValidationError):
            rv.validate_fixture(fixture, resolver_module="definitely_missing_resolver_module")
        first = rv.validate_fixture(fixture, resolver_factory=MockResolver)
        second = rv.validate_fixture(fixture, resolver_factory=MockResolver)
        self.assertEqual(json.dumps(first, sort_keys=True), json.dumps(second, sort_keys=True))

    def test_false_merge_contract_violations_and_cross_case_collision(self) -> None:
        base_fixture = {
            "candidates": [
                _minimal_candidate("C1"),
                _minimal_candidate(
                    "C2",
                    title="Song Two",
                    artist="Artist Two",
                    album="Album Two",
                    genre="Rock",
                    duration_ms=200000,
                    isrc="USAAA2600002",
                    catalog_id="cat-two",
                ),
            ],
            "cases": [
                {
                    "case_type": "exact_isrc",
                    "tier": "isrc_confirmed",
                    "query": _minimal_query(),
                    "expected": {
                        "status": "confirmed",
                        "artist": "Artist One",
                        "genre": "Pop",
                        "recording_key_isrc": "USAAA2600001",
                    },
                },
                {
                    "case_type": "exact_isrc",
                    "tier": "isrc_confirmed",
                    "query": _minimal_query(
                        title="Song Two",
                        artist="Artist Two",
                        album="Album Two",
                        genre="Rock",
                        duration_ms=200000,
                        isrc="USAAA2600002",
                        catalog_id="cat-two",
                    ),
                    "expected": {
                        "status": "confirmed",
                        "artist": "Artist Two",
                        "genre": "Rock",
                        "recording_key_isrc": "USAAA2600002",
                    },
                },
                {
                    "case_type": "alternative_edition_missing",
                    "tier": "alternative_edition",
                    "query": _minimal_query(title="Song One (Live)", isrc=None),
                    "mask_fields": ["isrc"],
                    "expected": {
                        "status_in": ["ambiguous", "unresolved"],
                        "artist": None,
                        "genre": None,
                        "recording_key": None,
                    },
                    "forbidden_isrcs": ["USAAA2600001"],
                    "false_merge_if_resolved": True,
                },
                {
                    "case_type": "negative_control",
                    "tier": "negative_control",
                    "query": _minimal_query(title="Unknown", isrc=None),
                    "expected": {"status": "unresolved", "recording_key": None},
                    "false_merge_if_resolved": True,
                },
            ],
        }

        def bad_resolver(candidates: list[dict[str, object]]) -> object:
            class Bad:
                def resolve(self, query: dict[str, object]) -> dict[str, object]:
                    title = query.get("title")
                    if title in ("Song One", "Song Two"):
                        # Same corroborated key for both expected identities, and
                        # known genre overridden on case two.
                        return {
                            "status": "confirmed",
                            "artist": query.get("artist"),
                            "genre": "Wrong Genre",
                            "recording_key": "isrc:USAAA2600001",
                            "reason": "bad",
                            "evidence": ["bad"],
                        }
                    if title == "Song One (Live)":
                        # Resolved on a forbidden edition key.
                        return {
                            "status": "confirmed",
                            "artist": "Artist One",
                            "genre": "Pop",
                            "recording_key": "isrc:USAAA2600001",
                            "reason": "bad",
                            "evidence": ["bad"],
                        }
                    return {
                        "status": "probable",
                        "artist": "Artist One",
                        "genre": "Pop",
                        "recording_key": None,
                        "reason": "bad",
                        "evidence": ["bad"],
                    }

            return Bad()

        report = rv.validate_fixture(base_fixture, resolver_factory=bad_resolver)
        self.assertGreater(report["overall"]["contract_violation_events"], 0)
        self.assertIn("known_genre_overridden", report["contract_violation_counts"])
        self.assertGreater(report["overall"]["false_merges"], 0)
        self.assertIn("cross_case_key_collision", report["false_merge_counts"])
        self.assertIn("forbidden_key", report["false_merge_counts"])
        self.assertIn("key_on_abstention", report["false_merge_counts"])
        self.assertIn("control_resolved_as_identity", report["false_merge_counts"])
        self.assertLess(report["overall"]["accuracy"], 1.0)
        self.assertIsNotNone(report["overall"]["resolution_precision"])

        # A non-corroborated confirmed key is a contract violation on its own.
        bad_isrc_fixture = copy.deepcopy(base_fixture)
        bad_isrc_fixture["cases"] = [bad_isrc_fixture["cases"][0]]
        bad_isrc_fixture["cases"][0]["expected"]["recording_key_isrc"] = "USAAA2600002"

        def key_resolver(candidates: list[dict[str, object]]) -> object:
            class KeyOnly:
                def resolve(self, query: dict[str, object]) -> dict[str, object]:
                    return {
                        "status": "confirmed",
                        "artist": "Artist One",
                        "genre": "Pop",
                        "recording_key": "isrc:USAAA2600002",
                        "reason": "wrong",
                        "evidence": [],
                    }

            return KeyOnly()

        report = rv.validate_fixture(bad_isrc_fixture, resolver_factory=key_resolver)
        self.assertIn(
            "confirmed_key_not_corroborated",
            report["contract_violation_counts"],
        )

    def test_candidate_subsets_and_bounds(self) -> None:
        fixture = {
            "candidates": [
                _minimal_candidate("C1"),
                _minimal_candidate(
                    "C2",
                    title="Song One",
                    artist="Artist One",
                    album="Album Two",
                    genre="Pop",
                    duration_ms=180000,
                    isrc="USAAA2600002",
                    catalog_id="cat-two",
                ),
            ],
            "cases": [
                {
                    "case_type": "probable_metadata",
                    "tier": "metadata_probable",
                    "candidate_ids": ["C1"],
                    "query": _minimal_query(isrc=None),
                    "expected": {
                        "status": "probable",
                        "artist": "Artist One",
                        "genre": "Pop",
                        "recording_key": None,
                    },
                }
            ],
        }
        report = rv.validate_fixture(fixture, resolver_factory=MockResolver)
        self.assertEqual(report["overall"]["correct"], 1)
        self.assertEqual(report["overall"]["false_merges"], 0)

        too_many_cases = copy.deepcopy(fixture)
        too_many_cases["cases"] = [
            copy.deepcopy(fixture["cases"][0]) for _ in range(rv.MAX_CASES + 1)
        ]
        with self.assertRaises(rv.ValidationError):
            rv.validate_fixture(too_many_cases, resolver_factory=MockResolver)

        with self.assertRaises(rv.ValidationError):
            rv.validate_fixture({"candidates": [], "cases": []}, resolver_factory=MockResolver)

        unknown_candidate = copy.deepcopy(fixture)
        unknown_candidate["cases"][0]["candidate_ids"] = ["missing"]
        with self.assertRaises(rv.ValidationError):
            rv.validate_fixture(unknown_candidate, resolver_factory=MockResolver)

    def test_cli_aggregate_only_deterministic_and_strict(self) -> None:
        fixture = {
            "candidates": [
                {
                    **_minimal_candidate("C1"),
                    "title": "Alpha Secret Title",
                    "artist": "Alpha Secret Artist",
                    "catalog_id": "secret-catalog",
                }
            ],
            "cases": [
                {
                    "case_type": "exact_isrc",
                    "tier": "isrc_confirmed",
                    "query": _minimal_query(
                        title="Alpha Secret Title",
                        artist="Alpha Secret Artist",
                    ),
                    "expected": {
                        "status": "confirmed",
                        "artist": "Alpha Secret Artist",
                        "genre": "Pop",
                        "recording_key_isrc": "USAAA2600001",
                    },
                },
                {
                    "case_type": "negative_control",
                    "tier": "negative_control",
                    "query": _minimal_query(
                        title="Beta Secret Title",
                        artist=None,
                        album=None,
                        genre=None,
                        duration_ms=None,
                        isrc=None,
                        catalog_id=None,
                        source=None,
                    ),
                    "mask_fields": ["isrc"],
                    "expected": {
                        "status": "unresolved",
                        "artist": None,
                        "genre": None,
                        "recording_key": None,
                    },
                    "false_merge_if_resolved": True,
                },
            ],
        }
        good_module = (
            "class Resolver:\n"
            "    def __init__(self, candidates):\n"
            "        self.candidates = candidates\n"
            "    def resolve(self, query):\n"
            "        if query.get('title') == 'Alpha Secret Title' and query.get('isrc'):\n"
            "            return {'status': 'confirmed', 'artist': 'Alpha Secret Artist', "
            "'genre': 'Pop', 'recording_key': 'isrc:USAAA2600001', "
            "'reason': 'isrc_match', 'evidence': ['isrc']}\n"
            "        return {'status': 'unresolved', 'artist': None, 'genre': None, "
            "'recording_key': None, 'reason': 'no_match', 'evidence': []}\n"
        )
        bad_module = (
            "class Resolver:\n"
            "    def __init__(self, candidates):\n"
            "        self.candidates = candidates\n"
            "    def resolve(self, query):\n"
            "        return {'status': 'confirmed', 'artist': 'Overridden', 'genre': 'Bad', "
            "'recording_key': 'isrc:USAAA2600001', 'reason': 'bad', 'evidence': []}\n"
        )
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            fixture_path = root / "fixture.json"
            fixture_path.write_text(json.dumps(fixture), encoding="utf-8")
            (root / "good_fake_resolver.py").write_text(good_module, encoding="utf-8")
            (root / "bad_fake_resolver.py").write_text(bad_module, encoding="utf-8")
            env = os.environ.copy()
            env["PYTHONPATH"] = str(root) + os.pathsep + env.get("PYTHONPATH", "")
            command = [
                sys.executable,
                str(_THIS_DIR / "amstats" / "validation" / "recording_validation.py"),
                "--input",
                str(fixture_path),
                "--resolver-module",
                "good_fake_resolver",
            ]
            first = subprocess.run(
                command, capture_output=True, text=True, env=env, check=False
            )
            second = subprocess.run(
                command, capture_output=True, text=True, env=env, check=False
            )
            self.assertEqual(first.returncode, 0, first.stderr)
            self.assertEqual(first.stdout, second.stdout)
            self.assertNotIn("Alpha Secret Title", first.stdout)
            self.assertNotIn("Alpha Secret Artist", first.stdout)
            self.assertNotIn("secret-catalog", first.stdout)
            self.assertNotIn("fixture_id", first.stdout)
            report = json.loads(first.stdout)
            self.assertEqual(report["total_cases"], 2)
            self.assertEqual(report["overall"]["correct"], 2)
            self.assertEqual(report["overall"]["contract_violation_events"], 0)
            self.assertEqual(report["overall"]["false_merges"], 0)

            strict_good = subprocess.run(
                [*command, "--strict"],
                capture_output=True,
                text=True,
                env=env,
                check=False,
            )
            self.assertEqual(strict_good.returncode, 0)

            bad_command = [
                sys.executable,
                str(_THIS_DIR / "amstats" / "validation" / "recording_validation.py"),
                "--input",
                str(fixture_path),
                "--resolver-module",
                "bad_fake_resolver",
            ]
            bad_default = subprocess.run(
                bad_command, capture_output=True, text=True, env=env, check=False
            )
            self.assertEqual(bad_default.returncode, 0, bad_default.stderr)
            bad_report = json.loads(bad_default.stdout)
            self.assertGreater(bad_report["overall"]["contract_violation_events"], 0)
            self.assertGreater(bad_report["overall"]["false_merges"], 0)
            bad_strict = subprocess.run(
                [*bad_command, "--strict"],
                capture_output=True,
                text=True,
                env=env,
                check=False,
            )
            self.assertEqual(bad_strict.returncode, 2)

            malformed = root / "malformed.json"
            malformed.write_text('{"secret": ', encoding="utf-8")
            broken = subprocess.run(
                [
                    sys.executable,
                    str(_THIS_DIR / "amstats" / "validation" / "recording_validation.py"),
                    "--input",
                    str(malformed),
                ],
                capture_output=True,
                text=True,
                env=env,
                check=False,
            )
            self.assertEqual(broken.returncode, 1)
            self.assertNotIn("secret", broken.stderr)


if __name__ == "__main__":
    unittest.main()
