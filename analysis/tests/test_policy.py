import itertools
import unittest

import duckdb

from amstats.identity import policy
from amstats.ingestion import library
from amstats.storage import facts
from tests.test_resolution import MusicFixture


class PolicyPredicateTests(unittest.TestCase):
    def test_same_audio_variant_matches_legacy_supplement_case_for_all_null_true_false(self):
        db = duckdb.connect(":memory:")
        values = (None, True, False)
        for left, right in itertools.product(values, values):
            legacy = db.execute(
                """
                SELECT CASE
                         WHEN l IS NOT NULL AND r IS NOT NULL THEN l=r
                         WHEN l IS NULL THEN NOT coalesce(r, false)
                         ELSE NOT l
                       END
                FROM (SELECT ?::BOOLEAN AS l, ?::BOOLEAN AS r)
                """,
                [left, right],
            ).fetchone()[0]
            new = db.execute(
                f"SELECT {policy.same_audio_variant('l', 'r')} "
                "FROM (SELECT ?::BOOLEAN AS l, ?::BOOLEAN AS r)",
                [left, right],
            ).fetchone()[0]
            self.assertIsNotNone(new)
            self.assertEqual(new, legacy, (left, right))


class QualifierVariantTests(MusicFixture):
    def _play(self, hour, title):
        return {
            "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
            "Event Start Timestamp": f"2026-01-01T{hour:02d}:00:00Z",
            "Event End Timestamp": f"2026-01-01T{hour:02d}:03:20Z",
            "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "200000",
            "Song Name": title, "Artist Name": "Credit", "Album Name": f"Record {hour}",
            "Media Duration In Milliseconds": "200400",
        }

    def test_marked_plays_never_link_to_unmarked_audio_but_omitted_qualifiers_do(self):
        # (play title, library title, expected rule)
        cases = [
            ("Song (Live)", "Song", "no_release_match"),
            ("Song (Remix)", "Song", "no_release_match"),
            ("Song (feat. Guest)", "Song (Live)", "no_release_match"),
            # Activity often omits a qualifier; absence is not a conflict.
            ("Song", "Song (Acoustic)", "exact_album_qualifier_match"),
            ("Song", "Song (Remastered)", "exact_album_qualifier_match"),
            ("Song (feat. Guest)", "Song", "exact_album_qualifier_match"),
        ]
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Credit"}])
        self.archive(library.TRACKS_ZIP, [
            {"Title": lib_title, "Artist": "Credit", "Album": f"Record {i}",
             "Track Duration": 200000, "Genre": "Rock",
             "Track Identifier": f"lib{i}", "Apple Music Track Identifier": str(100 + i)}
            for i, (_, lib_title, _) in enumerate(cases)
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            self._play(i, play_title) for i, (play_title, _, _) in enumerate(cases)
        ])
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True)
        rows = self.query("SELECT match_reason FROM activity_events ORDER BY start_utc")
        self.assertEqual([r[0] for r in rows], [c[2] for c in cases])
