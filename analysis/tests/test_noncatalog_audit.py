#!/usr/bin/env python3
"""Synthetic unit tests for analysis/noncatalog_audit.py."""

from __future__ import annotations

import csv
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

_THIS_DIR = Path(__file__).resolve().parent.parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats.ingestion import library  # noqa: E402
from amstats.validation import noncatalog_audit as nca  # noqa: E402


def _write_synthetic_export(root: Path) -> Path:
    act = root / "Apple Music Activity"
    act.mkdir(parents=True, exist_ok=True)

    tracks = [
        {
            "Title": "Secret Demo Track",
            "Album": "Private Vault",
            "Track Duration": 200000,
            "Track Identifier": "1",
            "Audio File Extension": "m4a",
            # No Apple Music Track Identifier -> proxy
        },
        {
            "Title": "Catalog Track",
            "Album": "Public Album",
            "Track Duration": 180000,
            "Track Identifier": "2",
            "Apple Music Track Identifier": "1234567890",
            "Audio File Extension": "m4a",
        },
        {
            "Title": "Dup A",
            "Album": "A",
            "Track Duration": 150000,
            "Track Identifier": "3",
        },
        {
            "Title": "Dup B",
            "Album": "B",
            "Track Duration": 150000,
            "Track Identifier": "4",
        },
    ]
    with zipfile.ZipFile(act / library.TRACKS_ZIP, "w") as zf:
        zf.writestr("Apple Music Library Tracks.json", json.dumps(tracks))
    with zipfile.ZipFile(act / library.PLAYLISTS_ZIP, "w") as zf:
        zf.writestr("Apple Music Library Playlists.json", json.dumps([]))

    # Deleted track present only in Library Activity
    la_records = [
        {
            "Transaction Type": "deleteItems",
            "Tracks": [
                {
                    "Title": "Deleted Track",
                    "Album": "Gone Album",
                    "Track Identifier": "999",
                    "Track Duration": 222222,
                }
            ],
        }
    ]
    with zipfile.ZipFile(act / "Apple Music Library Activity.json.zip", "w") as zf:
        zf.writestr("Apple Music Library Activity.json", json.dumps(la_records))

    # Import Tracks stores Track Duration as a numeric string in ms in real exports
    with zipfile.ZipFile(act / "Apple Music Library Import Tracks.json.zip", "w") as zf:
        zf.writestr("Apple Music Library Import Tracks.json", json.dumps([{"Track Duration": "234567"}]))

    cols = [
        "Event Type",
        "Media Type",
        "Item Type",
        "Event Start Timestamp",
        "Event End Timestamp",
        "UTC Offset In Seconds",
        "Play Duration Milliseconds",
        "Media Duration In Milliseconds",
        "Start Position In Milliseconds",
        "End Position In Milliseconds",
        "End Reason Type",
        "Device Identifier",
        "Device OS Name",
        "Device Type",
        "Device App Name",
        "Device App Version",
        "Source Type",
        "Container Type",
        "Offline",
        "Auto Play",
        "Shuffle Play",
        "Ownership Type",
        "Song Name",
        "Album Name",
    ]
    rows = [
        # Catalog event overlapping the first non-catalog event (10:00:00..10:03:00)
        ["PLAY_END", "AUDIO", "ITUNES_STORE_CONTENT", "2026-01-01T10:00:00Z", "2026-01-01T10:03:00Z", "0", "180000", "180000", "0", "180000", "NATURAL_END_OF_TRACK", "RAW-DEVICE-SECRET", "iOS", "iPhone", "Music", "1.0", "ORIGINATING_DEVICE", "UNKNOWN", "false", "AUTO_OFF", "SHUFFLE_OFF", "1", "Catalog Track", "Public Album"],
        # Exact match single track no AM ID proxy (overlaps catalog 10:01..10:04)
        ["PLAY_END", "AUDIO", "AGGREGATE_NON_CATALOG_PLAY_TIME", "2026-01-01T10:01:00Z", "2026-01-01T10:04:00Z", "0", "180000", "200000", "0", "180000", "NOT_APPLICABLE", "RAW-DEVICE-SECRET", "iOS", "iPhone", "Music", "1.0", "ORIGINATING_DEVICE", "UNKNOWN", "false", "AUTO_UNKNOWN", "SHUFFLE_UNKNOWN", "", "", ""],
        # Exact match single track WITH AM ID
        ["PLAY_END", "AUDIO", "AGGREGATE_NON_CATALOG_PLAY_TIME", "2026-01-01T11:00:00Z", "2026-01-01T11:03:00Z", "0", "180000", "180000", "0", "180000", "NOT_APPLICABLE", "RAW-DEVICE-SECRET", "iOS", "iPhone", "Music", "1.0", "ORIGINATING_DEVICE", "UNKNOWN", "false", "AUTO_UNKNOWN", "SHUFFLE_UNKNOWN", "", "", ""],
        # Exact multi-track collision
        ["PLAY_END", "AUDIO", "AGGREGATE_NON_CATALOG_PLAY_TIME", "2026-01-01T12:00:00Z", "2026-01-01T12:02:30Z", "0", "150000", "150000", "0", "150000", "NOT_APPLICABLE", "RAW-DEVICE-SECRET", "iOS", "iPhone", "Music", "1.0", "ORIGINATING_DEVICE", "UNKNOWN", "false", "AUTO_UNKNOWN", "SHUFFLE_UNKNOWN", "", "", ""],
        # No exact lib match, exact Library Activity deleted match
        ["PLAY_END", "AUDIO", "AGGREGATE_NON_CATALOG_PLAY_TIME", "2026-01-01T13:00:00Z", "2026-01-01T13:03:42Z", "0", "222000", "222222", "0", "222000", "NOT_APPLICABLE", "RAW-DEVICE-SECRET", "iOS", "iPhone", "Music", "1.0", "ORIGINATING_DEVICE", "UNKNOWN", "false", "AUTO_UNKNOWN", "SHUFFLE_UNKNOWN", "", "", ""],
        # No exact lib match, near lib within 1000ms (200400 vs 200000)
        ["PLAY_END", "AUDIO", "AGGREGATE_NON_CATALOG_PLAY_TIME", "2026-01-01T14:00:00Z", "2026-01-01T14:03:20Z", "0", "200000", "200400", "0", "200000", "NOT_APPLICABLE", "RAW-DEVICE-SECRET", "iOS", "iPhone", "Music", "1.0", "ORIGINATING_DEVICE", "UNKNOWN", "false", "AUTO_UNKNOWN", "SHUFFLE_UNKNOWN", "", "", ""],
        # Running-sum pair + extreme >1h media duration (300000 -> 3900000 with play=3600000!)
        ["PLAY_END", "AUDIO", "AGGREGATE_NON_CATALOG_PLAY_TIME", "2026-01-01T15:00:00Z", "2026-01-01T15:05:00Z", "0", "300000", "300000", "0", "300000", "NOT_APPLICABLE", "RAW-DEVICE-SECRET", "macOS", "Mac", "Music", "1.0", "ORIGINATING_DEVICE", "UNKNOWN", "false", "AUTO_UNKNOWN", "SHUFFLE_UNKNOWN", "", "", ""],
        ["PLAY_END", "AUDIO", "AGGREGATE_NON_CATALOG_PLAY_TIME", "2026-01-01T16:00:00Z", "2026-01-01T17:10:00Z", "0", "3600000", "3900000", "0", "3600000", "NOT_APPLICABLE", "RAW-DEVICE-SECRET", "macOS", "Mac", "Music", "1.0", "ORIGINATING_DEVICE", "UNKNOWN", "false", "AUTO_UNKNOWN", "SHUFFLE_UNKNOWN", "", "", ""],
        # Repeated duration >=2 (two rows with 123456)
        ["PLAY_END", "AUDIO", "AGGREGATE_NON_CATALOG_PLAY_TIME", "2026-01-01T18:00:00Z", "2026-01-01T18:01:00Z", "0", "60000", "123456", "0", "60000", "NOT_APPLICABLE", "RAW-DEVICE-SECRET", "macOS", "Mac", "Music", "1.0", "ORIGINATING_DEVICE", "UNKNOWN", "false", "AUTO_UNKNOWN", "SHUFFLE_UNKNOWN", "", "", ""],
        ["PLAY_END", "AUDIO", "AGGREGATE_NON_CATALOG_PLAY_TIME", "2026-01-01T18:00:30Z", "2026-01-01T18:02:00Z", "0", "90000", "123456", "0", "90000", "NOT_APPLICABLE", "RAW-DEVICE-SECRET", "macOS", "Mac", "Music", "1.0", "ORIGINATING_DEVICE", "UNKNOWN", "false", "AUTO_UNKNOWN", "SHUFFLE_UNKNOWN", "", "", ""],
        # Missing media duration
        ["PLAY_END", "AUDIO", "AGGREGATE_NON_CATALOG_PLAY_TIME", "2026-01-01T19:00:00Z", "2026-01-01T19:00:30Z", "0", "30000", "", "", "", "NOT_APPLICABLE", "RAW-DEVICE-SECRET", "macOS", "Mac", "Music", "1.0", "ORIGINATING_DEVICE", "UNKNOWN", "false", "AUTO_UNKNOWN", "SHUFFLE_UNKNOWN", "", "", ""],
        # Zero play duration (must be excluded)
        ["PLAY_END", "AUDIO", "AGGREGATE_NON_CATALOG_PLAY_TIME", "2026-01-01T20:00:00Z", "2026-01-01T20:00:00Z", "0", "0", "123456", "0", "0", "NOT_APPLICABLE", "RAW-DEVICE-SECRET", "macOS", "Mac", "Music", "1.0", "ORIGINATING_DEVICE", "UNKNOWN", "false", "AUTO_UNKNOWN", "SHUFFLE_UNKNOWN", "", "", ""],
    ]
    with open(act / library.PLAY_ACTIVITY_CSV, "w", encoding="utf-8", newline="") as f:
        w = csv.writer(f)
        w.writerow(cols)
        w.writerows(rows)
    with open(act / library.DAILY_TRACKS_CSV, "w", encoding="utf-8", newline="") as f:
        f.write("Track Identifier,Date Played,Track Description\n")
    return act


