#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/events.py (no personal data)."""

from __future__ import annotations

import contextlib
import csv
import dataclasses
import io
import json
import sys
import tempfile
import unittest
import zipfile
from datetime import datetime, timedelta, timezone
from pathlib import Path

_THIS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(_THIS_DIR))
from amstats.ingestion import events  # noqa: E402
from amstats.metrics import history  # noqa: E402
from amstats.ingestion import segments  # noqa: E402

FIELDS = [
    "Event Type",
    "Media Type",
    "Event Start Timestamp",
    "Event End Timestamp",
    "UTC Offset In Seconds",
    "Play Duration Milliseconds",
    "Media Duration In Milliseconds",
    "End Reason Type",
    "Device Identifier",
    "Device Type",
    "Transition Type",
    "User's Transition Type",
    "Item Type",
    "Container Type",
    "Shuffle Play",
    "Auto Play",
    "Song Name",
    "Album Name",
]

TRACKS = [
    {
        "Title": "Alpha",
        "Album": "First",
        "Artist": "Artist One",
        "Genre": "Rock",
    },
    {
        "Title": "Twin",
        "Album": "Same",
        "Artist": "Artist Two",
        "Genre": "Pop",
    },
    {
        "Title": "Twin",
        "Album": "Same",
        "Artist": "Artist Two",
        "Genre": "Jazz",
    },
    {
        "Title": "Clash",
        "Album": "Both",
        "Artist": "Artist Zero",
        "Genre": "Folk",
    },
    {
        "Title": "Clash",
        "Album": "Both",
        "Artist": "Artist One",
        "Genre": "Folk",
    },
]

DAILY_ROWS = [
    {"Track Description": "Daily Artist - Daily Song", "Date Played": "20250102"},
    {"Track Description": "Unsplit Description", "Date Played": "20250102"},
]


def make_row(**kwargs: str) -> dict[str, str]:
    base = {
        "Event Type": "PLAY_END",
        "Media Type": "AUDIO",
        "Event Start Timestamp": "2025-01-01T00:00:10Z",
        "Event End Timestamp": "",
        "UTC Offset In Seconds": "0",
        "Play Duration Milliseconds": "1000",
        "Media Duration In Milliseconds": "1000",
        "End Reason Type": "NATURAL_END_OF_TRACK",
        "Device Identifier": "devA",
        "Device Type": "IPHONE",
        "Transition Type": "",
        "User's Transition Type": "",
        "Item Type": "ITUNES_STORE_CONTENT",
        "Container Type": "PLAYLIST",
        "Shuffle Play": "SHUFFLE_ON",
        "Auto Play": "AUTO_OFF",
        "Song Name": "Alpha",
        "Album Name": "First",
    }
    base.update(kwargs)
    return base


