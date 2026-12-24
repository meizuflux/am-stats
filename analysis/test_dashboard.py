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

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dashboard  # noqa: E402
import library  # noqa: E402

HEADER = [
    "Event Type",
    "Media Type",
    "Event Start Timestamp",
    "UTC Offset In Seconds",
    "Play Duration Milliseconds",
    "Media Duration In Milliseconds",
    "Song Name",
    "Album Name",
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


if __name__ == "__main__":
    unittest.main()
