#!/usr/bin/env python3
"""Synthetic offline tests for analysis/recording_identity.py.

Only fake catalog dictionaries are used: no real snapshots, network calls,
credentials or personal data.
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

_THIS_DIR = Path(__file__).resolve().parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

import recording_identity  # noqa: E402
from recording_identity import Resolver, normalize_isrc  # noqa: E402


ISRC_A = "USABC2300001"
ISRC_B = "GBXYZ2400002"
ISRC_C = "FRQRS2500003"


def candidate(**overrides):
    base = {
        "title": "Song One",
        "artist": "Artist A",
        "album": "Album One",
        "genre": "Pop",
        "duration_ms": 210000,
        "isrc": ISRC_A,
        "catalog_id": "1001",
        "source": "fixture",
    }
    base.update(overrides)
    return base


def query(**overrides):
    base = {
        "title": "Song One",
        "artist": "Artist A",
        "album": "Album One",
        "genre": None,
        "duration_ms": 210000,
        "isrc": None,
        "catalog_id": None,
        "source": None,
        "item_type": "track",
    }
    base.update(overrides)
    return base


class IsrcNormalizationTests(unittest.TestCase):
    def test_valid_canonical_and_separators(self):
        self.assertEqual(normalize_isrc(ISRC_A), ISRC_A)
        self.assertEqual(normalize_isrc(" us-abc-23-00001 "), ISRC_A)
        self.assertEqual(normalize_isrc("US ABC 2300001"), ISRC_A)

    def test_invalid_values_rejected(self):
        for value in (
            None,
            "",
            "   ",
            "USABC230001",  # too short
            "USABC23000011",  # too long
            "1SABC2300001",  # country must be letters
            "USABC23A0001",  # year must be digits
            "USABC23000A1",  # serial must be digits
            123,
        ):
            self.assertIsNone(normalize_isrc(value), value)


class ConfirmTests(unittest.TestCase):
    def test_isrc_exact_metadata_confirmed(self):
        resolver = Resolver([candidate()])
        result = resolver.resolve(query(isrc="us-abc-23-00001"))
        self.assertEqual(result["status"], "confirmed")
        self.assertEqual(result["recording_key"], ISRC_A)
        self.assertEqual(result["artist"], "Artist A")
        self.assertEqual(result["genre"], "Pop")
        self.assertEqual(result["reason"], "isrc_confirmed")
        self.assertIn("isrc:exact_match", result["evidence"])
        self.assertIn("duration:within_1000ms", result["evidence"])

    def test_metadata_only_with_single_valid_isrc_is_probable_not_confirmed(self):
        result = Resolver([candidate()]).resolve(query())
        self.assertEqual(result["status"], "probable")
        self.assertIsNone(result["recording_key"])
        self.assertEqual(result["reason"], "metadata_only")
        self.assertIn("isrc:uncorroborated_by_query", result["evidence"])

    def test_duration_tolerance_boundary_and_case_whitespace(self):
        resolver = Resolver([candidate()])
        ok = resolver.resolve(query(duration_ms=211000, title="  song   one ", isrc=ISRC_A))
        self.assertEqual(ok["status"], "confirmed")
        self.assertEqual(ok["recording_key"], ISRC_A)
        over = resolver.resolve(query(duration_ms=211001, isrc=ISRC_A))
        self.assertEqual(over["status"], "unresolved")
        self.assertEqual(over["reason"], "duration_conflict")

    def test_query_genre_and_artist_preserved_and_conflict_blocks_confirm(self):
        resolver = Resolver([candidate(genre="Catalog Pop")])
        conflict = resolver.resolve(query(genre="My Genre", isrc=ISRC_A))
        self.assertEqual(conflict["status"], "unresolved")
        self.assertEqual(conflict["reason"], "genre_conflict")
        self.assertEqual(conflict["genre"], "My Genre")
        self.assertEqual(conflict["artist"], "Artist A")
        self.assertIsNone(conflict["recording_key"])
        self.assertIn("conflict:genre", conflict["evidence"])
        self.assertIn("genre:preserved_query", conflict["evidence"])
        agree = resolver.resolve(query(genre="catalog pop", isrc=ISRC_A))
        self.assertEqual(agree["status"], "confirmed")
        self.assertEqual(agree["genre"], "catalog pop")
        self.assertEqual(agree["recording_key"], ISRC_A)

    def test_multiple_catalog_ids_same_corroborated_isrc_confirmed(self):
        candidates = [
            candidate(catalog_id="1001"),
            candidate(catalog_id="1002", source="other"),
        ]
        result = Resolver(candidates).resolve(query(isrc=ISRC_A))
        self.assertEqual(result["status"], "confirmed")
        self.assertEqual(result["recording_key"], ISRC_A)

    def test_alternate_catalog_release_not_selected_when_exact_exists(self):
        candidates = [
            candidate(album="Album One (Deluxe Edition)", isrc=ISRC_B, catalog_id="2002"),
            candidate(album="Album One", isrc=ISRC_A, catalog_id="1001"),
        ]
        result = Resolver(candidates).resolve(query(isrc=ISRC_A))
        self.assertEqual(result["status"], "confirmed")
        self.assertEqual(result["recording_key"], ISRC_A)

    def test_structural_item_types_rejected(self):
        resolver = Resolver([candidate()])
        for item_type in (
            "AGGREGATE_NON_CATALOG_PLAY_TIME",
            "STREAM",
            "TIMED_METADATA_PING",
            "UNKNOWN_NON_CATALOG",
        ):
            with self.subTest(item_type=item_type):
                result = resolver.resolve(query(isrc=ISRC_A, item_type=item_type))
                self.assertEqual(result["status"], "unresolved")
                self.assertEqual(result["reason"], "noncatalog")
                self.assertIsNone(result["recording_key"])

    def test_zero_duration_treated_as_unknown(self):
        resolver = Resolver([candidate(duration_ms=210000)])
        res = resolver.resolve(query(isrc=ISRC_A, duration_ms=0))
        self.assertEqual(res["status"], "confirmed")
        self.assertEqual(res["recording_key"], ISRC_A)
        self.assertIn("duration:unavailable", res["evidence"])


class NegativeAndConflictTests(unittest.TestCase):
    def test_title_only_never_merges(self):
        resolver = Resolver([candidate()])
        result = resolver.resolve(query(artist=None, isrc=ISRC_A))
        self.assertEqual(result["status"], "unresolved")
        self.assertIsNone(result["recording_key"])
        self.assertEqual(result["reason"], "missing_artist")

    def test_missing_title_unresolved(self):
        result = Resolver([candidate()]).resolve(query(title=""))
        self.assertEqual(result["status"], "unresolved")
        self.assertEqual(result["reason"], "missing_title")

    def test_artist_mismatch_unresolved(self):
        result = Resolver([candidate()]).resolve(query(artist="Artist B", isrc=ISRC_A))
        self.assertEqual(result["status"], "unresolved")
        self.assertIsNone(result["recording_key"])

    def test_title_mismatch_unresolved(self):
        result = Resolver([candidate()]).resolve(query(title="Song Two"))
        self.assertEqual(result["status"], "unresolved")
        self.assertIsNone(result["recording_key"])

    def test_invalid_query_isrc_blocks_confirmation(self):
        result = Resolver([candidate()]).resolve(query(isrc="NOT-AN-ISRC"))
        self.assertEqual(result["status"], "unresolved")
        self.assertEqual(result["reason"], "invalid_isrc")
        self.assertIsNone(result["recording_key"])

    def test_invalid_candidate_isrc_never_confirms(self):
        result = Resolver([candidate(isrc="BADISRC")]).resolve(query(isrc=ISRC_A))
        self.assertEqual(result["status"], "unresolved")
        self.assertIsNone(result["recording_key"])

    def test_invalid_candidate_isrc_metadata_only_probable(self):
        result = Resolver([candidate(isrc="BADISRC")]).resolve(query())
        self.assertEqual(result["status"], "probable")
        self.assertIsNone(result["recording_key"])
        self.assertEqual(result["reason"], "metadata_only")

    def test_duration_over_tolerance_conflict(self):
        resolver = Resolver([candidate(duration_ms=240000, isrc=ISRC_A)])
        by_isrc = resolver.resolve(query(isrc=ISRC_A, duration_ms=210000))
        self.assertEqual(by_isrc["status"], "unresolved")
        self.assertEqual(by_isrc["reason"], "duration_conflict")
        self.assertIsNone(by_isrc["recording_key"])
        by_meta = resolver.resolve(query(duration_ms=210000))
        self.assertEqual(by_meta["status"], "unresolved")
        self.assertEqual(by_meta["reason"], "duration_conflict")

    def test_query_isrc_conflicting_with_catalog_isrc_guard(self):
        resolver = Resolver([candidate(isrc=ISRC_A, title="Other Song")])
        result = resolver.resolve(query(isrc=ISRC_B))
        self.assertEqual(result["status"], "unresolved")
        self.assertIsNone(result["recording_key"])

    def test_query_isrc_mismatch_blocks_metadata_merge(self):
        resolver = Resolver([candidate(isrc=ISRC_A)])
        result = resolver.resolve(query(isrc=ISRC_B))
        self.assertEqual(result["status"], "unresolved")
        self.assertEqual(result["reason"], "isrc_conflict")
        self.assertIsNone(result["recording_key"])

    def test_unknown_isrc_not_merged_to_candidate_without_isrc(self):
        resolver = Resolver([candidate(isrc=None)])
        result = resolver.resolve(query(isrc=ISRC_B))
        self.assertEqual(result["status"], "unresolved")
        self.assertEqual(result["reason"], "unknown_isrc")
        self.assertIsNone(result["recording_key"])

    def test_query_isrc_conflicts_with_candidate_metadata(self):
        resolver = Resolver([candidate(isrc=ISRC_A, artist="Artist A")])
        # Same ISRC entry but contradicting query artist: explicit conflict.
        result = resolver.resolve(query(isrc=ISRC_A, artist="Artist B"))
        self.assertEqual(result["status"], "unresolved")
        self.assertEqual(result["reason"], "isrc_conflict")
        self.assertIsNone(result["recording_key"])


class CollisionAndAmbiguityTests(unittest.TestCase):
    def test_same_isrc_two_recordings_is_collision(self):
        candidates = [
            candidate(catalog_id="1"),
            candidate(catalog_id="2", artist="Artist B", title="Different"),
        ]
        result = Resolver(candidates).resolve(query(isrc=ISRC_A))
        self.assertEqual(result["status"], "ambiguous")
        self.assertEqual(result["reason"], "isrc_collision")
        self.assertIsNone(result["recording_key"])
        self.assertIn("conflict:isrc_collision", result["evidence"])

    def test_same_isrc_two_durations_is_collision(self):
        candidates = [
            candidate(duration_ms=210000),
            candidate(duration_ms=300000),
        ]
        result = Resolver(candidates).resolve(query(isrc=ISRC_A))
        self.assertEqual(result["status"], "ambiguous")
        self.assertIsNone(result["recording_key"])

    def test_two_recordings_same_metadata_different_isrcs_ambiguous(self):
        candidates = [
            candidate(catalog_id="1", isrc=ISRC_A),
            candidate(catalog_id="1", isrc=ISRC_B),
        ]
        result = Resolver(candidates).resolve(query())
        self.assertEqual(result["status"], "ambiguous")
        self.assertEqual(result["reason"], "multiple_recordings")
        self.assertIsNone(result["recording_key"])

    def test_alternate_releases_without_isrc_ambiguous(self):
        candidates = [
            candidate(album="Album One", isrc=None, catalog_id="1"),
            candidate(album="Other Album", isrc=None, catalog_id="2"),
        ]
        result = Resolver(candidates).resolve(query(album=None))
        self.assertEqual(result["status"], "ambiguous")
        self.assertEqual(result["reason"], "ambiguous_releases")
        self.assertIsNone(result["recording_key"])

    def test_duration_conflict_only_yields_unresolved(self):
        candidates = [candidate(duration_ms=220000)]
        result = Resolver(candidates).resolve(query(duration_ms=200000))
        self.assertEqual(result["status"], "unresolved")
        self.assertEqual(result["reason"], "duration_conflict")
        self.assertIsNone(result["recording_key"])

    def test_alternate_release_probable_only(self):
        for candidate_set in (
            [candidate(album="Album One (Deluxe Edition)", isrc=ISRC_A)],
            [candidate(album="Album One (Expanded Anniversary Edition)")],
            [candidate(album="Different Release", isrc=ISRC_A)],
            [candidate(album=None, isrc=ISRC_A)],
        ):
            with self.subTest(candidates=candidate_set):
                result = Resolver(candidate_set).resolve(query(isrc=ISRC_A))
                self.assertEqual(result["status"], "probable")
                self.assertIsNone(result["recording_key"])
                self.assertEqual(result["reason"], "alternate_release")

    def test_alternate_release_same_isrc_metadata_only_probable(self):
        resolver = Resolver([candidate(album="Album One (Deluxe)")])
        result = resolver.resolve(query(album="Album One"))
        self.assertEqual(result["status"], "probable")
        self.assertIsNone(result["recording_key"])
        self.assertEqual(result["reason"], "alternate_release")

    def test_query_missing_album_is_probable_not_confirmed(self):
        result = Resolver([candidate()]).resolve(query(album=None, isrc=ISRC_A))
        self.assertEqual(result["status"], "probable")
        self.assertIsNone(result["recording_key"])
        self.assertIn("album:missing", result["evidence"])

    def test_candidate_missing_album_is_probable_not_confirmed(self):
        result = Resolver([candidate(album=None)]).resolve(query(isrc=ISRC_A))
        self.assertEqual(result["status"], "probable")
        self.assertIsNone(result["recording_key"])

    def test_different_editions_not_matched_to_each_other(self):
        resolver = Resolver([candidate(album="Album One (Deluxe Edition)")])
        result = resolver.resolve(query(album="Album One (Standard Edition)", isrc=ISRC_A))
        self.assertEqual(result["status"], "probable")
        self.assertEqual(result["reason"], "alternate_release")
        self.assertIsNone(result["recording_key"])


class PreserveVersionsTests(unittest.TestCase):
    def test_live_not_merged_with_studio(self):
        resolver = Resolver([candidate(title="Song One", isrc=ISRC_A)])
        result = resolver.resolve(query(title="Song One (Live)", isrc=ISRC_A))
        self.assertEqual(result["status"], "unresolved")
        self.assertIsNone(result["recording_key"])

    def test_clean_explicit_remix_edits_preserved(self):
        versions = [
            "Song One (Clean)",
            "Song One (Explicit)",
            "Song One (Remix)",
            "Song One (Artist B Remix)",
            "Song One (Radio Edit)",
            "Song One (Acoustic)",
            "Song One - Live at Venue",
        ]
        candidates = [candidate(title=title, isrc=None) for title in versions]
        resolver = Resolver(candidates)
        for title in versions:
            with self.subTest(title=title):
                # Each distinct title needs its own candidate to be exact.
                result = resolver.resolve(query(title=title, isrc=None))
                self.assertEqual(result["status"], "probable")
                self.assertEqual(result["reason"], "metadata_only")
                self.assertIsNone(result["recording_key"])
        # Original is not in the catalog and must not merge into a variant.
        missing = resolver.resolve(query(title="Song One", isrc=None))
        self.assertEqual(missing["status"], "unresolved")

    def test_remix_query_does_not_match_original_candidate(self):
        resolver = Resolver([candidate(title="Song One (Remix)", isrc=ISRC_A)])
        original = resolver.resolve(query(title="Song One", isrc=ISRC_A))
        self.assertEqual(original["status"], "unresolved")
        remix = resolver.resolve(query(title="Song One (Remix)", isrc=ISRC_A))
        self.assertEqual(remix["status"], "confirmed")
        self.assertEqual(remix["recording_key"], ISRC_A)

    def test_versions_with_distinct_isrcs_stay_distinct(self):
        resolver = Resolver(
            [
                candidate(title="Song One (Live)", isrc=ISRC_A),
                candidate(title="Song One (Studio)", isrc=ISRC_B),
            ]
        )
        live = resolver.resolve(query(title="Song One (Live)", isrc=ISRC_A))
        studio = resolver.resolve(query(title="Song One (Studio)", isrc=ISRC_B))
        self.assertEqual(live["recording_key"], ISRC_A)
        self.assertEqual(studio["recording_key"], ISRC_B)


class NonCatalogAndFixtureTests(unittest.TestCase):
    def test_empty_catalog_is_noncatalog_unresolved(self):
        result = Resolver([]).resolve(query())
        self.assertEqual(result["status"], "unresolved")
        self.assertEqual(result["reason"], "noncatalog")
        self.assertIsNone(result["recording_key"])
        self.assertEqual(result["artist"], "Artist A")

    def test_no_matching_candidate_is_noncatalog(self):
        result = Resolver([candidate()]).resolve(query(title="Unknown Song"))
        self.assertEqual(result["status"], "unresolved")
        self.assertEqual(result["reason"], "noncatalog")
        self.assertIsNone(result["recording_key"])
        self.assertIn("match:none", result["evidence"])

    def test_explicit_noncatalog_item_type(self):
        resolver = Resolver([candidate()])
        for item_type in ("noncatalog", "non-catalog", "NonCatalog"):
            with self.subTest(item_type=item_type):
                result = resolver.resolve(query(item_type=item_type, isrc=ISRC_A))
                self.assertEqual(result["status"], "unresolved")
                self.assertEqual(result["reason"], "noncatalog")
                self.assertIsNone(result["recording_key"])
                self.assertIn("item_type:noncatalog", result["evidence"])

    def test_known_fields_preserved_for_unresolved_noncatalog(self):
        result = Resolver([]).resolve(query(genre="Known Genre"))
        self.assertEqual(result["artist"], "Artist A")
        self.assertEqual(result["genre"], "Known Genre")
        self.assertEqual(result["status"], "unresolved")

    def test_absent_genre_filled_only_when_consistent(self):
        new = Resolver([candidate(genre="Rock")]).resolve(query())
        self.assertEqual(new["genre"], "Rock")
        conflict = Resolver(
            [
                candidate(genre="Rock", catalog_id="1"),
                candidate(genre="Jazz", catalog_id="2"),
            ]
        ).resolve(query(isrc=ISRC_A))
        self.assertEqual(conflict["status"], "confirmed")
        self.assertIsNone(conflict["genre"])
        self.assertIn("genre:conflict", conflict["evidence"])

    def test_malformed_candidates_ignored(self):
        resolver = Resolver([None, "bad", {}, candidate()])
        result = resolver.resolve(query(isrc=ISRC_A))
        self.assertEqual(result["status"], "confirmed")
        self.assertEqual(result["recording_key"], ISRC_A)

    def test_boolean_and_negative_durations_ignored(self):
        resolver = Resolver([candidate(duration_ms=True)])
        result = resolver.resolve(query(duration_ms=-5, isrc=ISRC_A))
        self.assertEqual(result["status"], "confirmed")
        self.assertEqual(result["recording_key"], ISRC_A)

    def test_result_has_exact_required_shape(self):
        result = Resolver([candidate()]).resolve(query())
        self.assertEqual(
            set(result.keys()),
            {"status", "artist", "genre", "recording_key", "reason", "evidence"},
        )
        self.assertIsInstance(result["evidence"], list)
        self.assertTrue(all(isinstance(item, str) for item in result["evidence"]))
        for status in ("confirmed", "probable", "ambiguous", "unresolved"):
            self.assertIn(
                status,
                {"confirmed", "probable", "ambiguous", "unresolved"},
            )

    def test_module_has_no_network_or_private_imports(self):
        source = Path(recording_identity.__file__).read_text(encoding="utf-8")
        for forbidden in (
            "urllib",
            "requests",
            "http.client",
            "socket",
            "analysis/local",
            "temp/",
        ):
            self.assertNotIn(forbidden, source)


if __name__ == "__main__":
    unittest.main()