def build_rows() -> list[dict[str, str]]:
    return [
        # Row 0: ignored non-PLAY_END event still consumes a source ordinal.
        make_row(**{"Event Type": "PLAY_START", "Song Name": "Alpha"}),
        make_row(),
        # Row 2: ambiguous key, artist-consistent recovery, genre conflict -> null.
        make_row(
            **{
                "Song Name": "Twin",
                "Album Name": "Same",
                "Play Duration Milliseconds": "2000",
                "Media Duration In Milliseconds": "2000",
                "Shuffle Play": "SHUFFLE_OFF",
                "Auto Play": "AUTO_ON",
                "Container Type": "ALBUM",
            }
        ),
        # Row 3: absent from library (Daily Tracks row exists but must not supply
        # a circular artist fallback), unknown flags, blank context, crossfade.
        make_row(
            **{
                "Event Start Timestamp": "2025-01-02T05:00:00Z",
                "UTC Offset In Seconds": "3600",
                "Play Duration Milliseconds": "3000",
                "Media Duration In Milliseconds": "3000",
                "Song Name": "Daily Song",
                "Album Name": "Missing",
                "Device Identifier": "devB",
                "Container Type": "",
                "Shuffle Play": "SHUFFLE_UNKNOWN",
                "Auto Play": "AUTO_UNKNOWN",
                "Transition Type": "Legacy Crossfade",
            }
        ),
        # Row 4: ambiguous conflicting artists -> null; missing device/context.
        make_row(
            **{
                "Event Start Timestamp": "2025-01-03T00:00:00Z",
                "Play Duration Milliseconds": "4000",
                "Media Duration In Milliseconds": "4000",
                "Song Name": "Clash",
                "Album Name": "Both",
                "Device Identifier": "",
                "Container Type": "UNKNOWN",
                "Shuffle Play": "",
                "Auto Play": "",
                "User's Transition Type": "Crossfade",
            }
        ),
        # Row 5: missing title/album, unsupported autoplay stays None.
        make_row(
            **{
                "Event Start Timestamp": "2025-01-04T00:00:00Z",
                "Play Duration Milliseconds": "5000",
                "Media Duration In Milliseconds": "5000",
                "Song Name": "",
                "Album Name": "",
                "Container Type": "",
                "Shuffle Play": "SHUFFLE_ON",
                "Auto Play": "AUTO_ON_CONTENT_UNSUPPORTED",
            }
        ),
        make_row(
            **{
                "Event Start Timestamp": "2025-01-05T00:00:00Z",
                "Play Duration Milliseconds": "90000000",
                "Media Duration In Milliseconds": "1000",
                "End Reason Type": "SCRUB_BEGIN",
                "Container Type": "RADIO",
                "Shuffle Play": "SHUFFLE_OFF",
                "Auto Play": "AUTO_OFF",
            }
        ),
        # Row 7-11: non-positive or invalid durations.
        make_row(**{"Play Duration Milliseconds": "0"}),
        make_row(**{"Play Duration Milliseconds": "-100"}),
        make_row(**{"Play Duration Milliseconds": "1.5"}),
        make_row(**{"Play Duration Milliseconds": ""}),
        make_row(**{"Play Duration Milliseconds": "abc"}),
        # Rows 12-14: positive durations with unusable timing are excluded.
        make_row(**{"UTC Offset In Seconds": "", "Play Duration Milliseconds": "700"}),
        make_row(**{"UTC Offset In Seconds": "bad", "Play Duration Milliseconds": "800"}),
        make_row(
            **{
                "Event Start Timestamp": "",
                "UTC Offset In Seconds": "0",
                "Play Duration Milliseconds": "900",
            }
        ),
        # Row 15: ignored non-AUDIO PLAY_END.
        make_row(**{"Media Type": "VIDEO", "Play Duration Milliseconds": "600"}),
        make_row(
            **{
                "Event Start Timestamp": "2025-01-06T00:00:00Z",
                "Play Duration Milliseconds": "1100",
                "Media Duration In Milliseconds": "1100",
                "Shuffle Play": "SHUFFLE_WEIRD",
                "Auto Play": "AUTO_WEIRD",
                "Song Name": "Alpha",
                "Album Name": "First",
            }
        ),
    ]


def write_export(root: Path, rows: list[dict[str, str]], *, daily: bool = True) -> Path:
    activity = root / "Apple Music Activity"
    activity.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(
        activity / "Apple Music Library Tracks.json.zip", "w"
    ) as archive:
        archive.writestr("tracks.json", json.dumps(TRACKS))
    with open(
        activity / "Apple Music Play Activity.csv",
        "w",
        encoding="utf-8",
        newline="",
    ) as handle:
        writer = csv.DictWriter(handle, fieldnames=FIELDS)
        writer.writeheader()
        writer.writerows(rows)
    if daily:
        with open(activity / "Apple Music - Play History Daily Tracks.csv", "w", encoding="utf-8", newline="") as handle:
            writer = csv.DictWriter(handle, fieldnames=["Track Description", "Date Played"])
            writer.writeheader()
            writer.writerows(DAILY_ROWS)
    return root


def start_ms(iso: str) -> int:
    status, parsed = history.parse_utc_timestamp(iso)
    assert status == "ok" and parsed is not None
    return segments.utc_datetime_to_ms(parsed)


