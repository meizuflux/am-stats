#!/usr/bin/env python3
"""Synthetic offline tests for analysis/recording_identity.py.

Only fake catalog dictionaries are used: no real snapshots, network calls,
credentials or personal data.
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

_THIS_DIR = Path(__file__).resolve().parent.parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats.identity import recording_identity  # noqa: E402
from amstats.identity.recording_identity import Resolver, normalize_isrc  # noqa: E402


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
            "USABC230001",
            "USABC23000011",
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

    def test_duplicate_isrc_sparse_metadata_confirmation_is_order_independent(self):
        complete = candidate(catalog_id="1001")
        sparse_variants = (
            candidate(catalog_id="1002", artist=None),
            candidate(catalog_id="1003", title=None),
            candidate(catalog_id="1004", artist=None, title=None),
        )
        for sparse in sparse_variants:
            expected = None
            for ordered in ([complete, sparse], [sparse, complete]):
                with self.subTest(
                    sparse=sparse["catalog_id"],
                    order=[item["catalog_id"] for item in ordered],
                ):
                    result = Resolver(ordered).resolve(query(isrc=ISRC_A))
                    self.assertEqual(result["status"], "confirmed")
                    self.assertEqual(result["recording_key"], ISRC_A)
                    self.assertEqual(result["reason"], "isrc_confirmed")
                    self.assertIn("artist:exact", result["evidence"])
                    self.assertIn("title:exact", result["evidence"])
                    if expected is None:
                        expected = result
                    else:
                        self.assertEqual(result, expected)

        # A sparse candidate alone cannot corroborate exact metadata.
        for sparse in sparse_variants:
            with self.subTest(sparse_only=sparse["catalog_id"]):
                result = Resolver([sparse]).resolve(query(isrc=ISRC_A))
                self.assertEqual(result["status"], "ambiguous")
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



def missing_artist_query(**overrides):
    base = {
        "title": "Song One",
        "artist": None,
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


class MissingArtistInferenceTests(unittest.TestCase):
    def inferred_resolver(self, candidates):
        return Resolver(candidates, infer_missing_artist=True)

    def test_default_strict_contract_unchanged(self):
        resolver = Resolver([candidate()])
        self.assertEqual(
            resolver.resolve(missing_artist_query())["reason"], "missing_artist"
        )
        explicit = resolver.resolve(missing_artist_query(), infer_missing_artist=True)
        self.assertEqual(explicit["status"], "probable")
        self.assertEqual(explicit["artist"], "Artist A")
        self.assertIsNone(explicit["recording_key"])

    def test_unique_artist_from_exact_title_album_and_duration(self):
        result = self.inferred_resolver([candidate()]).resolve(missing_artist_query())
        self.assertEqual(result["status"], "probable")
        self.assertEqual(result["artist"], "Artist A")
        self.assertEqual(result["genre"], "Pop")
        self.assertIsNone(result["recording_key"])
        self.assertEqual(result["reason"], "inferred_title_exact_album_duration")
        for token in (
            "query:missing_artist",
            "inference:missing_artist",
            "title:exact",
            "album:exact",
            "duration:within_1000ms",
            "artist:unique_normalized",
        ):
            self.assertIn(token, result["evidence"])

    def test_edition_delta_album_requires_duration_agreement(self):
        candidate_deluxe = candidate(album="Album One (Deluxe Edition)")
        ok = self.inferred_resolver([candidate_deluxe]).resolve(
            missing_artist_query(duration_ms=211000)
        )
        self.assertEqual(ok["status"], "probable")
        self.assertEqual(ok["artist"], "Artist A")
        self.assertEqual(ok["reason"], "inferred_title_edition_album_duration")
        self.assertIn("album:edition_diff", ok["evidence"])
        self.assertIn("duration:within_1000ms", ok["evidence"])

        conflict = self.inferred_resolver(
            [candidate(album="Album One (Deluxe Edition)", duration_ms=240000)]
        ).resolve(missing_artist_query(duration_ms=210000))
        self.assertEqual(conflict["status"], "unresolved")
        self.assertEqual(conflict["reason"], "duration_conflict")
        self.assertIsNone(conflict["artist"])

        missing_duration = self.inferred_resolver(
            [candidate(album="Album One (Deluxe Edition)", duration_ms=None)]
        ).resolve(missing_artist_query(duration_ms=210000))
        self.assertEqual(missing_duration["status"], "unresolved")
        self.assertIsNone(missing_duration["artist"])

    def test_duration_conflict_rejected_even_exact_album(self):
        result = self.inferred_resolver(
            [candidate(duration_ms=240000)]
        ).resolve(missing_artist_query(duration_ms=210000))
        self.assertEqual(result["status"], "unresolved")
        self.assertEqual(result["reason"], "duration_conflict")
        self.assertIn("conflict:duration", result["evidence"])
        self.assertIsNone(result["artist"])

    def test_multiple_artists_are_ambiguous_and_never_guessed(self):
        candidates = [
            candidate(artist="Artist A", catalog_id="1"),
            candidate(artist="Artist B", catalog_id="2"),
        ]
        for ordered in (candidates, list(reversed(candidates))):
            result = self.inferred_resolver(ordered).resolve(missing_artist_query())
            self.assertEqual(result["status"], "ambiguous")
            self.assertEqual(result["reason"], "ambiguous_artist")
            self.assertIsNone(result["artist"])
            self.assertIsNone(result["genre"])
            self.assertIsNone(result["recording_key"])
            self.assertIn("conflict:artist", result["evidence"])

    def test_missing_album_requires_unique_duration_matched_artist(self):
        unique = self.inferred_resolver([candidate()]).resolve(
            missing_artist_query(album=None)
        )
        self.assertEqual(unique["status"], "probable")
        self.assertEqual(unique["reason"], "inferred_title_missing_album_duration")
        self.assertIn("album:missing", unique["evidence"])
        self.assertIn("duration:within_1000ms", unique["evidence"])

        ambiguous = self.inferred_resolver(
            [
                candidate(artist="Artist A", album="Album One", catalog_id="1"),
                candidate(artist="Artist B", album="Other Album", catalog_id="2"),
            ]
        ).resolve(missing_artist_query(album=None))
        self.assertEqual(ambiguous["status"], "ambiguous")
        self.assertIsNone(ambiguous["artist"])

        # Missing album without duration agreement is insufficient evidence.
        no_duration = self.inferred_resolver(
            [candidate(album=None, duration_ms=210000)]
        ).resolve(missing_artist_query(album=None, duration_ms=None))
        self.assertEqual(no_duration["status"], "unresolved")
        self.assertIsNone(no_duration["artist"])

        candidate_missing_album = self.inferred_resolver(
            [candidate(album=None)]
        ).resolve(missing_artist_query(album="Album One"))
        self.assertEqual(candidate_missing_album["status"], "probable")
        self.assertEqual(
            candidate_missing_album["reason"], "inferred_title_missing_album_duration"
        )

    def test_missing_duration_requires_exact_album_and_unique_artist(self):
        exact_unique = self.inferred_resolver([candidate()]).resolve(
            missing_artist_query(duration_ms=None)
        )
        self.assertEqual(exact_unique["status"], "probable")
        self.assertEqual(
            exact_unique["reason"], "inferred_title_exact_album_unique_artist"
        )
        self.assertIn("duration:unavailable", exact_unique["evidence"])

        candidate_no_duration = self.inferred_resolver(
            [candidate(duration_ms=None)]
        ).resolve(missing_artist_query(duration_ms=210000))
        self.assertEqual(candidate_no_duration["status"], "probable")
        self.assertEqual(
            candidate_no_duration["reason"],
            "inferred_title_exact_album_unique_artist",
        )

        ambiguous = self.inferred_resolver(
            [
                candidate(artist="Artist A", catalog_id="1"),
                candidate(artist="Artist B", catalog_id="2"),
            ]
        ).resolve(missing_artist_query(duration_ms=None))
        self.assertEqual(ambiguous["status"], "ambiguous")
        self.assertIsNone(ambiguous["artist"])

        edition_no_duration = self.inferred_resolver(
            [candidate(album="Album One (Deluxe Edition)")]
        ).resolve(missing_artist_query(duration_ms=None))
        self.assertEqual(edition_no_duration["status"], "unresolved")
        self.assertIsNone(edition_no_duration["artist"])

    def test_title_qualifiers_are_preserved_not_stripped(self):
        candidates = [
            candidate(title="Song One (Live)", artist="Live Artist", catalog_id="1"),
            candidate(title="Song One (Remix)", artist="Remix Artist", catalog_id="2"),
            candidate(title="Song One (Clean)", artist="Clean Artist", catalog_id="3"),
            candidate(title="Song One (Acoustic)", artist="Acoustic Artist", catalog_id="4"),
        ]
        resolver = self.inferred_resolver(candidates)
        for title, expected in (
            ("Song One (Live)", "Live Artist"),
            ("Song One (Remix)", "Remix Artist"),
            ("Song One (Clean)", "Clean Artist"),
            ("Song One (Acoustic)", "Acoustic Artist"),
        ):
            with self.subTest(title=title):
                result = resolver.resolve(missing_artist_query(title=title))
                self.assertEqual(result["status"], "probable")
                self.assertEqual(result["artist"], expected)
        # Unqualified title never collapses into a qualified version.
        self.assertEqual(
            resolver.resolve(missing_artist_query(title="Song One"))["status"],
            "unresolved",
        )

    def test_title_only_or_no_candidate_stays_unresolved(self):
        result = self.inferred_resolver([candidate()]).resolve(
            missing_artist_query(title="Different Song")
        )
        self.assertEqual(result["status"], "unresolved")
        self.assertEqual(result["reason"], "noncatalog")
        self.assertIsNone(result["artist"])
        empty = self.inferred_resolver([]).resolve(missing_artist_query())
        self.assertEqual(empty["status"], "unresolved")
        self.assertIsNone(empty["artist"])

    def test_album_conflict_and_artistless_candidates_do_not_fill(self):
        conflict = self.inferred_resolver(
            [candidate(album="Different Album")]
        ).resolve(missing_artist_query(album="Album One"))
        self.assertEqual(conflict["status"], "unresolved")
        self.assertEqual(conflict["reason"], "inferred_album_conflict")
        self.assertIsNone(conflict["artist"])

        artistless = self.inferred_resolver([candidate(artist=None)]).resolve(
            missing_artist_query()
        )
        self.assertEqual(artistless["status"], "unresolved")
        self.assertEqual(artistless["reason"], "inferred_no_artist_candidate")
        self.assertIsNone(artistless["artist"])

        # An exact-album artist still resolves when a different-album title
        # candidate is disqualified as an album conflict.
        mixed = self.inferred_resolver(
            [
                candidate(artist="Artist A", album="Album One", catalog_id="1"),
                candidate(artist="Artist B", album="Other Album", catalog_id="2"),
            ]
        ).resolve(missing_artist_query(album="Album One"))
        self.assertEqual(mixed["status"], "probable")
        self.assertEqual(mixed["artist"], "Artist A")

    def test_known_genre_preserved_and_genre_conflict_leaves_genre_null(self):
        preserved = self.inferred_resolver([candidate(genre="Catalog Rock")]).resolve(
            missing_artist_query(genre="My Genre")
        )
        self.assertEqual(preserved["status"], "probable")
        self.assertEqual(preserved["artist"], "Artist A")
        self.assertEqual(preserved["genre"], "My Genre")
        self.assertIn("conflict:genre", preserved["evidence"])
        self.assertIn("genre:preserved_query", preserved["evidence"])

        genre_conflict = self.inferred_resolver(
            [
                candidate(genre="Rock", catalog_id="1"),
                candidate(genre="Jazz", catalog_id="2"),
            ]
        ).resolve(missing_artist_query())
        self.assertEqual(genre_conflict["status"], "probable")
        self.assertEqual(genre_conflict["artist"], "Artist A")
        self.assertIsNone(genre_conflict["genre"])
        self.assertIn("genre:conflict", genre_conflict["evidence"])

    def test_noncatalog_item_types_and_isrc_queries_remain_strict(self):
        resolver = self.inferred_resolver([candidate()])
        for item_type in ("STREAM", "AGGREGATE_NON_CATALOG_PLAY_TIME", "noncatalog"):
            with self.subTest(item_type=item_type):
                result = resolver.resolve(
                    missing_artist_query(item_type=item_type)
                )
                self.assertEqual(result["status"], "unresolved")
                self.assertEqual(result["reason"], "noncatalog")
                self.assertIsNone(result["artist"])
        isrc_query = resolver.resolve(missing_artist_query(isrc=ISRC_A))
        self.assertEqual(isrc_query["status"], "unresolved")
        self.assertIsNone(isrc_query["recording_key"])

    def test_album_metadata_tier_is_probable_and_rejects_conflicts(self):
        metadata = [
            {
                "album": "Album One",
                "artist": "Album Artist",
                "artists": "Album Artist",
                "source": "container_details_album",
            }
        ]
        resolver = Resolver([], infer_missing_artist=True, album_metadata=metadata)
        result = resolver.resolve(
            missing_artist_query(title="Unknown Title", duration_ms=None)
        )
        self.assertEqual(result["status"], "probable")
        self.assertEqual(result["artist"], "Album Artist")
        self.assertIsNone(result["recording_key"])
        self.assertEqual(result["reason"], "inferred_album_metadata")
        self.assertIn("album:container_details_exact", result["evidence"])

        # Multi-artist list or conflicting album records are rejected.
        for bad_metadata in (
            [
                {
                    "album": "Album One",
                    "artist": "Album Artist",
                    "artists": "Album Artist, Featured Artist",
                    "source": "container_details_album",
                }
            ],
            [
                {
                    "album": "Album One",
                    "artist": "Album Artist",
                    "artists": "Album Artist",
                    "source": "container_details_album",
                },
                {
                    "album": "Album One",
                    "artist": "Other Album Artist",
                    "artists": "Other Album Artist",
                    "source": "container_details_album",
                },
            ],
            [
                {
                    "album": "Album One",
                    "artist": "Various Artists",
                    "artists": "Various Artists",
                    "source": "container_details_album",
                }
            ],
        ):
            with self.subTest(bad_metadata=bad_metadata):
                rejected = Resolver(
                    [], infer_missing_artist=True, album_metadata=bad_metadata
                ).resolve(
                    missing_artist_query(title="Unknown Title", duration_ms=None)
                )
                self.assertEqual(rejected["status"], "unresolved")
                self.assertIsNone(rejected["artist"])

        # Known exact-album candidate artist conflict blocks metadata.
        conflict_candidates = [
            candidate(
                title="Other Song",
                artist="Other Artist",
                album="Album One",
                catalog_id="1",
            )
        ]
        conflict = Resolver(
            conflict_candidates,
            infer_missing_artist=True,
            album_metadata=metadata,
        ).resolve(missing_artist_query(title="Unknown Title"))
        self.assertEqual(conflict["status"], "unresolved")
        self.assertIsNone(conflict["artist"])

    def test_album_consensus_requires_two_tracks_and_single_artist(self):
        candidates = [
            candidate(
                title="Track One",
                artist="Artist A",
                album="Album One",
                catalog_id="1",
            ),
            candidate(
                title="Track Two",
                artist="Artist A",
                album="Album One",
                catalog_id="2",
            ),
        ]
        resolver = self.inferred_resolver(candidates)
        result = resolver.resolve(
            missing_artist_query(title="Unknown Title", album="Album One")
        )
        self.assertEqual(result["status"], "probable")
        self.assertEqual(result["artist"], "Artist A")
        self.assertIsNone(result["recording_key"])
        self.assertEqual(result["reason"], "inferred_album_artist_consensus")
        self.assertIn("album:consensus_exact", result["evidence"])
        self.assertIn("album_consensus_tracks:2", result["evidence"])

        one_track = self.inferred_resolver([candidates[0]]).resolve(
            missing_artist_query(title="Unknown Title", album="Album One")
        )
        self.assertEqual(one_track["status"], "unresolved")
        self.assertIsNone(one_track["artist"])

        multi_artist = self.inferred_resolver(
            [
                candidates[0],
                candidate(
                    title="Track Two",
                    artist="Artist B",
                    album="Album One",
                    catalog_id="2",
                ),
            ]
        ).resolve(missing_artist_query(title="Unknown Title", album="Album One"))
        self.assertEqual(multi_artist["status"], "unresolved")
        self.assertIsNone(multi_artist["artist"])

        edition = self.inferred_resolver(candidates).resolve(
            missing_artist_query(
                title="Unknown Title", album="Album One (Deluxe Edition)"
            )
        )
        self.assertEqual(edition["status"], "unresolved")
        self.assertIsNone(edition["artist"])

        missing_album = self.inferred_resolver(candidates).resolve(
            missing_artist_query(title="Unknown Title", album=None)
        )
        self.assertEqual(missing_album["status"], "unresolved")
        self.assertIsNone(missing_album["artist"])
        self.assertNotEqual(missing_album["reason"], "inferred_album_artist_consensus")

    def test_history_title_artist_requires_corroboration_and_is_conflict_safe(self):
        history = [
            candidate(
                title="Song One",
                artist="History Artist",
                album=None,
                duration_ms=None,
                isrc=None,
                catalog_id=None,
                source="track_play_history",
            ),
            candidate(
                title="Song One",
                artist="History Artist",
                album=None,
                duration_ms=None,
                isrc=None,
                catalog_id=None,
                source="daily_tracks_history",
            ),
        ]
        resolver = self.inferred_resolver(history)
        result = resolver.resolve(
            missing_artist_query(album="Any Album", duration_ms=210000)
        )
        self.assertEqual(result["status"], "probable")
        self.assertEqual(result["artist"], "History Artist")
        self.assertEqual(result["reason"], "inferred_title_history_artist")
        self.assertIsNone(result["recording_key"])

        single_source = self.inferred_resolver([history[0]]).resolve(
            missing_artist_query(album="Any Album", duration_ms=210000)
        )
        self.assertEqual(single_source["status"], "unresolved")
        self.assertIsNone(single_source["artist"])

        conflicting = self.inferred_resolver(
            [
                history[0],
                candidate(
                    title="Song One",
                    artist="Other History Artist",
                    album=None,
                    duration_ms=None,
                    isrc=None,
                    catalog_id=None,
                    source="favorites_history",
                ),
            ]
        ).resolve(missing_artist_query(album="Any Album", duration_ms=210000))
        self.assertEqual(conflicting["status"], "unresolved")
        self.assertIsNone(conflicting["artist"])

        for overrides in ({"album": None}, {"duration_ms": None}):
            with self.subTest(overrides=overrides):
                missing_context = resolver.resolve(
                    missing_artist_query(**overrides)
                )
                self.assertEqual(missing_context["status"], "unresolved")
                self.assertIsNone(missing_context["artist"])

        metadata = [
            {
                "album": "Any Album",
                "artist": "Album Artist",
                "artists": "Album Artist",
                "source": "container_details_album",
            }
        ]
        cross_conflict = Resolver(
            history, infer_missing_artist=True, album_metadata=metadata
        ).resolve(missing_artist_query(album="Any Album", duration_ms=210000))
        self.assertEqual(cross_conflict["status"], "ambiguous")
        self.assertEqual(cross_conflict["reason"], "ambiguous_inferred_sources")
        self.assertIsNone(cross_conflict["artist"])

        # History-only candidates never affect the strict resolver or known artist path.
        strict = Resolver(history)
        self.assertEqual(
            strict.resolve(
                missing_artist_query(album="Any Album", duration_ms=210000)
            )["reason"],
            "missing_artist",
        )
        self.assertEqual(
            strict.resolve(
                missing_artist_query(
                    artist="Other Artist", album="Any Album", duration_ms=210000
                )
            )["status"],
            "unresolved",
        )

    def test_new_tiers_do_not_override_duration_conflict_ambiguity_or_noncatalog(self):
        metadata = [
            {
                "album": "Album One",
                "artist": "Album Artist",
                "artists": "Album Artist",
                "source": "container_details_album",
            }
        ]
        duration_conflict = Resolver(
            [candidate(duration_ms=240000)],
            infer_missing_artist=True,
            album_metadata=metadata,
        ).resolve(missing_artist_query())
        self.assertEqual(duration_conflict["status"], "unresolved")
        self.assertEqual(duration_conflict["reason"], "duration_conflict")
        self.assertIsNone(duration_conflict["artist"])

        ambiguous = Resolver(
            [
                candidate(artist="Artist A", catalog_id="1"),
                candidate(artist="Artist B", catalog_id="2"),
            ],
            infer_missing_artist=True,
            album_metadata=metadata,
        ).resolve(missing_artist_query())
        self.assertEqual(ambiguous["status"], "ambiguous")
        self.assertEqual(ambiguous["reason"], "ambiguous_artist")
        self.assertIsNone(ambiguous["artist"])

        noncatalog_types = (
            "STREAM",
            "AGGREGATE_NON_CATALOG_PLAY_TIME",
            "TIMED_METADATA_PING",
            "noncatalog",
        )
        consensus = [
            candidate(title="Track One", artist="Artist A", album="Album One", catalog_id="1"),
            candidate(title="Track Two", artist="Artist A", album="Album One", catalog_id="2"),
        ]
        for item_type in noncatalog_types:
            with self.subTest(item_type=item_type):
                result = Resolver(
                    consensus,
                    infer_missing_artist=True,
                    album_metadata=metadata,
                ).resolve(
                    missing_artist_query(
                        title="Unknown Title", item_type=item_type
                    )
                )
                self.assertEqual(result["status"], "unresolved")
                self.assertEqual(result["reason"], "noncatalog")
                self.assertIsNone(result["artist"])

    def test_new_tier_idempotent_and_order_independent(self):
        metadata = [
            {
                "album": "Album One",
                "artist": "Artist A",
                "artists": "Artist A",
                "source": "container_details_album",
            }
        ]
        candidates = [
            candidate(title="Track One", artist="Artist A", album="Album One", catalog_id="1"),
            candidate(title="Track Two", artist="Artist A", album="Album One", catalog_id="2"),
        ]
        resolver = Resolver(
            candidates, infer_missing_artist=True, album_metadata=metadata
        )
        query_row = missing_artist_query(title="Unknown Title")
        first = resolver.resolve(query_row)
        second = resolver.resolve(query_row)
        self.assertEqual(first, second)
        self.assertEqual(first["reason"], "inferred_album_metadata")
        reverse = Resolver(
            list(reversed(candidates)),
            infer_missing_artist=True,
            album_metadata=list(reversed(metadata)),
        ).resolve(query_row)
        self.assertEqual(first, reverse)

    def test_order_independence_and_display_choice_are_deterministic(self):
        candidates = [
            candidate(artist="Artist A", catalog_id="1"),
            candidate(artist="artist a", catalog_id="2"),
        ]
        forward = self.inferred_resolver(candidates).resolve(missing_artist_query())
        reverse = self.inferred_resolver(list(reversed(candidates))).resolve(
            missing_artist_query()
        )
        self.assertEqual(forward, reverse)
        self.assertEqual(forward["status"], "probable")
        self.assertEqual(forward["artist"], "Artist A")

    def test_edition_qualifiers_directors_cut_original_and_video_album(self):
        cases = (
            ("Album: DIRECTOR'S CUT", "Album"),
            ("Album (Director's Cut)", "Album"),
            ("Album (Video Album)", "Album"),
            ("Track [Music from the HBO Original Series Show] - Single", "Track - Single"),
        )
        for query_album, cand_album in cases:
            with self.subTest(query_album=query_album, cand_album=cand_album):
                res = self.inferred_resolver(
                    [candidate(album=cand_album, duration_ms=200000, genre="Hip-Hop")]
                ).resolve(missing_artist_query(album=query_album, duration_ms=200000))
                self.assertEqual(res["status"], "probable")
                self.assertEqual(res["artist"], "Artist A")
                self.assertEqual(res["reason"], "inferred_title_edition_album_duration")

    def test_corroborated_album_conflict_accepts_dual_agreement_and_blocks_conflicts(self):
        agreeing = [
            candidate(album="Trilogy", artist="The Weeknd", genre="R&B/Soul", duration_ms=349033),
            candidate(album=None, artist="The Weeknd", source="daily_tracks_history", duration_ms=None, isrc=None, catalog_id=None),
            candidate(album=None, artist="The Weeknd", source="track_play_history", duration_ms=None, isrc=None, catalog_id=None),
        ]
        ok = self.inferred_resolver(agreeing).resolve(
            missing_artist_query(album="Thursday (Original)", duration_ms=349050)
        )
        self.assertEqual(ok["status"], "probable")
        self.assertEqual(ok["artist"], "The Weeknd")
        self.assertEqual(ok["genre"], "R&B/Soul")
        self.assertEqual(ok["reason"], "inferred_album_conflict_corroborated")
        self.assertIn("album:conflict_corroborated", ok["evidence"])

        disagreeing = [
            candidate(album="Status Update", artist="Other Artist", genre="Local Files", duration_ms=241958),
            candidate(album=None, artist="Real Artist", source="daily_tracks_history", duration_ms=None, isrc=None, catalog_id=None),
            candidate(album=None, artist="Real Artist", source="track_play_history", duration_ms=None, isrc=None, catalog_id=None),
        ]
        blocked = self.inferred_resolver(disagreeing).resolve(
            missing_artist_query(album="Single Name - Single", duration_ms=242000)
        )
        self.assertEqual(blocked["status"], "unresolved")
        self.assertEqual(blocked["reason"], "inferred_album_conflict")
        self.assertIsNone(blocked["artist"])

        # Multiple duration-compatible catalog artists block corroboration.
        ambig = [
            candidate(album="Status Update", artist="Other Artist", genre="Local Files", duration_ms=241958),
            candidate(album="Single Name", artist="Real Artist", genre=None, duration_ms=242021, source="library_import_tracks"),
            candidate(album=None, artist="Real Artist", source="daily_tracks_history", duration_ms=None, isrc=None, catalog_id=None),
            candidate(album=None, artist="Real Artist", source="track_play_history", duration_ms=None, isrc=None, catalog_id=None),
        ]
        blocked2 = self.inferred_resolver(ambig).resolve(
            missing_artist_query(album="Single Name - Single", duration_ms=242000)
        )
        self.assertEqual(blocked2["status"], "unresolved")
        self.assertIsNone(blocked2["artist"])

    def test_infer_missing_genre_opt_in_and_skips_local_files(self):
        candidates = [
            candidate(title="Track A", artist="Artist G", album="Album G", genre="Dance", catalog_id="1"),
            candidate(title="Track B", artist="Artist Local", album="Album L", genre="Local Files", catalog_id="2"),
            candidate(title="Track C1", artist="Artist Multi", album="Album M1", genre="Pop", catalog_id="3"),
            candidate(title="Track C2", artist="Artist Multi", album="Album M2", genre="Rock", catalog_id="4"),
        ]
        strict = Resolver(candidates, infer_missing_artist=True, infer_missing_genre=False)
        self.assertIsNone(
            strict.resolve({"artist": "Artist G", "title": "Unseen Track", "album": "Album G"})["genre"]
        )

        with_genre = Resolver(candidates, infer_missing_artist=True, infer_missing_genre=True)
        album_hit = with_genre.resolve({"artist": "Artist G", "title": "Unseen Track", "album": "Album G"})
        self.assertEqual(album_hit["status"], "probable")
        self.assertEqual(album_hit["genre"], "Dance")
        self.assertIn("genre:artist_album_unique", album_hit["evidence"])

        artist_hit = with_genre.resolve({"artist": "Artist G", "title": "Other Track", "album": "Other Album"})
        self.assertEqual(artist_hit["genre"], "Dance")
        self.assertIn("genre:artist_unique", artist_hit["evidence"])

        # Synthetic "Local Files" genre is ignored.
        local_skip = with_genre.resolve({"artist": "Artist Local", "title": "Other", "album": "Album L"})
        self.assertIsNone(local_skip["genre"])

        # Multi-genre artist does not guess when album doesn't match.
        multi_skip = with_genre.resolve({"artist": "Artist Multi", "title": "Other", "album": "Other Album"})
        self.assertIsNone(multi_skip["genre"])

        # Known query genre is preserved.
        preserved = with_genre.resolve({"artist": "Artist G", "title": "Unseen", "album": "Album G", "genre": "Electronic"})
        self.assertEqual(preserved["genre"], "Electronic")

    def test_genre_alias_normalization_unifies_hip_hop_and_rap(self):
        candidates = [
            candidate(title="Track 1", artist="FutureTest", album="DS2", genre="Hip-Hop/Rap", catalog_id="1"),
            candidate(title="Track 2", artist="FutureTest", album="DS2", genre="Rap", catalog_id="2"),
            candidate(title="Track 3", artist="FutureTest", album="DS2", genre="Hip-Hop", catalog_id="3"),
        ]
        res = Resolver(candidates, infer_missing_artist=True, infer_missing_genre=True).resolve(
            {"artist": "FutureTest", "title": "Unseen Track", "album": "DS2"}
        )
        self.assertEqual(res["status"], "probable")
        self.assertEqual(res["genre"], "Hip-Hop/Rap")
        self.assertIn("genre:artist_album_unique", res["evidence"])

    def test_edition_suffixed_other_artist_marks_cover_ambiguous(self):
        candidates = [
            candidate(
                title="sample track",
                artist="Cover Artist",
                album="Classic Album",
                genre="Folk",
                duration_ms=316257,
                isrc=None,
                catalog_id="1",
            ),
            candidate(
                title="Sample Track (2010 Remaster)",
                artist="Original Band",
                album="Classic Album (2010 Remaster)",
                genre="Alternative",
                duration_ms=316091,
                isrc=None,
                catalog_id="2",
            ),
        ]
        res = Resolver(candidates, infer_missing_artist=True, infer_missing_genre=True).resolve(
            query(title="Sample Track", artist=None, album="Classic Album", duration_ms=316232)
        )
        self.assertEqual(res["status"], "ambiguous")
        self.assertIsNone(res["artist"])
        self.assertEqual(res["reason"], "ambiguous_artist")
        self.assertIn("conflict:title_edition_artist", res["evidence"])

    def test_stripped_trailing_qualifier_recovers_exact_album_and_duration(self):
        candidates = [
            candidate(
                title="Opening Cut (Intro)",
                artist="Artist One",
                album="Debut LP",
                genre="Hip-Hop/Rap",
                duration_ms=211773,
                isrc=None,
                catalog_id="10",
            ),
            candidate(
                title="Club Anthem (feat. Guest) [VIP]",
                artist="Artist Two",
                album="Remixes LP",
                genre="Electronic",
                duration_ms=174000,
                isrc=None,
                catalog_id="11",
            ),
            candidate(
                title="Ballad",
                artist="Artist Three",
                album="Studio EP",
                genre="R&B/Soul",
                duration_ms=228382,
                isrc=None,
                catalog_id="12",
            ),
            candidate(
                title="Ballad (Live)",
                artist="Artist Three",
                album="Live At Stadium",
                genre="R&B/Soul",
                duration_ms=242899,
                isrc=None,
                catalog_id="13",
            ),
            candidate(
                title="Same Album Track",
                artist="Artist Four",
                album="Conflict LP",
                genre="Pop",
                duration_ms=240000,
                isrc=None,
                catalog_id="14",
            ),
            candidate(
                title="Same Album Track (Live)",
                artist="Artist Four",
                album="Conflict LP",
                genre="Pop",
                duration_ms=180000,
                isrc=None,
                catalog_id="15",
            ),
            candidate(
                title="Dual Version (Clean)",
                artist="Artist Five",
                album="Dual LP",
                genre="Pop",
                duration_ms=195000,
                isrc=None,
                catalog_id="16",
            ),
            candidate(
                title="Dual Version (Explicit)",
                artist="Artist Five",
                album="Dual LP",
                genre="Pop",
                duration_ms=195000,
                isrc=None,
                catalog_id="17",
            ),
            candidate(
                title="Other Compilation Track",
                artist="Artist Six",
                album="Dual LP",
                genre="Pop",
                duration_ms=210000,
                isrc=None,
                catalog_id="18",
            ),
        ]
        resolver = Resolver(
            candidates, infer_missing_artist=True, infer_missing_genre=True
        )

        # Single trailing qualifier stripped by Play Activity.
        intro = resolver.resolve(
            missing_artist_query(
                title="Opening Cut", album="Debut LP", duration_ms=211820
            )
        )
        self.assertEqual(intro["status"], "probable")
        self.assertEqual(intro["artist"], "Artist One")
        self.assertEqual(intro["genre"], "Hip-Hop/Rap")
        self.assertIsNone(intro["recording_key"])
        self.assertEqual(
            intro["reason"],
            "inferred_stripped_title_qualifier_exact_album_duration",
        )
        self.assertIn("title:stripped_trailing_qualifier", intro["evidence"])

        # Stacked trailing qualifier where only outer [VIP] was stripped.
        vip = resolver.resolve(
            missing_artist_query(
                title="Club Anthem (feat. Guest)",
                album="Remixes LP",
                duration_ms=174056,
            )
        )
        self.assertEqual(vip["status"], "probable")
        self.assertEqual(vip["artist"], "Artist Two")
        self.assertEqual(vip["genre"], "Electronic")

        # Cross-album studio track duration conflict does not block exact-album live match.
        live = resolver.resolve(
            missing_artist_query(
                title="Ballad", album="Live At Stadium", duration_ms=242944
            )
        )
        self.assertEqual(live["status"], "probable")
        self.assertEqual(live["artist"], "Artist Three")
        self.assertEqual(live["genre"], "R&B/Soul")

        # Negative guards: wrong album, missing duration, duration > 1000ms,
        # exact-album exact-title duration conflict, and multiple qualified titles.
        for label, q_overrides in (
            (
                "wrong_album",
                {"title": "Opening Cut", "album": "Other LP", "duration_ms": 211773},
            ),
            (
                "missing_duration",
                {"title": "Opening Cut", "album": "Debut LP", "duration_ms": None},
            ),
            (
                "duration_mismatch",
                {"title": "Opening Cut", "album": "Debut LP", "duration_ms": 215000},
            ),
            (
                "same_album_exact_title_duration_conflict",
                {
                    "title": "Same Album Track",
                    "album": "Conflict LP",
                    "duration_ms": 180000,
                },
            ),
            (
                "multiple_qualified_titles",
                {"title": "Dual Version", "album": "Dual LP", "duration_ms": 195000},
            ),
        ):
            with self.subTest(case=label):
                blocked = resolver.resolve(missing_artist_query(**q_overrides))
                self.assertEqual(blocked["status"], "unresolved")
                self.assertIsNone(blocked["artist"])

        # Strict resolver never infers missing artist.
        strict = Resolver(candidates, infer_missing_artist=False)
        strict_res = strict.resolve(
            missing_artist_query(
                title="Opening Cut", album="Debut LP", duration_ms=211773
            )
        )
        self.assertEqual(strict_res["status"], "unresolved")
        self.assertEqual(strict_res["reason"], "missing_artist")


if __name__ == "__main__":
    unittest.main()
