#!/usr/bin/env python3
"""Unit tests for analysis/dashboard.py using synthetic fixtures only."""

from __future__ import annotations

import contextlib
import csv
import io
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.reports import dashboard  # noqa: E402
from amstats.ingestion import library  # noqa: E402

HEADER = [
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


def make_row(
    *,
    event: str = "PLAY_END",
    media: str = "AUDIO",
    start: str = "2024-01-01T12:00:00Z",
    offset: str = "0",
    duration: str = "1000",
    media_duration: str = "",
    song: str = "Alpha Song",
    album: str = "Album One",
    item_type: str = "",
) -> dict[str, str]:
    return {
        "Event Type": event,
        "Media Type": media,
        "Event Start Timestamp": start,
        "UTC Offset In Seconds": offset,
        "Play Duration Milliseconds": duration,
        "Media Duration In Milliseconds": media_duration,
        "Song Name": song,
        "Album Name": album,
        "Item Type": item_type,
    }


def write_json_zip(path: Path, payload: object) -> None:
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.writestr(path.name[: -len(".zip")], json.dumps(payload))


def write_rows(path: Path, rows: list[dict[str, str]]) -> None:
    with open(path, "w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=HEADER)
        writer.writeheader()
        writer.writerows(rows)


def build_fixture(root: Path) -> tuple[Path, list[dict[str, str]]]:
    activity_dir = root / "synthetic export" / "Apple Music Activity"
    activity_dir.mkdir(parents=True)

    tracks = [
        {
            "Title": "Alpha Song",
            "Album": "Album One",
            "Artist": "Artist A",
            "Genre": "Rock",
            "Playlist Only Track": True,
            "Track Play Count": 0,
        },
        {
            "Title": " alpha   song ",
            "Album": "album one",
            "Artist": "artist a",
            "Genre": "rock",
            "Playlist Only Track": True,
            "Track Play Count": 0,
        },
        {
            "Title": "Twin",
            "Album": "Shared",
            "Artist": "Artist X",
            "Genre": "Pop",
            "Playlist Only Track": False,
            "Track Play Count": 0,
        },
        {
            "Title": "Twin",
            "Album": "Shared",
            "Artist": "Artist Y",
            "Genre": "Jazz",
            "Playlist Only Track": False,
            "Track Play Count": 0,
        },
        {
            "Title": "No Artist",
            "Album": "Mystery",
            "Artist": "",
            "Genre": None,
            "Playlist Only Track": False,
            "Track Play Count": 0,
        },
        {
            "Title": "No Genre",
            "Album": "Mystery2",
            "Artist": "Artist G",
            "Genre": "",
            "Playlist Only Track": False,
            "Track Play Count": 0,
        },
        {
            "Title": "Playlist Free",
            "Album": "Album Free",
            "Artist": "Artist Free",
            "Genre": "Soul",
            "Playlist Only Track": False,
            "Track Play Count": 0,
        },
    ]

    write_json_zip(activity_dir / library.TRACKS_ZIP, tracks)
    # Empty playlists: attribution must not depend on playlist membership.
    write_json_zip(activity_dir / library.PLAYLISTS_ZIP, [])
    (activity_dir / library.DAILY_TRACKS_CSV).write_text("", encoding="utf-8")

    rows = [
        # Unique match across a negative offset crossing into the prior day.
        make_row(
            start="2024-01-01T02:00:00.000Z",
            offset="-14400",
            duration="60000",
            song="alpha song",
            album="album one",
        ),
        make_row(
            start="2024-01-01T03:00:00Z",
            offset="-14400",
            duration=" 42000 ",
            song="  Alpha   Song ",
            album="ALBUM ONE",
        ),
        # Unique match across a positive offset crossing into the next day;
        # both metadata fields are missing so the row keeps null attribution.
        make_row(
            start="2023-12-31T23:30:00Z",
            offset="28800",
            duration="30000",
            song="No Artist",
            album="Mystery",
        ),
        # Unique match with artist present and genre missing.
        make_row(
            start="2024-01-01T12:00:00Z",
            offset="0",
            duration="20000",
            song="No Genre",
            album="Mystery2",
        ),
        # Ambiguous normalized title + album: never guessed.
        make_row(
            start="2024-01-01T13:00:00Z",
            offset="0",
            duration="15000",
            song="Twin",
            album="Shared",
        ),
        # Unmatched listening: retained under null artist/genre.
        make_row(
            start="2024-01-01T14:00:00Z",
            offset="0",
            duration="11000",
            song="Unknown Song",
            album="Unknown Album",
        ),
        make_row(
            start="2024-01-01T15:00:00Z",
            offset="0",
            duration="9000",
            song="",
            album="",
        ),
        # Positive durations with unusable local time are excluded and counted.
        make_row(start="", offset="0", duration="1000"),
        make_row(start="2024-02-01T12:00:00Z", offset="abc", duration="2000"),
        make_row(start="2030-01-01T00:00:00Z", offset="50401", duration="3000"),
        make_row(start="2024-03-01T00:00:00", offset="0", duration="4000"),
        make_row(start="2024-03-02T00:00:00Z", offset="", duration="5000"),
        # Excluded duration categories; their future dates must not set endDate.
        make_row(start="2031-01-01T00:00:00Z", duration="0"),
        make_row(start="2031-01-01T00:00:00Z", duration="-500"),
        make_row(start="2031-01-01T00:00:00Z", duration="12.5"),
        make_row(start="2031-01-01T00:00:00Z", duration="abc"),
        make_row(start="2031-01-01T00:00:00Z", duration="NaN"),
        make_row(start="2031-01-01T00:00:00Z", duration=""),
        # Included duration anomalies: over 24h / over 7d / over media duration.
        make_row(
            start="2024-01-02T12:00:00Z",
            duration="86400001",
            media_duration="1000",
        ),
        make_row(
            start="2024-01-02T13:00:00Z",
            duration="604800001",
            media_duration="1000",
            song="Week Long",
            album="Unknown Album",
        ),
        # Non-AUDIO and non-PLAY_END rows are outside the handoff baseline.
        make_row(
            start="2032-01-01T00:00:00Z",
            media="VIDEO",
            duration="999999",
        ),
        make_row(
            start="2032-01-02T00:00:00Z",
            event="PLAY_START",
            duration="999999",
        ),
        # Matched track absent from every playlist and with zero play count.
        make_row(
            start="2024-01-01T16:00:00Z",
            duration="7000",
            song="Playlist Free",
            album="Album Free",
        ),
    ]
    write_rows(activity_dir / library.PLAY_ACTIVITY_CSV, rows)
    return root / "synthetic export", rows


EXPECTED_ROWS = [
    {
        "date": "2023-12-31",
        "artist": "Artist A",
        "genre": "Rock",
        "milliseconds": 102000,
    },
    {
        "date": "2024-01-01",
        "artist": "Artist Free",
        "genre": "Soul",
        "milliseconds": 7000,
    },
    {
        "date": "2024-01-01",
        "artist": "Artist G",
        "genre": None,
        "milliseconds": 20000,
    },
    {
        "date": "2024-01-01",
        "artist": None,
        "genre": None,
        "milliseconds": 65000,
    },
    {
        "date": "2024-01-02",
        "artist": "Artist A",
        "genre": "Rock",
        "milliseconds": 86400001,
    },
    {
        "date": "2024-01-02",
        "artist": None,
        "genre": None,
        "milliseconds": 604800001,
    },
]


class DashboardFixtureTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp_path = Path(self._tmp.name)
        self.export_root, self.activity_rows = build_fixture(self.tmp_path)

    def tearDown(self) -> None:
        self._tmp.cleanup()


class LocalTimeTests(DashboardFixtureTest):
    def test_offsets_and_validation(self) -> None:
        local, status = dashboard.parse_local_event_start(
            "2024-01-01T02:00:00.000Z", "-14400"
        )
        self.assertEqual(status, "ok")
        self.assertEqual(local, library.dt.datetime(2023, 12, 31, 22, 0, 0))

        local, status = dashboard.parse_local_event_start(
            "2023-12-31T23:30:00Z", "28800"
        )
        self.assertEqual(status, "ok")
        self.assertEqual(local, library.dt.datetime(2024, 1, 1, 7, 30, 0))

        local, status = dashboard.parse_local_event_start(
            "2024-01-01T00:00:00-05:00", "-18000"
        )
        self.assertEqual(status, "ok")
        self.assertEqual(local, library.dt.datetime(2024, 1, 1, 0, 0, 0))

        cases = [
            ("", "0", "missing_timestamp"),
            ("2024-01-01T00:00:00", "0", "invalid_timestamp"),
            ("not-a-dateZ", "0", "invalid_timestamp"),
            ("2024-01-01T00:00:00Z", "", "missing_offset"),
            ("2024-01-01T00:00:00Z", "1.5", "invalid_offset"),
            ("2024-01-01T00:00:00Z", "abc", "invalid_offset"),
            ("2024-01-01T00:00:00Z", "50401", "out_of_range_offset"),
            ("2024-01-01T00:00:00Z", "-50401", "out_of_range_offset"),
        ]
        for timestamp, offset, expected in cases:
            with self.subTest(timestamp=timestamp, offset=offset):
                local, status = dashboard.parse_local_event_start(timestamp, offset)
                self.assertIsNone(local)
                self.assertEqual(status, expected)

        for edge in ("50400", "-50400"):
            with self.subTest(edge=edge):
                local, status = dashboard.parse_local_event_start(
                    "2024-01-01T00:00:00Z", edge
                )
                self.assertIsNotNone(local)
                self.assertEqual(status, "ok")


class HandoffTests(DashboardFixtureTest):
    def test_payload_rows_and_excluded_local_time_reconciliation(self) -> None:
        payload, report = dashboard.analyze_export(self.export_root)
        self.assertEqual(set(payload), {"schemaVersion", "endDate", "rows"})
        self.assertEqual(payload["schemaVersion"], 1)
        self.assertIs(type(payload["schemaVersion"]), int)
        self.assertEqual(payload["endDate"], "2024-01-02")
        self.assertEqual(payload["rows"], EXPECTED_ROWS)

        for row in payload["rows"]:
            self.assertEqual(set(row), {"date", "artist", "genre", "milliseconds"})
            self.assertIs(type(row["milliseconds"]), int)
            self.assertGreater(row["milliseconds"], 0)
            self.assertRegex(row["date"], r"^\d{4}-\d{2}-\d{2}$")
            self.assertTrue(row["artist"] is None or isinstance(row["artist"], str))
            self.assertTrue(row["genre"] is None or isinstance(row["genre"], str))
        self.assertEqual(report["endDate"], "2024-01-02")
        self.assertEqual(report["groupedRows"], 6)
        self.assertEqual(report["distinctDates"], 3)
        self.assertEqual(sum(row["milliseconds"] for row in payload["rows"]), 691394002)
        self.assertEqual(report["includedRows"], 10)
        self.assertEqual(report["includedMs"], 691394002)
        self.assertEqual(report["positiveDurationRows"], 15)
        self.assertEqual(report["positiveDurationMs"], 691409002)
        self.assertEqual(report["audioPlayEndRows"], 21)
        self.assertEqual(report["nonAudioPlayEndRows"], 1)
        self.assertEqual(report["otherRows"], 1)
        self.assertEqual(report["rowsScanned"], len(self.activity_rows))

        self.assertEqual(report["excludedDurationRows"], 6)
        self.assertEqual(
            report["excludedDurationByCategory"],
            {
                "zero": 1,
                "negative": 1,
                "non_integer": 1,
                "non_numeric": 1,
                "non_finite": 1,
                "blank": 1,
            },
        )
        self.assertEqual(report["excludedNegativeDurationMs"], -500)
        self.assertEqual(report["excludedLocalTimeRows"], 5)
        self.assertEqual(report["excludedLocalTimeMs"], 15000)
        self.assertEqual(
            report["excludedLocalTimeByReason"],
            {
                "missing_timestamp": 1,
                "invalid_timestamp": 1,
                "missing_offset": 1,
                "invalid_offset": 1,
                "out_of_range_offset": 1,
            },
        )

    def test_attribution_audits_and_duration_anomalies(self) -> None:
        _payload, report = dashboard.analyze_export(self.export_root)
        self.assertEqual(
            report["matchOutcomes"],
            {
                "unique": {"events": 11, "ms": 86574001},
                "ambiguous": {"events": 1, "ms": 15000},
                "unmatched": {"events": 3, "ms": 604820001},
            },
        )
        self.assertEqual(
            report["unmatchedReasons"],
            {
                "missing_title_or_album": {"events": 1, "ms": 9000},
                "not_in_library": {"events": 2, "ms": 604811001},
            },
        )
        self.assertEqual(
            report["unknownAttribution"],
            {
                "unknownArtistEvents": 5,
                "unknownArtistMs": 604865001,
                "unknownGenreEvents": 6,
                "unknownGenreMs": 604885001,
            },
        )
        self.assertEqual(
            report["durationAnomalies"],
            {
                "over24hEvents": 2,
                "over24hMs": 691200002,
                "over7dEvents": 1,
                "over7dMs": 604800001,
                "overMediaDurationEvents": 2,
                "overMediaDurationExcessMs": 691198002,
                "mediaDurationComparedEvents": 2,
            },
        )

    def test_missing_required_column_and_empty_export_are_safe(self) -> None:
        csv_path = self.tmp_path / "bad.csv"
        with open(csv_path, "w", encoding="utf-8", newline="") as handle:
            writer = csv.writer(handle)
            writer.writerow(["Event Type", "Media Type"])
            writer.writerow(["PLAY_END", "AUDIO"])
        with self.assertRaises(dashboard.DashboardError) as ctx:
            dashboard.stream_play_activity(csv_path, library.build_track_index([]))
        self.assertIn("Missing required CSV column", str(ctx.exception))
        self.assertNotIn("Alpha", str(ctx.exception))

        empty_root = self.tmp_path / "empty export"
        activity_dir = empty_root / "Apple Music Activity"
        activity_dir.mkdir(parents=True)
        write_json_zip(activity_dir / library.TRACKS_ZIP, [])
        write_json_zip(activity_dir / library.PLAYLISTS_ZIP, [])
        (activity_dir / library.DAILY_TRACKS_CSV).write_text("", encoding="utf-8")
        write_rows(activity_dir / library.PLAY_ACTIVITY_CSV, [])
        with self.assertRaises(dashboard.DashboardError):
            dashboard.analyze_export(empty_root)

    def test_cli_writes_utf8_json_with_safe_aggregate_only_summary(self) -> None:
        output = self.tmp_path / "nested" / "dashboard.json"
        stdout = io.StringIO()
        stderr = io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = dashboard.main(
                ["--input", str(self.export_root), "--output", str(output)]
            )
        self.assertEqual(code, 0)
        self.assertEqual(stderr.getvalue(), "")
        raw = output.read_bytes().decode("utf-8")
        payload = json.loads(raw)
        self.assertEqual(payload["schemaVersion"], 1)
        self.assertEqual(payload["endDate"], "2024-01-02")
        self.assertEqual(payload["rows"], EXPECTED_ROWS)

        summary = stdout.getvalue()
        self.assertIn("Excluded duration rows: 6", summary)
        self.assertIn("Excluded local-time rows: 5", summary)
        self.assertIn("over_24h=2", summary)
        self.assertIn("ambiguous=1", summary)
        self.assertIn("unknown_artist=5", summary)
        for sensitive in (
            "Alpha Song",
            "alpha song",
            "Artist A",
            "Artist Free",
            "Unknown Album",
            "Twin",
            "Mystery",
        ):
            self.assertNotIn(sensitive, summary)
            self.assertNotIn(sensitive, stderr.getvalue())

    def test_cli_missing_input_fails_safely(self) -> None:
        stdout = io.StringIO()
        stderr = io.StringIO()
        missing = self.tmp_path / "does-not-exist"
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = dashboard.main(
                ["--input", str(missing), "--output", str(self.tmp_path / "out.json")]
            )
        self.assertEqual(code, 1)
        self.assertEqual(stdout.getvalue(), "")
        self.assertIn("Dashboard build failed", stderr.getvalue())
        self.assertNotIn(str(missing), stderr.getvalue())


class ArtistRecoveryTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp_path = Path(self._tmp.name)
        root = self.tmp_path / "recovery export"
        activity_dir = root / "Apple Music Activity"
        activity_dir.mkdir(parents=True)

        tracks = [
            {
                "Title": "Exact Song",
                "Album": "Exact Album",
                "Artist": "Exact Artist",
                "Genre": "Rock",
            },
            {
                "Title": "Same Artist",
                "Album": "Shared Album",
                "Artist": "Consistent Artist",
                "Genre": "Rock",
            },
            {
                "Title": "Same Artist",
                "Album": "Shared Album",
                "Artist": "Consistent Artist",
                "Genre": "Pop",
            },
            {
                "Title": "Conflict Song",
                "Album": "Conflict Album",
                "Artist": "Artist One",
                "Genre": "Rock",
            },
            {
                "Title": "Conflict Song",
                "Album": "Conflict Album",
                "Artist": "Artist Two",
                "Genre": "Rock",
            },
            {
                "Title": "Blank Library Artist",
                "Album": "Blank Album",
                "Artist": "",
                "Genre": "Jazz",
            },
        ]
        write_json_zip(activity_dir / library.TRACKS_ZIP, tracks)
        write_json_zip(activity_dir / library.PLAYLISTS_ZIP, [])

        daily_rows = [
            ("Daily Other - Exact Song", "20240102"),
            ("Daily Wrong - Same Artist", "20240102"),
            ("Daily Artist - Daily Hit", "20240102"),
            ("Collab - Remix Song - Live", "20240102"),
            ("Wrong Day Artist - No Date Match", "20240101"),
            ("Collision One - Collision Song", "20240102"),
            ("Collision Two - Collision Song", "20240102"),
            ("Old Artist - Old Song", "20230101"),
            ("Recovered Artist - Blank Library Artist", "20240102"),
        ]
        with open(
            activity_dir / library.DAILY_TRACKS_CSV,
            "w",
            encoding="utf-8",
            newline="",
        ) as handle:
            writer = csv.writer(handle)
            writer.writerow(
                ["Track Description", "Date Played", "Play Duration Milliseconds"]
            )
            writer.writerows(daily_rows)

        rows = [
            make_row(
                start="2024-01-02T12:00:00Z",
                duration="10000",
                song="Exact Song",
                album="Exact Album",
            ),
            make_row(
                start="2024-01-02T13:00:00Z",
                duration="20000",
                song="Same Artist",
                album="Shared Album",
            ),
            make_row(
                start="2024-01-02T14:00:00Z",
                duration="30000",
                song="Conflict Song",
                album="Conflict Album",
            ),
            make_row(
                start="2024-01-02T01:00:00Z",
                offset="-14400",
                duration="7000",
                song="Daily Hit",
                album="Unknown Album",
            ),
            make_row(
                start="2024-01-02T02:00:00Z",
                duration="5000",
                song="Remix Song",
                album="",
            ),
            make_row(
                start="2024-01-02T03:00:00Z",
                duration="6000",
                song="No Date Match",
                album="",
            ),
            make_row(
                start="2024-01-02T04:00:00Z",
                duration="4000",
                song="Collision Song",
                album="",
            ),
            make_row(
                start="2023-01-01T12:00:00Z",
                duration="3000",
                song="Old Song",
                album="",
            ),
            make_row(
                start="2024-01-02T05:00:00Z",
                duration="8000",
                song="Blank Library Artist",
                album="Blank Album",
            ),
            make_row(
                start="2024-01-02T06:00:00Z",
                duration="4000",
                song="",
                album="",
                item_type="AGGREGATE_NON_CATALOG_PLAY_TIME",
            ),
            make_row(
                start="2024-01-02T07:00:00Z",
                duration="5000",
                song="Stream Song",
                album="",
                item_type="STREAM",
            ),
        ]
        write_rows(activity_dir / library.PLAY_ACTIVITY_CSV, rows)
        self.export_root = root

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_enrich_preserves_exact_totals_and_recovers_conservatively(self) -> None:
        payload, report = dashboard.analyze_export(self.export_root)
        self.assertEqual(set(payload), {"schemaVersion", "endDate", "rows"})
        self.assertEqual(payload["schemaVersion"], 1)
        self.assertEqual(payload["endDate"], "2024-01-02")
        self.assertEqual(sum(row["milliseconds"] for row in payload["rows"]), 102000)
        self.assertEqual(report["mode"], "enrich")
        by_key = {
            (row["date"], row["artist"], row["genre"]): row["milliseconds"]
            for row in payload["rows"]
        }
        self.assertEqual(by_key[("2024-01-02", "Exact Artist", "Rock")], 10000)
        self.assertEqual(by_key[("2024-01-02", "Consistent Artist", None)], 20000)
        self.assertEqual(by_key[("2024-01-02", "Recovered Artist", "Jazz")], 8000)
        self.assertEqual(by_key[("2024-01-01", "Daily Artist", None)], 7000)
        self.assertEqual(by_key[("2023-01-01", "Old Artist", None)], 3000)
        self.assertEqual(
            by_key[("2024-01-02", None, None)],
            30000 + 5000 + 6000 + 4000 + 4000 + 5000,
        )

        all_time = report["attributionStats"]["allTime"]
        self.assertEqual(all_time["total"], {"events": 11, "ms": 102000})
        self.assertEqual(
            all_time["provenance"]["artist"]["library_exact"],
            {"events": 1, "ms": 10000},
        )
        self.assertEqual(
            all_time["provenance"]["artist"]["library_artist_consistent"],
            {"events": 1, "ms": 20000},
        )
        self.assertEqual(
            all_time["provenance"]["artist"]["daily_tracks_utc_date_title"],
            {"events": 3, "ms": 18000},
        )
        self.assertEqual(all_time["residual"], {
            "events": 6,
            "ms": 54000,
            "byReason": {
                "missing_title_or_album": {"events": 5, "ms": 24000},
                "not_in_library": {"events": 0, "ms": 0},
                "ambiguous_artist_conflict": {"events": 1, "ms": 30000},
                "ambiguous_missing_artist": {"events": 0, "ms": 0},
                "ambiguous_conflicting_metadata": {"events": 0, "ms": 0},
                "library_exact_missing_artist": {"events": 0, "ms": 0},
            },
        })
        self.assertEqual(all_time["baseline"]["unknownArtist"], {
            "events": 10,
            "ms": 92000,
        })
        self.assertEqual(all_time["recoveredFromBaseline"], {
            "events": 4,
            "ms": 38000,
        })
        self.assertEqual(
            all_time["dailyTracksFallback"]["matched"], {"events": 3, "ms": 18000}
        )
        self.assertEqual(
            all_time["dailyTracksFallback"]["collision"], {"events": 1, "ms": 4000}
        )
        last_30 = report["attributionStats"]["last30Days"]
        self.assertEqual(last_30["total"], {"events": 10, "ms": 99000})
        self.assertEqual(
            last_30["provenance"]["artist"]["daily_tracks_utc_date_title"],
            {"events": 2, "ms": 15000},
        )
        self.assertEqual(
            all_time["strata"]["aggregate_non_catalog_play_time"]["total"],
            {"events": 1, "ms": 4000},
        )
        self.assertEqual(
            all_time["strata"]["stream"]["total"], {"events": 1, "ms": 5000}
        )
        self.assertEqual(
            all_time["strata"]["other"]["total"], {"events": 9, "ms": 93000}
        )

        sidecar = dashboard.build_report_sidecar(report)
        self.assertEqual(sidecar["schemaVersion"], 1)
        self.assertEqual(sidecar["mode"], "enrich")
        self.assertEqual(sidecar["endDate"], "2024-01-02")
        self.assertEqual(
            sidecar["last30DaysWindow"],
            {"startDate": "2023-12-04", "endDate": "2024-01-02"},
        )
        self.assertEqual(sidecar["allTime"], all_time)
        self.assertEqual(sidecar["last30Days"], last_30)
        self.assertTrue(sidecar["dailyTracksIndex"]["available"])
        self.assertEqual(sidecar["dailyTracksIndex"]["unsplitDescriptions"], 1)
        self.assertEqual(sidecar["dailyTracksIndex"]["collisionKeys"], 1)

    def test_baseline_mode_keeps_exact_library_only_and_same_totals(self) -> None:
        baseline_payload, baseline_report = dashboard.analyze_export(
            self.export_root, baseline=True
        )
        self.assertEqual(baseline_report["mode"], "baseline")
        self.assertEqual(
            sum(row["milliseconds"] for row in baseline_payload["rows"]), 102000
        )
        self.assertEqual(
            sorted({row["date"] for row in baseline_payload["rows"]}),
            ["2023-01-01", "2024-01-01", "2024-01-02"],
        )
        by_key = {
            (row["date"], row["artist"], row["genre"]): row["milliseconds"]
            for row in baseline_payload["rows"]
        }
        self.assertEqual(by_key[("2024-01-02", "Exact Artist", "Rock")], 10000)
        self.assertEqual(by_key[("2024-01-02", None, "Jazz")], 8000)
        self.assertNotIn(("2024-01-02", "Consistent Artist", None), by_key)
        self.assertNotIn(("2024-01-01", "Daily Artist", None), by_key)
        all_time = baseline_report["attributionStats"]["allTime"]
        self.assertEqual(
            all_time["provenance"]["artist"]["library_exact"],
            {"events": 1, "ms": 10000},
        )
        self.assertEqual(
            all_time["provenance"]["artist"]["library_artist_consistent"],
            {"events": 0, "ms": 0},
        )
        self.assertEqual(
            all_time["provenance"]["artist"]["daily_tracks_utc_date_title"],
            {"events": 0, "ms": 0},
        )
        self.assertEqual(all_time["residual"]["events"], 10)
        self.assertEqual(all_time["residual"]["ms"], 92000)
        self.assertEqual(
            all_time["recoveredFromBaseline"], {"events": 0, "ms": 0}
        )
        self.assertEqual(
            all_time["dailyTracksFallback"]["matched"], {"events": 0, "ms": 0}
        )

    def test_missing_daily_tracks_is_graceful(self) -> None:
        daily_path = (
            self.export_root
            / "Apple Music Activity"
            / library.DAILY_TRACKS_CSV
        )
        daily_path.unlink()
        payload, report = dashboard.analyze_export(self.export_root)
        by_key = {
            (row["date"], row["artist"], row["genre"]): row["milliseconds"]
            for row in payload["rows"]
        }
        self.assertEqual(by_key[("2024-01-02", "Exact Artist", "Rock")], 10000)
        self.assertEqual(by_key[("2024-01-02", "Consistent Artist", None)], 20000)
        self.assertNotIn(("2024-01-01", "Daily Artist", None), by_key)
        self.assertEqual(by_key[("2024-01-01", None, None)], 7000)
        self.assertEqual(sum(row["milliseconds"] for row in payload["rows"]), 102000)
        self.assertFalse(report["dailyTracks"]["available"])
        self.assertEqual(report["dailyTracks"]["unavailableReason"], "missing_file")
        all_time = report["attributionStats"]["allTime"]
        self.assertEqual(
            all_time["dailyTracksFallback"]["unavailable"],
            {"events": 9, "ms": 72000},
        )
        self.assertEqual(all_time["residual"]["ms"], 72000)

    def test_safe_single_delimiter_and_date_parsing(self) -> None:
        self.assertEqual(
            dashboard.split_artist_title("  Artist   Name  -  Song   Title "),
            ("Artist Name", "Song Title"),
        )
        for description in (
            "Artist - Song - Remix",
            "Artist-Song",
            " - Song",
            "Artist - ",
            "",
        ):
            self.assertIsNone(dashboard.split_artist_title(description))
        self.assertEqual(dashboard.parse_daily_date("20240102"), "2024-01-02")
        self.assertEqual(dashboard.parse_daily_date("2024-01-02"), "2024-01-02")
        for raw in ("", "20241340", "2024-1-2", "not-a-date"):
            self.assertIsNone(dashboard.parse_daily_date(raw))
        self.assertEqual(
            dashboard.parse_utc_timestamp_date("2024-01-02T01:00:00Z"),
            "2024-01-02",
        )
        self.assertEqual(
            dashboard.parse_utc_timestamp_date("2024-01-01T23:30:00-05:00"),
            "2024-01-02",
        )
        self.assertIsNone(dashboard.parse_utc_timestamp_date("2024-01-02T01:00:00"))

    def test_cli_enrich_and_baseline_write_atomic_sidecars_safely(self) -> None:
        for extra, expected_mode, expected_artist in (
            ([], "enrich", "Consistent Artist"),
            (["--baseline"], "baseline", None),
        ):
            with self.subTest(extra=extra):
                out_dir = self.tmp_path / ("out-" + expected_mode)
                output = out_dir / "dashboard.json"
                stdout = io.StringIO()
                stderr = io.StringIO()
                with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(
                    stderr
                ):
                    code = dashboard.main(
                        [
                            "--input",
                            str(self.export_root),
                            "--output",
                            str(output),
                            *extra,
                        ]
                    )
                self.assertEqual(code, 0)
                self.assertEqual(stderr.getvalue(), "")
                payload = json.loads(output.read_text(encoding="utf-8"))
                self.assertEqual(payload["schemaVersion"], 1)
                self.assertEqual(
                    sum(row["milliseconds"] for row in payload["rows"]), 102000
                )
                self.assertTrue(
                    any(
                        row["artist"] == expected_artist
                        for row in payload["rows"]
                    )
                )
                sidecar_path = out_dir / "dashboard-report.json"
                self.assertTrue(sidecar_path.is_file())
                sidecar = json.loads(sidecar_path.read_text(encoding="utf-8"))
                self.assertEqual(sidecar["mode"], expected_mode)
                self.assertEqual(sidecar["allTime"]["total"]["ms"], 102000)
                self.assertIn("allTime", sidecar)
                self.assertIn("last30Days", sidecar)
                summary = stdout.getvalue()
                self.assertIn(f"Mode: {expected_mode}", summary)
                self.assertIn("Wrote", summary)
                for sensitive in (
                    "Exact Song",
                    "Exact Artist",
                    "Consistent Artist",
                    "Daily Artist",
                    "Conflict Artist",
                    "Artist One",
                ):
                    self.assertNotIn(sensitive, summary)
                    self.assertNotIn(sensitive, stderr.getvalue())


    def test_days_use_final_enriched_attribution(self) -> None:
        days_grouped: dict[str, dict[tuple[object, ...], int]] = {}
        dashboard.analyze_export(self.export_root, days_grouped=days_grouped)
        days = dashboard.build_days_payload(days_grouped)["days"]
        all_rows = [row for rows in days.values() for row in rows]
        self.assertEqual(sum(row["milliseconds"] for row in all_rows), 102000)
        recovered = [row for row in all_rows if row["artist"] == "Recovered Artist"]
        self.assertEqual(len(recovered), 1)
        self.assertIsNone(recovered[0]["reason"])
        self.assertEqual(recovered[0]["genre"], "Jazz")
        unresolved = [row for row in all_rows if row["artist"] is None]
        self.assertTrue(all(row["reason"] for row in unresolved))


class MetadataRecoveryTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp_path = Path(self._tmp.name)
        root = self.tmp_path / "metadata export"
        activity_dir = root / "Apple Music Activity"
        activity_dir.mkdir(parents=True)
        self.activity_dir = activity_dir
        self.export_root = root
        tracks = [
            {
                "Title": "Both Known",
                "Album": "Album K",
                "Artist": "Lib Artist",
                "Genre": "Known Genre",
            },
            {
                "Title": "Genre Conflict",
                "Album": "Album G",
                "Artist": "",
                "Genre": "Rock",
            },
        ]
        write_json_zip(activity_dir / library.TRACKS_ZIP, tracks)
        write_json_zip(activity_dir / library.PLAYLISTS_ZIP, [])
        with open(
            activity_dir / library.DAILY_TRACKS_CSV,
            "w",
            encoding="utf-8",
            newline="",
        ) as handle:
            writer = csv.writer(handle)
            writer.writerow(["Track Description", "Date Played"])
            writer.writerows(
                [
                    ("Daily Artist - Daily Wins", "20240102"),
                    ("Daily Different - Artist Conflict", "20240102"),
                    ("Daily X - Catalog Conflict", "20240102"),
                    ("Daily Y - Catalog Genre", "20240102"),
                ]
            )
        rows = [
            make_row(start="2024-01-02T12:00:00Z", duration="1000", song="Local Only", album="Album L", media_duration=""),
            make_row(start="2024-01-02T12:00:00Z", duration="2000", song="Daily Wins", album="Album D"),
            make_row(start="2024-01-02T12:00:00Z", duration="1000", song="Duration Mismatch", album="Album M", media_duration="2000"),
            make_row(start="2024-01-02T12:00:00Z", duration="1000", song="Media Match", album="Album M2", media_duration="1500"),
            make_row(start="2024-01-02T12:00:00Z", duration="3000", song="Artist Conflict", album="Album A"),
            make_row(start="2024-01-02T12:00:00Z", duration="4000", song="Collision Key", album="Album C"),
            make_row(start="2024-01-02T12:00:00Z", duration="5000", song="Catalog Only", album="Album Cat"),
            make_row(start="2024-01-02T12:00:00Z", duration="6000", song="Both Known", album="Album K"),
            make_row(start="2024-01-02T12:00:00Z", duration="7000", song="Genre Conflict", album="Album G"),
            make_row(start="2024-01-02T12:00:00Z", duration="8000", song="Catalog Conflict", album="Album CC"),
            make_row(start="2024-01-02T12:00:00Z", duration="9000", song="Catalog Genre", album="Album CG"),
        ]
        write_rows(activity_dir / library.PLAY_ACTIVITY_CSV, rows)
        snapshot = {
            "schemaVersion": 1,
            "tracks": [
                {
                    "title": "Local Only", "album": "Album L", "artist": "Local Artist",
                    "genre": "Shoegaze", "durationMs": 1000, "isCloud": True,
                    "hasLocalFile": False,
                },
                {
                    "title": "daily wins", "album": "album d", "artist": "Daily Artist",
                    "genre": "Dream Pop", "durationMs": None, "isCloud": None,
                    "hasLocalFile": None,
                },
                {
                    "title": "Duration Mismatch", "album": "Album M", "artist": "Local Artist",
                    "genre": "Pop", "durationMs": 1500, "isCloud": None,
                    "hasLocalFile": None,
                },
                {
                    "title": "Media Match", "album": "Album M2", "artist": "Media Artist",
                    "genre": "Pop", "durationMs": 1500, "isCloud": None,
                    "hasLocalFile": None,
                },
                {
                    "title": "Artist Conflict", "album": "Album A", "artist": "Snap Artist",
                    "genre": "Rock", "durationMs": None, "isCloud": None,
                    "hasLocalFile": None,
                },
                {
                    "title": "Collision Key", "album": "Album C", "artist": "One",
                    "genre": "Rock", "durationMs": None, "isCloud": None,
                    "hasLocalFile": None,
                },
                {
                    "title": "Collision Key", "album": "Album C", "artist": "Two",
                    "genre": "Jazz", "durationMs": None, "isCloud": None,
                    "hasLocalFile": None,
                },
                {
                    "title": "Both Known", "album": "Album K", "artist": "Wrong",
                    "genre": "Wrong Genre", "durationMs": None, "isCloud": None,
                    "hasLocalFile": None,
                },
                {
                    "title": "Genre Conflict", "album": "Album G", "artist": "Snap Artist",
                    "genre": "Metal", "durationMs": None, "isCloud": None,
                    "hasLocalFile": None,
                },
                {
                    "title": "Catalog Conflict", "album": "Album CC", "artist": "Wrong",
                    "genre": "Jazz", "durationMs": None, "isCloud": None,
                    "hasLocalFile": None,
                },
            ],
        }
        self.snapshot_path = self.tmp_path / "music-library.json"
        self.snapshot_path.write_text(json.dumps(snapshot), encoding="utf-8")

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_local_then_catalog_recovery_and_coverage(self) -> None:
        import types

        calls: list[tuple[str, str, str, str | None]] = []
        responses = {
            "Catalog Only": ("Catalog Artist", "Catalog Genre"),
            "Catalog Conflict": ("Other Artist", "Jazz"),
            "Catalog Genre": ("Daily Y", "Jazz"),
        }

        class FakeCatalog:
            def lookup(self, utc_date, title, album, artist):
                calls.append((utc_date, title, album, artist))
                return responses.get(title, (None, None))

        fake_module = types.ModuleType("amstats.ingestion.catalog_metadata")
        fake_module.load = lambda path: FakeCatalog()
        old_module = sys.modules.get("amstats.ingestion.catalog_metadata")
        sys.modules["amstats.ingestion.catalog_metadata"] = fake_module
        try:
            payload, report = dashboard.analyze_export(
                self.export_root,
                music_library_path=self.snapshot_path,
                catalog_metadata_path=self.tmp_path / "catalog.json",
            )
        finally:
            if old_module is None:
                sys.modules.pop("amstats.ingestion.catalog_metadata", None)
            else:
                sys.modules["amstats.ingestion.catalog_metadata"] = old_module

        self.assertEqual(sum(row["milliseconds"] for row in payload["rows"]), 47000)
        self.assertEqual(report["includedMs"], 47000)
        by_key = {
            (row["date"], row["artist"], row["genre"]): row["milliseconds"]
            for row in payload["rows"]
        }
        self.assertEqual(by_key[("2024-01-02", "Local Artist", "Shoegaze")], 1000)
        self.assertEqual(by_key[("2024-01-02", "Daily Artist", "Dream Pop")], 2000)
        self.assertEqual(by_key[("2024-01-02", "Media Artist", "Pop")], 1000)
        self.assertEqual(by_key[("2024-01-02", "Daily Different", None)], 3000)
        self.assertEqual(by_key[("2024-01-02", "Catalog Artist", "Catalog Genre")], 5000)
        self.assertEqual(by_key[("2024-01-02", "Lib Artist", "Known Genre")], 6000)
        self.assertEqual(by_key[("2024-01-02", None, "Rock")], 7000)
        self.assertEqual(by_key[("2024-01-02", "Daily X", None)], 8000)
        self.assertEqual(by_key[("2024-01-02", "Daily Y", "Jazz")], 9000)
        self.assertEqual(by_key[("2024-01-02", None, None)], 5000)

        all_time = report["attributionStats"]["allTime"]
        self.assertEqual(all_time["total"], {"events": 11, "ms": 47000})
        self.assertEqual(
            all_time["provenance"]["artist"]["music_library_snapshot"],
            {"events": 2, "ms": 2000},
        )
        self.assertEqual(
            all_time["provenance"]["genre"]["music_library_snapshot"],
            {"events": 3, "ms": 4000},
        )
        self.assertEqual(
            all_time["provenance"]["artist"]["catalog_metadata"],
            {"events": 1, "ms": 5000},
        )
        self.assertEqual(
            all_time["provenance"]["genre"]["catalog_metadata"],
            {"events": 2, "ms": 14000},
        )
        self.assertEqual(
            all_time["provenance"]["artist"]["daily_tracks_utc_date_title"],
            {"events": 4, "ms": 22000},
        )
        self.assertEqual(
            all_time["provenance"]["artist"]["library_exact"],
            {"events": 1, "ms": 6000},
        )
        self.assertEqual(
            all_time["provenance"]["genre"]["library_exact"],
            {"events": 2, "ms": 13000},
        )

        recovery = report["metadataRecovery"]
        local = recovery["musicLibrary"]
        self.assertTrue(local["provided"])
        self.assertTrue(local["available"])
        self.assertEqual(local["index"]["collisionKeys"], 1)
        self.assertEqual(local["index"]["isCloudTrue"], 1)
        self.assertEqual(local["index"]["hasLocalFileFalse"], 1)
        self.assertEqual(local["coverage"]["matched"], {"events": 3, "ms": 4000})
        self.assertEqual(local["coverage"]["duration_conflict"], {"events": 1, "ms": 1000})
        self.assertEqual(local["coverage"]["artist_conflict"], {"events": 2, "ms": 11000})
        self.assertEqual(local["coverage"]["genre_conflict"], {"events": 1, "ms": 7000})
        self.assertEqual(local["coverage"]["collision"], {"events": 1, "ms": 4000})
        self.assertEqual(local["coverage"]["no_match"], {"events": 2, "ms": 14000})
        self.assertEqual(local["recovered"]["artist"], {"events": 2, "ms": 2000})
        self.assertEqual(local["recovered"]["genre"], {"events": 3, "ms": 4000})
        catalog = recovery["catalogMetadata"]
        self.assertTrue(catalog["provided"])
        self.assertEqual(catalog["coverage"]["matched"], {"events": 2, "ms": 14000})
        self.assertEqual(catalog["coverage"]["artist_conflict"], {"events": 1, "ms": 8000})
        self.assertEqual(catalog["coverage"]["no_match"], {"events": 4, "ms": 15000})
        self.assertEqual(catalog["recovered"]["artist"], {"events": 1, "ms": 5000})
        self.assertEqual(catalog["recovered"]["genre"], {"events": 2, "ms": 14000})
        self.assertEqual(
            all_time["metadataFallback"]["music_library"]["matched"],
            {"events": 3, "ms": 4000},
        )

        call_titles = {call[1]: call for call in calls}
        self.assertNotIn("Both Known", call_titles)
        self.assertNotIn("Daily Wins", call_titles)
        self.assertEqual(
            call_titles["Catalog Only"],
            ("2024-01-02", "Catalog Only", "Album Cat", None),
        )
        self.assertEqual(call_titles["Catalog Genre"][3], "Daily Y")
        self.assertEqual(call_titles["Catalog Conflict"][3], "Daily X")

    def test_defaults_do_not_load_optional_modules_or_snapshot(self) -> None:
        import types

        class Bomb:
            def load(self, path):
                raise AssertionError("catalog_metadata must not load by default")

        old_module = sys.modules.get("catalog_metadata")
        sys.modules["catalog_metadata"] = types.ModuleType("catalog_metadata")
        sys.modules["catalog_metadata"].load = Bomb().load
        try:
            _payload, report = dashboard.analyze_export(self.export_root)
        finally:
            if old_module is None:
                sys.modules.pop("catalog_metadata", None)
            else:
                sys.modules["catalog_metadata"] = old_module
        self.assertFalse(report["metadataRecovery"]["musicLibrary"]["provided"])
        self.assertFalse(report["metadataRecovery"]["musicLibrary"]["available"])
        self.assertFalse(report["metadataRecovery"]["catalogMetadata"]["provided"])
        self.assertEqual(
            report["metadataRecovery"]["musicLibrary"]["recovered"]["any"],
            {"events": 0, "ms": 0},
        )
        args = dashboard.build_parser().parse_args([])
        self.assertIsNone(args.music_library)
        self.assertIsNone(args.catalog_metadata)
        with self.assertRaises(dashboard.DashboardError):
            dashboard.analyze_export(
                self.export_root,
                music_library_path=self.tmp_path / "missing.json",
            )

    def test_baseline_ignores_metadata_recovery(self) -> None:
        payload, report = dashboard.analyze_export(
            self.export_root,
            baseline=True,
            music_library_path=self.snapshot_path,
        )
        self.assertEqual(sum(row["milliseconds"] for row in payload["rows"]), 47000)
        self.assertFalse(report["metadataRecovery"]["musicLibrary"]["provided"])
        self.assertEqual(
            report["attributionStats"]["allTime"]["provenance"]["artist"][
                "music_library_snapshot"
            ],
            {"events": 0, "ms": 0},
        )


class DaysOutputTests(DashboardFixtureTest):
    def test_days_payload_groups_attributes_and_conserves_daily_totals(self) -> None:
        payload, _report = dashboard.analyze_export(self.export_root)
        days_grouped: dict[str, dict[tuple[object, ...], int]] = {}
        dashboard.analyze_export(self.export_root, days_grouped=days_grouped)
        days_payload = dashboard.build_days_payload(days_grouped)
        self.assertEqual(set(days_payload), {"schemaVersion", "days"})
        self.assertEqual(days_payload["schemaVersion"], 1)
        days = days_payload["days"]
        self.assertEqual(list(days), ["2023-12-31", "2024-01-01", "2024-01-02"])

        expected_totals: dict[str, int] = {}
        for row in payload["rows"]:
            expected_totals[row["date"]] = (
                expected_totals.get(row["date"], 0) + row["milliseconds"]
            )
        for date_iso, rows in days.items():
            self.assertEqual(sum(row["milliseconds"] for row in rows), expected_totals[date_iso])
            for row in rows:
                self.assertEqual(
                    set(row),
                    {"title", "album", "artist", "genre", "reason", "milliseconds"},
                )

        by_date = {
            date_iso: {
                (row["title"], row["album"], row["artist"], row["genre"], row["reason"]): row["milliseconds"]
                for row in rows
            }
            for date_iso, rows in days.items()
        }
        self.assertEqual(
            by_date["2024-01-01"],
            {
                ("No Genre", "Mystery2", "Artist G", None, None): 20000,
                ("Playlist Free", "Album Free", "Artist Free", "Soul", None): 7000,
                ("Twin", "Shared", None, None, "ambiguous_artist_conflict"): 15000,
                ("Unknown Song", "Unknown Album", None, None, "not_in_library"): 11000,
                (None, None, None, None, "missing_title_or_album"): 9000,
                ("No Artist", "Mystery", None, None, "library_exact_missing_artist"): 30000,
            },
        )
        self.assertEqual(
            by_date["2023-12-31"],
            {
                ("alpha song", "album one", "Artist A", "Rock", None): 60000,
                ("Alpha Song", "ALBUM ONE", "Artist A", "Rock", None): 42000,
            },
        )

    def test_cli_days_output_is_optional_and_written_atomically(self) -> None:
        output = self.tmp_path / "nested" / "dashboard.json"
        days_output = self.tmp_path / "nested" / "private" / "days.json"
        stdout = io.StringIO()
        stderr = io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = dashboard.main(
                [
                    "--input", str(self.export_root),
                    "--output", str(output),
                    "--days-output", str(days_output),
                ]
            )
        self.assertEqual(code, 0)
        self.assertEqual(stderr.getvalue(), "")
        days_payload = json.loads(days_output.read_text(encoding="utf-8"))
        self.assertEqual(days_payload["schemaVersion"], 1)
        payload = json.loads(output.read_text(encoding="utf-8"))
        for date_iso, rows in days_payload["days"].items():
            dashboard_total = sum(
                row["milliseconds"] for row in payload["rows"] if row["date"] == date_iso
            )
            self.assertEqual(sum(row["milliseconds"] for row in rows), dashboard_total)
        self.assertIn(str(days_output), stdout.getvalue())
        self.assertEqual(
            sorted(path.name for path in days_output.parent.iterdir()), ["days.json"]
        )

        plain_output = self.tmp_path / "plain" / "dashboard.json"
        with contextlib.redirect_stdout(io.StringIO()):
            dashboard.main(["--input", str(self.export_root), "--output", str(plain_output)])
        self.assertFalse((plain_output.parent / "days.json").exists())


class AtomicWriteAndDefaultsTests(unittest.TestCase):
    def test_atomic_write_replaces_file_and_cleans_up_on_failure(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            out_dir = Path(tmp) / "out"
            out_dir.mkdir()
            target = out_dir / "dashboard.json"
            target.write_text("old", encoding="utf-8")

            payload = {"schemaVersion": 1, "rows": [{"artist": "Årtist"}]}
            written = dashboard.write_json_atomic(target, payload)
            self.assertEqual(written, target)
            self.assertEqual(
                json.loads(target.read_text(encoding="utf-8")), payload
            )
            self.assertIn("Årtist", target.read_text(encoding="utf-8"))
            self.assertEqual(list(out_dir.iterdir()), [target])

            original = target.read_text(encoding="utf-8")
            with self.assertRaises(TypeError):
                dashboard.write_json_atomic(
                    target, {"schemaVersion": 1, "rows": [object()]}
                )
            self.assertEqual(target.read_text(encoding="utf-8"), original)
            self.assertEqual(list(out_dir.iterdir()), [target])

    def test_cli_defaults(self) -> None:
        self.assertEqual(dashboard.DEFAULT_INPUT, "temp")
        self.assertEqual(dashboard.DEFAULT_OUTPUT, "analysis/local/dashboard.json")
        args = dashboard.build_parser().parse_args([])
        self.assertEqual(args.input, "temp")
        self.assertEqual(args.output, "analysis/local/dashboard.json")
        args = dashboard.build_parser().parse_args(
            ["--input", "somewhere", "--output", "somewhere/out.json"]
        )
        self.assertEqual(args.input, "somewhere")
        self.assertEqual(args.output, "somewhere/out.json")


class DaysPlayEnrichmentTests(unittest.TestCase):
    def test_days_rows_gain_conservative_daily_tracks_plays_and_skips(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            daily = root / "daily.csv"
            fields = [
                "Country", "Track Identifier", "Media type", "Date Played",
                "Play Duration Milliseconds", "Play Count", "Skip Count",
                "Track Description",
            ]
            rows = [
                {"Country": "US", "Track Identifier": "t1", "Media type": "AUDIO", "Date Played": "20240101", "Play Duration Milliseconds": "1000", "Play Count": "3", "Skip Count": "1", "Track Description": "Alpha - Song One"},
                {"Country": "US", "Track Identifier": "t1", "Media type": "AUDIO", "Date Played": "20240102", "Play Duration Milliseconds": "1000", "Play Count": "2", "Skip Count": "0", "Track Description": "Alpha - Song One"},
                {"Country": "US", "Track Identifier": "t6", "Media type": "AUDIO", "Date Played": "20240101", "Play Duration Milliseconds": "1000", "Play Count": "1", "Skip Count": "0", "Track Description": "Amb - Song X"},
                {"Country": "US", "Track Identifier": "t7", "Media type": "AUDIO", "Date Played": "20240101", "Play Duration Milliseconds": "1000", "Play Count": "2", "Skip Count": "0", "Track Description": "Amb - Song X"},
                {"Country": "US", "Track Identifier": "t3", "Media type": "AUDIO", "Date Played": "20240101", "Play Duration Milliseconds": "1000", "Play Count": "9", "Skip Count": "2", "Track Description": "Beta - Song Two"},
                {"Country": "US", "Track Identifier": "t4", "Media type": "AUDIO", "Date Played": "20240101", "Play Duration Milliseconds": "1000", "Play Count": "1", "Skip Count": "0", "Track Description": "Apple Music 1"},
                {"Country": "US", "Track Identifier": "t5", "Media type": "VIDEO", "Date Played": "20240101", "Play Duration Milliseconds": "1000", "Play Count": "1", "Skip Count": "0", "Track Description": "Beta - Song Two"},
            ]
            with daily.open("w", encoding="utf-8", newline="") as handle:
                writer = csv.DictWriter(handle, fieldnames=fields)
                writer.writeheader()
                writer.writerows(rows)
            counts, coverage = dashboard.load_daily_tracks_day_counts(daily)
            self.assertTrue(coverage["available"])
            self.assertEqual(coverage["through"], "2024-01-02")
            self.assertEqual(coverage["ambiguousKeys"], 1)
            self.assertNotIn(("2024-01-01", "song x", "amb"), counts)

            days_grouped = {
                "2024-01-01": {
                    ("Song One", "Album", "Alpha", "Rock", None): 5000,
                    ("Song One", "Album", "ALPHA", "Rock", None): 7000,
                    ("Song X", "Album", "Amb", "Pop", None): 4000,
                    ("Song Two", "Album", "Beta", "Pop", None): 4000,
                    ("unmatched", "Album", "Gamma", "Pop", None): 3000,
                    (None, None, None, None, "missing_title_or_album"): 1000,
                },
                "2024-01-02": {
                    ("Song One", "Album", "Alpha", "Rock", None): 5000,
                },
            }
            plain = dashboard.build_days_payload(days_grouped)
            self.assertEqual(set(plain), {"schemaVersion", "days"})
            payload = dashboard.build_days_payload(days_grouped, day_play_counts=counts, play_coverage=coverage)
            self.assertEqual(payload["schemaVersion"], 1)
            self.assertEqual(payload["playCoverage"]["matchedDayRows"], 4)
            self.assertEqual(payload["playCoverage"]["unmatchedDayRows"], 3)
            day1 = payload["days"]["2024-01-01"]
            matched = [row for row in day1 if row.get("plays") is not None]
            self.assertEqual(len(matched), 3)
            one = [row for row in matched if row["title"] == "Song One"]
            self.assertEqual({(row["plays"], row["skips"]) for row in one}, {(3, 1)})
            self.assertEqual(matched[0]["playSource"], "daily_tracks_exact")
            # Time conservation and existing row keys remain untouched.
            self.assertEqual(sum(row["milliseconds"] for row in day1), 24000)
            for row in payload["days"]["2024-01-02"]:
                self.assertEqual(row["plays"], 2)
            missing = [row for row in day1 if row["title"] == "unmatched"][0]
            self.assertNotIn("plays", missing)


class DashboardDaysWindowParityTests(unittest.TestCase):
    def test_actual_play_activity_parity_across_adjacent_local_dates(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "export"
            activity_dir = root / "Apple Music Activity"
            activity_dir.mkdir(parents=True)
            tracks = [
                {"Title": "Alpha", "Album": "Album A", "Artist": "Artist A", "Genre": "Rock"},
                {"Title": "Beta", "Album": "Album B", "Artist": "Artist A", "Genre": "Rock"},
            ]
            write_json_zip(activity_dir / library.TRACKS_ZIP, tracks)
            write_json_zip(activity_dir / library.PLAYLISTS_ZIP, [])
            with open(
                activity_dir / library.DAILY_TRACKS_CSV,
                "w",
                encoding="utf-8",
                newline="",
            ) as handle:
                writer = csv.writer(handle)
                writer.writerow(["Track Description", "Date Played"])
                writer.writerows(
                    [
                        ("Recovered - Daily Hit", "20240102"),
                        ("One - Collide", "20240102"),
                        ("Two - Collide", "20240102"),
                    ]
                )
            write_rows(
                activity_dir / library.PLAY_ACTIVITY_CSV,
                [
                    make_row(start="2024-01-01T12:00:00Z", duration="60000", song="Alpha", album="Album A"),
                    make_row(start="2024-01-02T02:00:00Z", offset="-14400", duration="42000", song="Beta", album="Album B"),
                    make_row(start="2024-01-01T23:30:00Z", offset="28800", duration="7000", song="Alpha", album="Album A"),
                    make_row(start="2024-01-01T15:00:00Z", duration="9000", song="", album=""),
                    make_row(start="2024-01-02T04:00:00Z", duration="4000", song="Collide", album="Singles"),
                    make_row(start="2024-01-02T01:00:00Z", offset="-14400", duration="8000", song="Daily Hit", album=""),
                    make_row(start="2024-01-02T05:00:00Z", duration="3000", song="Mystery", album="Other"),
                ],
            )

            days_grouped: dict[str, dict[tuple[object, ...], int]] = {}
            payload, report = dashboard.analyze_export(root, days_grouped=days_grouped)
            days = dashboard.build_days_payload(days_grouped)["days"]

            self.assertEqual(payload["endDate"], "2024-01-02")
            self.assertEqual(
                payload["rows"],
                [
                    {"date": "2024-01-01", "artist": "Artist A", "genre": "Rock", "milliseconds": 102000},
                    {"date": "2024-01-01", "artist": "Recovered", "genre": None, "milliseconds": 8000},
                    {"date": "2024-01-01", "artist": None, "genre": None, "milliseconds": 9000},
                    {"date": "2024-01-02", "artist": "Artist A", "genre": "Rock", "milliseconds": 7000},
                    {"date": "2024-01-02", "artist": None, "genre": None, "milliseconds": 7000},
                ],
            )
            expected_by_date_artist = {
                ("2024-01-01", "Artist A"): 102000,
                ("2024-01-01", "Recovered"): 8000,
                ("2024-01-01", None): 9000,
                ("2024-01-02", "Artist A"): 7000,
                ("2024-01-02", None): 7000,
            }
            expected_windows = {"2024-01-01": 119000, "2024-01-02": 14000}

            dashboard_by_date_artist: dict[tuple[str, str | None], int] = {}
            for row in payload["rows"]:
                key = (row["date"], row["artist"])
                dashboard_by_date_artist[key] = dashboard_by_date_artist.get(key, 0) + row["milliseconds"]
            self.assertEqual(dashboard_by_date_artist, expected_by_date_artist)

            days_by_date_artist: dict[tuple[str, str | None], int] = {}
            for date_iso, rows in days.items():
                for row in rows:
                    key = (date_iso, row["artist"])
                    days_by_date_artist[key] = days_by_date_artist.get(key, 0) + row["milliseconds"]
            self.assertEqual(days_by_date_artist, expected_by_date_artist)

            self.assertEqual(
                [(row["title"], row["artist"], row["reason"], row["milliseconds"]) for row in days["2024-01-01"]],
                [
                    ("Alpha", "Artist A", None, 60000),
                    ("Beta", "Artist A", None, 42000),
                    ("Daily Hit", "Recovered", None, 8000),
                    (None, None, "missing_title_or_album", 9000),
                ],
            )
            self.assertEqual(
                [(row["title"], row["artist"], row["reason"], row["milliseconds"]) for row in days["2024-01-02"]],
                [
                    ("Alpha", "Artist A", None, 7000),
                    ("Collide", None, "not_in_library", 4000),
                    ("Mystery", None, "not_in_library", 3000),
                ],
            )
            dashboard_windows = {
                date_iso: sum(r["milliseconds"] for r in payload["rows"] if r["date"] == date_iso)
                for date_iso in expected_windows
            }
            days_windows = {
                date_iso: sum(r["milliseconds"] for r in days[date_iso])
                for date_iso in expected_windows
            }
            self.assertEqual(dashboard_windows, expected_windows)
            self.assertEqual(days_windows, expected_windows)
            self.assertEqual(sum(dashboard_windows.values()), 133000)
            self.assertEqual(sum(days_windows.values()), 133000)

            fallback = report["attributionStats"]["allTime"]["dailyTracksFallback"]
            self.assertEqual(fallback["matched"], {"events": 1, "ms": 8000})
            self.assertEqual(fallback["collision"], {"events": 1, "ms": 4000})
            self.assertEqual(report["dailyTracks"]["collisionKeys"], 1)
            self.assertEqual(
                report["attributionStats"]["allTime"]["unknown"]["artist"],
                {"events": 3, "ms": 16000},
            )


class DashboardLast30DaysBoundaryTests(unittest.TestCase):
    def test_last30_days_inclusive_boundary_and_older_days_availability(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "export"
            activity_dir = root / "Apple Music Activity"
            activity_dir.mkdir(parents=True)
            write_json_zip(
                activity_dir / library.TRACKS_ZIP,
                [{"Title": "Alpha", "Album": "Album A", "Artist": "Artist A", "Genre": "Rock"}],
            )
            write_json_zip(activity_dir / library.PLAYLISTS_ZIP, [])
            rows = [
                ("2024-01-16T12:00:00Z", "11000"),  # older than the 30-day window
                ("2024-01-17T12:00:00Z", "13000"),  # exact inclusive start
                ("2024-02-15T12:00:00Z", "17000"),  # exact inclusive end / max date
            ]
            write_rows(
                activity_dir / library.PLAY_ACTIVITY_CSV,
                [make_row(start=start, duration=ms, song="Alpha", album="Album A") for start, ms in rows],
            )
            days_grouped: dict[str, dict[tuple[object, ...], int]] = {}
            payload, report = dashboard.analyze_export(root, days_grouped=days_grouped)
            days = dashboard.build_days_payload(days_grouped)["days"]
            sidecar = dashboard.build_report_sidecar(report)

            self.assertEqual(payload["endDate"], "2024-02-15")
            self.assertEqual(
                [(row["date"], row["milliseconds"]) for row in payload["rows"]],
                [("2024-01-16", 11000), ("2024-01-17", 13000), ("2024-02-15", 17000)],
            )
            self.assertEqual(
                sidecar["last30DaysWindow"],
                {"startDate": "2024-01-17", "endDate": "2024-02-15"},
            )
            self.assertEqual(report["attributionStats"]["allTime"]["total"], {"events": 3, "ms": 41000})
            self.assertEqual(report["attributionStats"]["last30Days"]["total"], {"events": 2, "ms": 30000})
            self.assertEqual(sidecar["allTime"]["total"], {"events": 3, "ms": 41000})
            self.assertEqual(sidecar["last30Days"]["total"], {"events": 2, "ms": 30000})
            self.assertEqual(list(days), ["2024-01-16", "2024-01-17", "2024-02-15"])
            self.assertEqual(
                {date_iso: sum(row["milliseconds"] for row in items) for date_iso, items in days.items()},
                {"2024-01-16": 11000, "2024-01-17": 13000, "2024-02-15": 17000},
            )


if __name__ == "__main__":
    unittest.main()