class EventInterfaceTest(unittest.TestCase):
    def test_field_order_and_frozen(self) -> None:
        names = [field.name for field in dataclasses.fields(events.Event)]
        self.assertEqual(
            names,
            [
                "row",
                "start_ms",
                "duration_ms",
                "offset_s",
                "device",
                "track",
                "context",
                "end_reason",
                "genre",
                "artist",
                "shuffle",
                "autoplay",
                "crossfade",
                "item_type",
            ],
        )
        event = events.Event(
            row=0,
            start_ms=1,
            duration_ms=2,
            offset_s=3,
            device=None,
            track=None,
            context=None,
            end_reason="OTHER",
            genre=None,
            artist=None,
            shuffle=None,
            autoplay=None,
            crossfade=False,
        )
        self.assertIsNone(event.item_type)
        with_item = dataclasses.replace(event, item_type="ITUNES_STORE_CONTENT")
        self.assertEqual(with_item.item_type, "ITUNES_STORE_CONTENT")
        with self.assertRaises(dataclasses.FrozenInstanceError):
            event.row = 5  # type: ignore[misc]

    def test_conservative_keys_and_flags(self) -> None:
        self.assertIsNone(events.device_key(""))
        self.assertIsNone(events.device_key("   "))
        self.assertIsNone(events.device_key(None))
        key = events.device_key(" devA ")
        self.assertEqual(key, events.device_key("devA"))
        self.assertNotEqual(key, events.device_key("devB"))
        self.assertNotIn("devA", key or "")

        self.assertIsNone(events.track_key("", "Album"))
        self.assertIsNone(events.track_key("Song", "  "))
        t1 = events.track_key(" Song  Name ", "The Album")
        t2 = events.track_key("song name", "the album")
        self.assertEqual(t1, t2)
        self.assertNotEqual(t1, events.track_key("song name", "other album"))
        self.assertNotIn("song", (t1 or "").lower())

        self.assertTrue(events.parse_flag("SHUFFLE_ON", "SHUFFLE_ON", "SHUFFLE_OFF"))
        self.assertFalse(events.parse_flag("SHUFFLE_OFF", "SHUFFLE_ON", "SHUFFLE_OFF"))
        for raw in ("SHUFFLE_UNKNOWN", "", None, "SHUFFLE_WEIRD"):
            self.assertIsNone(events.parse_flag(raw, "SHUFFLE_ON", "SHUFFLE_OFF"))
        self.assertTrue(events.parse_flag("AUTO_ON", "AUTO_ON", "AUTO_OFF"))
        self.assertFalse(events.parse_flag("AUTO_OFF", "AUTO_ON", "AUTO_OFF"))
        for raw in ("AUTO_UNKNOWN", "AUTO_ON_CONTENT_UNSUPPORTED", "", "X"):
            self.assertIsNone(events.parse_flag(raw, "AUTO_ON", "AUTO_OFF"))

    def test_cli_defaults(self) -> None:
        self.assertEqual(events.DEFAULT_INPUT, "temp")
        self.assertEqual(events.DEFAULT_OUTPUT, "analysis/local/events.md")


class SyntheticExportTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = write_export(Path(self.tmp.name), build_rows())
        self.events, self.report = events.load_events_with_report(self.root)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_events_sorted_and_fields(self) -> None:
        self.assertEqual(len(self.events), 7)
        self.assertEqual(
            [(e.start_ms, e.row) for e in self.events],
            sorted((e.start_ms, e.row) for e in self.events),
        )
        self.assertEqual([e.row for e in self.events], [1, 2, 3, 4, 5, 6, 16])
        first = self.events[0]
        self.assertEqual(first.start_ms, start_ms("2025-01-01T00:00:10Z"))
        self.assertEqual(first.end_reason, "NATURAL_END_OF_TRACK")
        self.assertEqual(first.context, "PLAYLIST")
        self.assertEqual(first.artist, "Artist One")
        self.assertEqual(first.genre, "Rock")
        self.assertIs(first.shuffle, True)
        self.assertIs(first.autoplay, False)
        self.assertIs(first.crossfade, False)
        self.assertEqual(first.item_type, "ITUNES_STORE_CONTENT")
        self.assertEqual(first.device, events.device_key("devA"))
        self.assertEqual(first.track, events.track_key("Alpha", "First"))

    def test_attribution_and_unknowns(self) -> None:
        by_row = {e.row: e for e in self.events}
        twin = by_row[2]
        self.assertEqual(twin.artist, "Artist Two")
        self.assertIsNone(twin.genre)
        daily = by_row[3]
        self.assertIsNone(daily.artist)
        self.assertIsNone(daily.genre)
        self.assertIsNone(daily.context)
        self.assertIsNone(daily.shuffle)
        self.assertIsNone(daily.autoplay)
        self.assertTrue(daily.crossfade)
        clash = by_row[4]
        self.assertIsNone(clash.artist)
        self.assertIsNone(clash.genre)
        self.assertIsNone(clash.device)
        self.assertEqual(clash.context, "UNKNOWN")
        self.assertIsNone(clash.shuffle)
        self.assertIsNone(clash.autoplay)
        self.assertTrue(clash.crossfade)
        missing = by_row[5]
        self.assertIsNone(missing.artist)
        self.assertIsNone(missing.genre)
        self.assertIsNone(missing.track)
        self.assertIsNone(missing.context)
        self.assertIs(missing.shuffle, True)
        self.assertIsNone(missing.autoplay)
        huge = by_row[6]
        self.assertEqual(huge.duration_ms, 90_000_000)
        self.assertEqual(huge.end_reason, "SCRUB_BEGIN")
        self.assertEqual(huge.context, "RADIO")

        last = self.events[-1]
        self.assertEqual(last.row, 16)
        self.assertIsNone(last.shuffle)
        self.assertIsNone(last.autoplay)
        self.assertAlmostEqual(last.start_ms, start_ms("2025-01-06T00:00:00Z"))

        # Opaque keys: no raw identifiers or titles in repr.
        rendered = repr(self.events)
        for raw in ("devA", "devB", "Alpha", "Daily Song", "Twin"):
            self.assertNotIn(raw, rendered)

    def test_report_audits(self) -> None:
        inp = self.report["input"]
        cov = self.report["coverage"]
        attr = self.report["attribution"]
        anom = self.report["anomalies"]
        rec = self.report["reconciliation"]

        self.assertEqual(inp["rows_scanned"], 17)
        self.assertEqual(inp["audio_play_end_rows"], 15)
        self.assertEqual(inp["non_audio_play_end_rows"], 1)
        self.assertEqual(inp["other_rows"], 1)
        self.assertEqual(inp["positive_rows"], 10)
        self.assertEqual(inp["positive_sum_ms"], 90_018_500)
        self.assertEqual(inp["duration_buckets"]["positive_integer"], 10)
        self.assertEqual(inp["duration_buckets"]["zero"], 1)
        self.assertEqual(inp["duration_buckets"]["negative"], 1)
        self.assertEqual(inp["duration_buckets"]["non_integer"], 1)
        self.assertEqual(inp["duration_buckets"]["missing"], 1)
        self.assertEqual(inp["duration_buckets"]["non_numeric"], 1)
        self.assertEqual(inp["negative_sum_ms"], -100)
        self.assertEqual(inp["excluded_time_rows"], 3)
        self.assertEqual(inp["excluded_time_ms"], 2400)
        self.assertEqual(
            inp["excluded_time_by_reason"],
            {"invalid_offset": 1, "missing_offset": 1, "missing_timestamp": 1},
        )

        self.assertEqual(cov["segments"], 7)
        self.assertEqual(cov["recorded_ms"], 90_016_100)
        self.assertEqual(cov["distinct_devices"], 2)
        self.assertEqual(cov["missing_device"], {"events": 1, "ms": 4000})
        self.assertEqual(cov["distinct_tracks"], 4)
        self.assertEqual(cov["missing_track"], {"events": 1, "ms": 5000})
        self.assertEqual(cov["missing_context"], {"events": 2, "ms": 8000})
        self.assertEqual(
            cov["item_type_counts"],
            {"ITUNES_STORE_CONTENT": {"events": 7, "ms": 90_016_100}},
        )
        self.assertEqual(cov["missing_item_type"], {"events": 0, "ms": 0})
        self.assertEqual(cov["first_utc_date"], "2025-01-01")
        self.assertEqual(cov["last_utc_date"], "2025-01-06")

        self.assertEqual(
            attr["enriched_unknown_artist"], {"events": 3, "ms": 12_000}
        )
        self.assertEqual(
            attr["enriched_unknown_genre"], {"events": 4, "ms": 14_000}
        )
        self.assertEqual(
            attr["daily_tracks"],
            {"used": False, "reason": "circular_daily_tracks_artist_fallback_removed"},
        )
        self.assertNotIn("daily_tracks_utc_date_title", attr["artist_provenance"])
        self.assertEqual(attr["artist_provenance"]["library_artist_consistent"]["events"], 1)
        self.assertEqual(attr["artist_provenance"]["library_exact"]["events"], 3)

        flags = self.report["flags"]
        self.assertEqual(
            flags["shuffle_categories"],
            {"on": 2, "off": 2, "unknown": 1, "missing": 1, "other": 1},
        )
        self.assertEqual(
            flags["autoplay_categories"],
            {"on": 1, "off": 2, "unknown": 1, "missing": 1, "other": 2},
        )
        combos = flags["mode_combinations"]
        self.assertEqual(combos[(True, False)], {
            "events": 1,
            "ms": 1000,
            "missing_genre_events": 0,
            "missing_genre_ms": 0,
        })
        self.assertEqual(combos[(False, True)]["missing_genre_ms"], 2000)
        self.assertEqual(combos[(None, None)]["events"], 3)
        self.assertEqual(combos[(None, None)]["missing_genre_ms"], 7000)

        self.assertEqual(anom["over_24h"], {"events": 1, "ms": 90_000_000})
        self.assertEqual(anom["over_7d"], {"events": 0, "ms": 0})
        self.assertEqual(anom["over_media_duration"]["events"], 1)
        self.assertEqual(anom["over_media_duration"]["excess_ms"], 89_999_000)
        self.assertEqual(anom["scrub_begin"], {"events": 1, "ms": 90_000_000})
        self.assertEqual(anom["crossfade_marked"], {"events": 2, "ms": 7000})
        self.assertEqual(anom["intervals"]["overlap_ms"], 2100)
        self.assertGreater(anom["intervals"]["gap_count"], 0)

        cons = rec["duration_conservation"]
        self.assertEqual(cons["delta_ms"], 0)
        self.assertEqual(cons["positive_sum_ms"], 90_018_500)
        self.assertEqual(cons["included_sum_ms"], 90_016_100)
        self.assertEqual(cons["excluded_time_ms"], 2400)
        self.assertEqual(rec["segments"]["actual"], 7)
        self.assertEqual(rec["segments"]["delta"], 7 - events.EXPECTED_SEGMENTS)
        self.assertEqual(rec["recorded_ms"]["actual"], 90_016_100)
        self.assertEqual(rec["enriched_artist_null_ms"]["actual"], 12000)

    def test_load_events_returns_list_only(self) -> None:
        loaded = events.load_events(self.root)
        self.assertIsInstance(loaded, list)
        self.assertEqual(loaded, self.events)

    def test_daily_tracks_does_not_supply_circular_artist_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = write_export(Path(directory), build_rows(), daily=True)
            loaded, report = events.load_events_with_report(root)
        daily_event = next(e for e in loaded if e.row == 3)
        self.assertIsNone(daily_event.artist)
        self.assertIsNone(daily_event.genre)
        self.assertFalse(report["attribution"]["daily_tracks"]["used"])

    def test_daily_tracks_missing_degrades(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = write_export(Path(directory), build_rows(), daily=False)
            loaded, report = events.load_events_with_report(root)
        daily_event = next(e for e in loaded if e.row == 3)
        self.assertIsNone(daily_event.artist)
        self.assertFalse(report["attribution"]["daily_tracks"]["used"])
        self.assertEqual(loaded, self.events)

    def test_markdown_and_cli_aggregate_only(self) -> None:
        markdown = events.render_markdown(self.report)
        for forbidden in (
            "devA",
            "devB",
            "Alpha",
            "Artist One",
            "Artist Two",
            "Daily Artist",
            "Daily Song",
            "Twin",
            "Clash",
            "dev_",
            "trk_",
        ):
            self.assertNotIn(forbidden, markdown)
        for heading in (
            "Reconciliation",
            "Coverage",
            "Missing genre",
            "Flag value audit and mode combinations",
            "Anomalies",
        ):
            self.assertIn(heading, markdown)
        self.assertIn("Daily Tracks fallback: disabled", markdown)

        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "private" / "events.md"
            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                code = events.main(["--input", str(self.root), "--output", str(out)])
            self.assertEqual(code, 0)
            self.assertTrue(out.is_file())
            printed = stdout.getvalue()
            self.assertIn("events: segments=7 recorded_ms=90016100", printed)
            self.assertIn("missing_genre_events=4", printed)
            self.assertNotIn("devA", printed)
            self.assertNotIn("Alpha", printed)
            self.assertNotIn("Artist One", printed)
            self.assertNotIn("Daily Song", printed)
            self.assertEqual(out.read_text(encoding="utf-8"), markdown)

    def test_item_type_preserves_structural_and_handles_missing_cells(self) -> None:
        structural = "AGGREGATE_NON_CATALOG_PLAY_TIME"
        rows = [
            make_row(),
            make_row(**{"Item Type": structural, "Play Duration Milliseconds": "2000"}),
            make_row(**{"Item Type": "", "Play Duration Milliseconds": "3000"}),
            make_row(**{"Item Type": "STREAM", "Play Duration Milliseconds": "4000"}),
            make_row(**{"Item Type": "   ", "Play Duration Milliseconds": "5000"}),
        ]
        with tempfile.TemporaryDirectory() as directory:
            root = write_export(Path(directory), rows)
            loaded, report = events.load_events_with_report(root)
        by_row = {event.row: event for event in loaded}
        self.assertEqual(by_row[0].item_type, "ITUNES_STORE_CONTENT")
        self.assertEqual(by_row[1].item_type, structural)
        self.assertIsNone(by_row[2].item_type)
        self.assertEqual(by_row[3].item_type, "STREAM")
        self.assertIsNone(by_row[4].item_type)
        cov = report["coverage"]
        self.assertEqual(
            cov["item_type_counts"],
            {
                "ITUNES_STORE_CONTENT": {"events": 1, "ms": 1000},
                "STREAM": {"events": 1, "ms": 4000},
                structural: {"events": 1, "ms": 2000},
            },
        )
        self.assertEqual(cov["missing_item_type"], {"events": 2, "ms": 8000})

    def test_missing_item_type_column_is_explicit_none_not_error(self) -> None:
        fields = [name for name in FIELDS if name != "Item Type"]
        rows = [make_row(), make_row(**{"Event Start Timestamp": "2025-01-02T00:00:00Z"})]
        with tempfile.TemporaryDirectory() as directory:
            root = write_export(Path(directory), rows)
            csv_path = root / "Apple Music Activity" / "Apple Music Play Activity.csv"
            with open(csv_path, "w", encoding="utf-8", newline="") as handle:
                writer = csv.DictWriter(handle, fieldnames=fields, extrasaction="ignore")
                writer.writeheader()
                writer.writerows(rows)
            loaded, report = events.load_events_with_report(root)
        self.assertEqual(len(loaded), 2)
        self.assertTrue(all(event.item_type is None for event in loaded))
        self.assertEqual(
            report["coverage"]["missing_item_type"],
            {"events": 2, "ms": 2000},
        )
        self.assertEqual(report["coverage"]["item_type_counts"], {})
        markdown = events.render_markdown(report)
        self.assertIn("Missing/blank Item Type", markdown)
        self.assertIn("Item Type categories", markdown)

    def test_offset_is_stored_fixed_and_daily_lookup_uses_utc_date(self) -> None:
        # 23:30 UTC on Jan 1 is Jan 2 local at +02:00. Daily Tracks is never
        # used as an artist fallback, so both valid rows stay unattributed.
        # Out-of-range offsets (beyond +/-14 h) are excluded separately.
        rows = [
            make_row(
                **{
                    "Event Start Timestamp": "2025-01-01T23:30:00Z",
                    "UTC Offset In Seconds": "7200",
                    "Play Duration Milliseconds": "1000",
                    "Song Name": "Daily Song",
                    "Album Name": "Missing",
                }
            ),
            make_row(
                **{
                    "Event Start Timestamp": "2025-01-01T23:30:00Z",
                    "UTC Offset In Seconds": "50401",
                    "Play Duration Milliseconds": "500",
                }
            ),
            make_row(
                **{
                    "Event Start Timestamp": "2025-01-01T23:30:00Z",
                    "UTC Offset In Seconds": "-50400",
                    "Play Duration Milliseconds": "500",
                }
            ),
        ]
        with tempfile.TemporaryDirectory() as directory:
            root = write_export(Path(directory), rows)
            loaded, report = events.load_events_with_report(root)
        self.assertEqual(len(loaded), 2)
        by_offset = {event.offset_s: event for event in loaded}
        self.assertIsNone(by_offset[7200].artist)
        self.assertIsNone(by_offset[7200].genre)
        self.assertEqual(by_offset[7200].start_ms, start_ms("2025-01-01T23:30:00Z"))
        self.assertEqual(by_offset[-50400].offset_s, -50400)
        self.assertEqual(by_offset[-50400].start_ms, start_ms("2025-01-01T23:30:00Z"))
        self.assertEqual(report["coverage"]["distinct_local_dates"], 2)
        self.assertEqual(
            report["input"]["excluded_time_by_reason"],
            {"out_of_range_offset": 1},
        )
        self.assertEqual(report["input"]["excluded_time_ms"], 500)
        self.assertEqual(report["reconciliation"]["duration_conservation"]["delta_ms"], 0)

    def test_coverage_gap_boundaries(self) -> None:
        day = 86_400_000
        base = datetime(2025, 1, 1, tzinfo=timezone.utc)

        def iso(ms: int) -> str:
            return (base + timedelta(milliseconds=ms)).strftime("%Y-%m-%dT%H:%M:%SZ")

        # Touching intervals do not create a gap. Gaps strictly >24 h and >7 d
        # are counted; gaps at exactly 24 h and 7 d are not.
        starts = [0, 1_000]
        starts.append(starts[-1] + 1_000 + day)
        starts.append(starts[-1] + 1_000 + day + 1_000)
        starts.append(starts[-1] + 1_000 + 7 * day)
        starts.append(starts[-1] + 1_000 + 7 * day + 1_000)
        rows = [
            make_row(
                **{
                    "Event Start Timestamp": iso(start),
                    "Play Duration Milliseconds": "1000",
                }
            )
            for start in starts
        ]
        with tempfile.TemporaryDirectory() as directory:
            root = write_export(Path(directory), rows)
            loaded, report = events.load_events_with_report(root)
        self.assertEqual(len(loaded), 6)
        intervals = report["anomalies"]["intervals"]
        self.assertEqual(intervals["gap_count"], 4)
        self.assertEqual(intervals["gaps_over_24h"], 3)
        self.assertEqual(intervals["gaps_over_7d"], 1)
        self.assertEqual(intervals["gaps_over_30d"], 0)
        self.assertEqual(intervals["gap_max_ms"], 7 * day + 1_000)
        self.assertEqual(intervals["overlap_ms"], 0)

    def test_cross_device_overlap_and_over_7d_duration_anomalies(self) -> None:
        week = 7 * 86_400_000
        rows = [
            make_row(**{"Device Identifier": "devA"}),
            make_row(**{"Device Identifier": "devB"}),
            make_row(
                **{
                    "Event Start Timestamp": "2025-01-02T00:00:00Z",
                    "Play Duration Milliseconds": str(week + 1),
                    "Media Duration In Milliseconds": str(week + 1),
                }
            ),
        ]
        with tempfile.TemporaryDirectory() as directory:
            root = write_export(Path(directory), rows)
            _loaded, report = events.load_events_with_report(root)
        anom = report["anomalies"]
        self.assertEqual(anom["intervals"]["overlap_ms"], 1000)
        self.assertEqual(anom["per_device_union_ms"], week + 1 + 2_000)
        self.assertEqual(anom["cross_device_overlap_ms"], 1000)
        self.assertEqual(anom["over_7d"], {"events": 1, "ms": week + 1})
        self.assertEqual(anom["over_24h"], {"events": 1, "ms": week + 1})

    def test_bad_input_fails_safely(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = write_export(Path(directory), build_rows())
            csv_path = root / "Apple Music Activity" / "Apple Music Play Activity.csv"
            csv_path.write_text("Event Type,Media Type\nPLAY_END,AUDIO\n", encoding="utf-8")
            stderr = io.StringIO()
            with contextlib.redirect_stderr(stderr):
                code = events.main(
                    ["--input", str(root), "--output", str(Path(directory) / "x.md")]
                )
        self.assertEqual(code, 2)
        self.assertNotIn("devA", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