class TestNonCatalogAudit(unittest.TestCase):
    def test_parse_int_allow_zero_handles_integral_and_non_finite_values(self) -> None:
        self.assertIsNone(nca._parse_int_allow_zero(None))
        self.assertIsNone(nca._parse_int_allow_zero(""))
        self.assertIsNone(nca._parse_int_allow_zero("abc"))
        self.assertIsNone(nca._parse_int_allow_zero("123.5"))
        self.assertEqual(nca._parse_int_allow_zero("0"), 0)
        self.assertEqual(nca._parse_int_allow_zero(" 42 "), 42)
        self.assertEqual(nca._parse_int_allow_zero("123.0"), 123)
        for non_finite in ("nan", "NaN", "inf", "-inf", "+inf", "Infinity", "1e309"):
            with self.subTest(raw=non_finite):
                self.assertIsNone(nca._parse_int_allow_zero(non_finite))

    def test_load_json_zip_rejects_missing_member_and_non_list_payload(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            no_json = root / "no-json.zip"
            with zipfile.ZipFile(no_json, "w") as zf:
                zf.writestr("readme.txt", "no json here")
            with self.assertRaisesRegex(ValueError, "No JSON member"):
                nca._load_json_zip(no_json)
            non_list = root / "non-list.zip"
            with zipfile.ZipFile(non_list, "w") as zf:
                zf.writestr("data.json", json.dumps({"not": "a list"}))
            with self.assertRaisesRegex(ValueError, "top-level JSON array"):
                nca._load_json_zip(non_list)
            valid = root / "valid.zip"
            with zipfile.ZipFile(valid, "w") as zf:
                zf.writestr("data.json", json.dumps([{"ok": True}]))
            self.assertEqual(nca._load_json_zip(valid), [{"ok": True}])

    def test_synthetic_end_to_end_forensics(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            act = _write_synthetic_export(Path(tmp))
            summary, _drill = nca.run_audit(act)

            tp = summary["targetPopulation"]
            self.assertEqual(tp["positiveRows"], 10)
            self.assertEqual(summary["libraryDurationReference"]["importTracksPositiveDurations"], 1)
            self.assertEqual(tp["nonPositiveExcludedByCategory"], {"zero": 1})
            self.assertTrue(summary["disjointStrata"]["conservationExact"])

            em = summary["exactMatchSplit"]
            self.assertEqual(em["exactMatchedRows"], 3)
            self.assertEqual(em["noExactMatchRows"], 7)

            strata = summary["disjointStrata"]["strata"]
            self.assertEqual(strata["exact_lib_single_no_am_id_proxy"]["events"], 1)
            self.assertEqual(strata["exact_lib_single_has_am_id"]["events"], 1)
            self.assertEqual(strata["exact_lib_multi_collision"]["events"], 1)
            self.assertEqual(strata["no_exact_la_deleted_exact"]["events"], 1)
            self.assertEqual(strata["no_exact_near_lib_1000ms"]["events"], 1)
            self.assertEqual(strata["no_exact_extreme_media_gt_1h"]["events"], 1)
            self.assertEqual(strata["no_exact_repeated_media_2to4"]["events"], 2)
            self.assertEqual(strata["no_exact_singleton_le_1h"]["events"], 1)
            self.assertEqual(strata["no_exact_media_missing_or_nonpos"]["events"], 1)

            # Running total caught 300000 + 3600000 == 3900000!
            rt = summary["noExactForensics"]["runningTotalCheck"]["globalSequence"]
            self.assertGreaterEqual(rt["exactRunningSum"], 1)

            # Timeline overlaps caught catalog overlap (exact_rows) & sibling overlap (no_exact_rows)!
            self.assertEqual(summary["noExactForensics"]["exactMatchTimelineOverlaps"]["overlapsOtherAudioEvents"], 1)
            self.assertEqual(summary["noExactForensics"]["timelineOverlaps"]["overlapsSiblingNonCatalogEvents"], 1)

            # Tolerance sweep + negative control lift
            near = summary["toleranceAndNegativeControls"]["noExactVsAllLibrary"]["1000"]
            self.assertEqual(near["observedEvents"], 1)
            self.assertEqual(near["negControlMeanEventPct"], 0.0)
            self.assertGreater(near["netLiftEventPct"], 0.0)

            # Safe stdout summary contains NO raw names or raw device IDs.
            text = nca.format_summary(summary)
            for forbidden in ("Secret Demo Track", "Private Vault", "Deleted Track", "RAW-DEVICE-SECRET"):
                self.assertNotIn(forbidden, text)


if __name__ == "__main__":
    unittest.main()
