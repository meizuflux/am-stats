#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/statistics_export.py (no private data)."""

from __future__ import annotations

import contextlib
import csv
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path

_THIS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(_THIS_DIR))
from amstats.metrics import statistics_export  # noqa: E402

FIELDS = [
    "Country",
    "Track Identifier",
    "Media type",
    "Date Played",
    "Hours",
    "Play Duration Milliseconds",
    "End Reason Type",
    "Source Type",
    "Play Count",
    "Skip Count",
    "Ignore For Recommendations",
    "Track Reference",
    "Track Description",
]


def make_row(**kwargs: str) -> dict[str, str]:
    base = {
        "Country": "ZZ",
        "Track Identifier": "track-default",
        "Media type": "AUDIO",
        "Date Played": "20250102",
        "Hours": "12",
        "Play Duration Milliseconds": "1000",
        "End Reason Type": "NATURAL_END_OF_TRACK",
        "Source Type": "IPHONE",
        "Play Count": "1",
        "Skip Count": "0",
        "Ignore For Recommendations": "false",
        "Track Reference": "100",
        "Track Description": "Synthetic Artist - Synthetic Song",
    }
    base.update(kwargs)
    return base


def write_csv(path: Path, rows: list[dict[str, str]]) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=FIELDS)
        writer.writeheader()
        writer.writerows(rows)
    return path


def make_fixture_rows() -> list[dict[str, str]]:
    return [
        make_row(**{"Track Identifier": "t1", "Play Count": "2", "Skip Count": "1", "Play Duration Milliseconds": "1200", "Track Description": "Alpha - Song One"}),
        make_row(**{"Track Identifier": "t2", "Play Count": "1", "Skip Count": "0", "Play Duration Milliseconds": "1000", "Track Description": "Beta - Song Two"}),
        make_row(**{"Track Identifier": "t1", "Date Played": "20250103", "Play Count": "3", "Skip Count": "0", "Play Duration Milliseconds": "3000", "Track Description": "Alpha - Song One"}),
        make_row(**{"Track Identifier": "t3", "Date Played": "20250115", "Play Count": "1", "Skip Count": "0", "Play Duration Milliseconds": "500", "Track Description": "Alpha - Song Three"}),
        make_row(**{"Track Identifier": "t4", "Date Played": "20250201", "Play Count": "2", "Skip Count": "2", "Play Duration Milliseconds": "400", "Track Description": "Gamma - Song Two"}),
        make_row(**{"Track Identifier": "t5", "Play Count": "1", "Skip Count": "0", "Play Duration Milliseconds": "700", "Track Description": "Radio Star - On Air"}),
        make_row(**{"Track Identifier": "t9", "Date Played": "20250104", "Play Duration Milliseconds": "43200000", "Track Description": "Apple Music 1"}),
        make_row(**{"Track Identifier": "t10", "Date Played": "20250104", "Play Duration Milliseconds": "1000", "Track Description": "Beats 1"}),
        make_row(**{"Track Identifier": "t11", "Date Played": "20250104", "Media type": "VIDEO", "Track Description": "Alpha - Song One"}),
        make_row(**{"Track Identifier": "t12", "Play Count": "5", "Skip Count": "0", "Play Duration Milliseconds": "5000", "Track Description": "No Separator Here"}),
        make_row(**{"Track Identifier": "t13", "Play Count": "1", "Skip Count": "1", "Play Duration Milliseconds": "100", "Track Description": "A - B - C"}),
        make_row(**{"Track Identifier": "t14", "Date Played": "20250230", "Track Description": "Invalid - Date"}),
        make_row(**{"Track Identifier": "t15", "Play Count": "-1", "Track Description": "Neg - Counter"}),
        make_row(**{"Track Identifier": "t16", "Play Count": "0", "Skip Count": "2", "Play Duration Milliseconds": "0", "Track Description": "Skip - Only"}),
    ]


def by_key(archive: dict) -> dict[str, dict]:
    return {period["key"]: period for period in archive["periods"]}


class StatisticsExportTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def build(self, rows: list[dict[str, str]], **kwargs):
        csv_path = write_csv(self.root / "export" / statistics_export.CSV_NAME, rows)
        return statistics_export.build_statistics(csv_path, **kwargs)

    def test_totals_periods_filters_and_ranking(self) -> None:
        archive, stats = self.build(make_fixture_rows())
        self.assertEqual(archive["schemaVersion"], 1)
        self.assertEqual(archive["through"], "2025-02-01")
        self.assertEqual(
            [period["key"] for period in archive["periods"]],
            ["all", "2025", "2025-01", "2025-02"],
        )
        periods = by_key(archive)
        all_period = periods["all"]
        self.assertEqual(
            {k: all_period[k] for k in ("firstDay", "lastDay", "plays", "skips", "milliseconds", "activeDays")},
            {
                "firstDay": "2025-01-02",
                "lastDay": "2025-02-01",
                "plays": 16,
                "skips": 6,
                "milliseconds": 11900,
                "activeDays": 4,
            },
        )
        jan = periods["2025-01"]
        self.assertEqual(
            {k: jan[k] for k in ("firstDay", "lastDay", "plays", "skips", "milliseconds", "activeDays")},
            {
                "firstDay": "2025-01-02",
                "lastDay": "2025-01-15",
                "plays": 14,
                "skips": 4,
                "milliseconds": 11500,
                "activeDays": 3,
            },
        )
        feb = periods["2025-02"]
        self.assertEqual(
            {k: feb[k] for k in ("firstDay", "lastDay", "plays", "skips", "milliseconds", "activeDays")},
            {
                "firstDay": "2025-02-01",
                "lastDay": "2025-02-01",
                "plays": 2,
                "skips": 2,
                "milliseconds": 400,
                "activeDays": 1,
            },
        )
        year = periods["2025"]
        self.assertEqual(year["plays"], all_period["plays"])
        self.assertEqual(year["milliseconds"], all_period["milliseconds"])

        self.assertEqual(
            all_period["artists"],
            [
                {"name": "Alpha", "plays": 6, "skips": 1, "milliseconds": 4700},
                {"name": "Gamma", "plays": 2, "skips": 2, "milliseconds": 400},
                {"name": "Beta", "plays": 1, "skips": 0, "milliseconds": 1000},
                {"name": "Radio Star", "plays": 1, "skips": 0, "milliseconds": 700},
                {"name": "Skip", "plays": 0, "skips": 2, "milliseconds": 0},
            ],
        )
        self.assertEqual(
            all_period["songs"],
            [
                {"name": "Song One", "plays": 5, "skips": 1, "milliseconds": 4200},
                {"name": "Song Two", "plays": 3, "skips": 2, "milliseconds": 1400},
                {"name": "On Air", "plays": 1, "skips": 0, "milliseconds": 700},
                {"name": "Song Three", "plays": 1, "skips": 0, "milliseconds": 500},
                {"name": "Only", "plays": 0, "skips": 2, "milliseconds": 0},
            ],
        )
        self.assertEqual(periods["2025-02"]["artists"], [{"name": "Gamma", "plays": 2, "skips": 2, "milliseconds": 400}])
        self.assertEqual(periods["2025-02"]["songs"], [{"name": "Song Two", "plays": 2, "skips": 2, "milliseconds": 400}])

        self.assertEqual(stats["rowsScanned"], 14)
        self.assertEqual(stats["audioRows"], 13)
        self.assertEqual(stats["nonAudioRowsExcluded"], 1)
        self.assertEqual(stats["radioRowsExcluded"], 2)
        self.assertEqual(stats["invalidDateRowsExcluded"], 1)
        self.assertEqual(stats["invalidCounterRowsExcluded"], 1)
        self.assertEqual(stats["includedRows"], 9)
        self.assertEqual(stats["attributedRows"], 7)
        self.assertEqual(stats["unattributedRows"], 2)
        self.assertEqual(stats["attributedMilliseconds"] + stats["unattributedMilliseconds"], 11900)
        self.assertEqual(stats["unattributedMilliseconds"], 5100)

    def test_unattributed_rows_preserved_but_collisions_not_guessed(self) -> None:
        rows = [
            make_row(**{"Track Identifier": "same", "Play Count": "2", "Play Duration Milliseconds": "200", "Track Description": "Alpha - Song A"}),
            make_row(**{"Track Identifier": "same", "Date Played": "20250103", "Play Count": "3", "Play Duration Milliseconds": "300", "Track Description": "Beta - Song B"}),
            make_row(**{"Track Identifier": "no-sep", "Play Count": "4", "Play Duration Milliseconds": "400", "Track Description": "Unsplit Label"}),
            make_row(**{"Track Identifier": "multi", "Play Count": "5", "Play Duration Milliseconds": "500", "Track Description": "A - B - C"}),
            make_row(**{"Track Identifier": "", "Play Count": "1", "Play Duration Milliseconds": "100", "Track Description": "Solo - Tune"}),
        ]
        archive, stats = self.build(rows)
        period = archive["periods"][0]
        self.assertEqual(period["plays"], 15)
        self.assertEqual(period["milliseconds"], 1500)
        self.assertEqual(period["activeDays"], 2)
        self.assertEqual(period["artists"], [{"name": "Solo", "plays": 1, "skips": 0, "milliseconds": 100}])
        self.assertEqual(period["songs"], [{"name": "Tune", "plays": 1, "skips": 0, "milliseconds": 100}])
        self.assertEqual(stats["collidingTrackIds"], 1)
        self.assertEqual(stats["unattributedRows"], 4)
        self.assertEqual(stats["unattributedMilliseconds"], 1400)
        self.assertEqual(stats["attributedMilliseconds"], 100)

    def test_optional_weekday_breakdown_reconciles_and_zero_fills(self) -> None:
        default_archive, _ = self.build(make_fixture_rows())
        for period in default_archive["periods"]:
            self.assertNotIn("weekdays", period)

        archive, _ = self.build(make_fixture_rows(), include_weekdays=True)
        expected_names = [
            "Monday",
            "Tuesday",
            "Wednesday",
            "Thursday",
            "Friday",
            "Saturday",
            "Sunday",
        ]
        for period in archive["periods"]:
            entries = period["weekdays"]
            self.assertEqual([entry["weekday"] for entry in entries], expected_names)
            self.assertEqual(
                sum(entry["plays"] for entry in entries), period["plays"]
            )
            self.assertEqual(
                sum(entry["skips"] for entry in entries), period["skips"]
            )
            self.assertEqual(
                sum(entry["milliseconds"] for entry in entries),
                period["milliseconds"],
            )
            self.assertEqual(
                sum(entry["activeDays"] for entry in entries),
                period["activeDays"],
            )

        zero = {"plays": 0, "skips": 0, "milliseconds": 0, "activeDays": 0}
        periods = by_key(archive)
        for key in ("all", "2025"):
            self.assertEqual(
                {entry["weekday"]: {k: entry[k] for k in zero} for entry in periods[key]["weekdays"]},
                {
                    "Monday": zero,
                    "Tuesday": zero,
                    "Wednesday": {"plays": 1, "skips": 0, "milliseconds": 500, "activeDays": 1},
                    "Thursday": {"plays": 10, "skips": 4, "milliseconds": 8000, "activeDays": 1},
                    "Friday": {"plays": 3, "skips": 0, "milliseconds": 3000, "activeDays": 1},
                    "Saturday": {"plays": 2, "skips": 2, "milliseconds": 400, "activeDays": 1},
                    "Sunday": zero,
                },
            )
        self.assertEqual(
            {entry["weekday"]: {k: entry[k] for k in zero} for entry in periods["2025-01"]["weekdays"]},
            {
                "Monday": zero,
                "Tuesday": zero,
                "Wednesday": {"plays": 1, "skips": 0, "milliseconds": 500, "activeDays": 1},
                "Thursday": {"plays": 10, "skips": 4, "milliseconds": 8000, "activeDays": 1},
                "Friday": {"plays": 3, "skips": 0, "milliseconds": 3000, "activeDays": 1},
                "Saturday": zero,
                "Sunday": zero,
            },
        )
        self.assertEqual(
            {entry["weekday"]: {k: entry[k] for k in zero} for entry in periods["2025-02"]["weekdays"]},
            {
                "Monday": zero,
                "Tuesday": zero,
                "Wednesday": zero,
                "Thursday": zero,
                "Friday": zero,
                "Saturday": {"plays": 2, "skips": 2, "milliseconds": 400, "activeDays": 1},
                "Sunday": zero,
            },
        )

        zero_row_archive, _ = self.build(
            [
                make_row(
                    **{
                        "Track Identifier": "zero-day",
                        "Date Played": "20250106",
                        "Play Count": "0",
                        "Skip Count": "0",
                        "Play Duration Milliseconds": "0",
                        "Track Description": "Synthetic Artist - Zero Day",
                    }
                ),
                make_row(
                    **{
                        "Track Identifier": "active-day",
                        "Date Played": "20250107",
                        "Play Count": "1",
                        "Skip Count": "0",
                        "Play Duration Milliseconds": "100",
                        "Track Description": "Synthetic Artist - Active Day",
                    }
                ),
            ],
            include_weekdays=True,
        )
        all_days = by_key(zero_row_archive)["all"]
        self.assertEqual(all_days["activeDays"], 1)
        by_name = {entry["weekday"]: entry for entry in all_days["weekdays"]}
        self.assertEqual(by_name["Monday"]["activeDays"], 0)
        self.assertEqual(by_name["Tuesday"]["activeDays"], 1)

    def test_weekdays_cli_flag_is_optional(self) -> None:
        csv_path = write_csv(
            self.root / "export" / "nested" / statistics_export.CSV_NAME,
            make_fixture_rows(),
        )
        default_output = self.root / "private" / "default.json"
        weekday_output = self.root / "private" / "weekdays.json"
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(
                statistics_export.main(
                    ["--input", str(csv_path), "--output", str(default_output)]
                ),
                0,
            )
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(
                statistics_export.main(
                    [
                        "--input",
                        str(csv_path),
                        "--output",
                        str(weekday_output),
                        "--weekdays",
                    ]
                ),
                0,
            )
        default_payload = json.loads(default_output.read_text(encoding="utf-8"))
        weekday_payload = json.loads(weekday_output.read_text(encoding="utf-8"))
        self.assertTrue(
            all("weekdays" not in period for period in default_payload["periods"])
        )
        self.assertTrue(
            all(len(period["weekdays"]) == 7 for period in weekday_payload["periods"])
        )

    def test_top_100_order_and_cap(self) -> None:
        rows = []
        for index in range(1, 106):
            rows.append(
                make_row(
                    **{
                        "Track Identifier": f"id-{index}",
                        "Play Count": str(index),
                        "Skip Count": "0",
                        "Play Duration Milliseconds": str(index * 10),
                        "Track Description": f"Artist {index:03d} - Song {index:03d}",
                    }
                )
            )
        # Tie-break by milliseconds descending then name ascending.
        rows.extend(
            [
                make_row(**{"Track Identifier": "tie-b", "Play Count": "1000", "Play Duration Milliseconds": "10", "Track Description": "Tie Beta - Tie Song"}),
                make_row(**{"Track Identifier": "tie-a", "Play Count": "1000", "Play Duration Milliseconds": "10", "Track Description": "Tie Alpha - Tie Song"}),
                make_row(**{"Track Identifier": "tie-ms", "Play Count": "1000", "Play Duration Milliseconds": "20", "Track Description": "Tie Higher - Tie Song"}),
            ]
        )
        archive, _ = self.build(rows)
        artists = archive["periods"][0]["artists"]
        songs = archive["periods"][0]["songs"]
        self.assertEqual(len(artists), 100)
        self.assertEqual(len(songs), 100)
        self.assertEqual(
            [entry["name"] for entry in artists[:5]],
            ["Tie Higher", "Tie Alpha", "Tie Beta", "Artist 105", "Artist 104"],
        )
        self.assertEqual(artists[-1]["name"], "Artist 009")
        self.assertEqual(songs[0]["name"], "Tie Song")
        self.assertEqual(artists[0]["plays"], 1000)

    def test_atomic_cli_output_is_deterministic_and_private(self) -> None:
        export_root = self.root / "nested" / "export"
        csv_path = write_csv(export_root / "inner" / statistics_export.CSV_NAME, make_fixture_rows())
        output = self.root / "private" / "statistics.json"
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text("stale", encoding="utf-8")

        stdout, stderr = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = statistics_export.main(["--input", str(self.root / "nested"), "--output", str(output)])
        self.assertEqual(code, 0)
        self.assertEqual(stderr.getvalue(), "")
        first_bytes = output.read_bytes()
        first_summary = stdout.getvalue()
        self.assertIn("included_rows=9", first_summary)
        self.assertIn("milliseconds=11900", first_summary)
        self.assertIn("first_day=2025-01-02", first_summary)
        self.assertIn("last_day=2025-02-01", first_summary)
        for forbidden in ("Alpha", "Song One", "Synth", "Apple Music 1", "Synthetic Song"):
            self.assertNotIn(forbidden, first_summary)
        self.assertEqual(list(output.parent.glob(".*.tmp")), [])

        payload = json.loads(first_bytes.decode("utf-8"))
        self.assertEqual(payload["schemaVersion"], 1)
        self.assertEqual(payload["through"], "2025-02-01")

        # Direct file input produces byte-identical deterministic output.
        second = self.root / "private" / "statistics-2.json"
        with contextlib.redirect_stdout(io.StringIO()):
            code2 = statistics_export.main(["--input", str(csv_path), "--output", str(second)])
        self.assertEqual(code2, 0)
        self.assertEqual(second.read_bytes(), first_bytes)

        # Failed replacement keeps no temp files behind.
        bad = write_csv(self.root / "bad.csv", [make_row()])
        csv_content = bad.read_text(encoding="utf-8").replace("Track Description", "Description")
        bad.write_text(csv_content, encoding="utf-8")
        with contextlib.redirect_stderr(io.StringIO()):
            code3 = statistics_export.main(["--input", str(bad), "--output", str(output)])
        self.assertEqual(code3, 1)

    def test_non_ascii_digits_are_rejected(self) -> None:
        self.assertIsNone(statistics_export.parse_nonnegative_int("\u0661\u0662"))
        self.assertIsNone(statistics_export.parse_nonnegative_int("\uff11\uff12"))
        self.assertIsNone(statistics_export.parse_day("\u0662\u0660\u0662\u0665\u0660\u0661\u0660\u0662"))
        self.assertIsNone(statistics_export.parse_day("\uff12\uff10\uff12\uff15\uff10\uff11\uff10\uff12"))
        self.assertEqual(statistics_export.parse_nonnegative_int(" 42 "), 42)
        self.assertEqual(statistics_export.parse_day("20250102").isoformat(), "2025-01-02")

    def test_errors_are_safe_and_empty_input_fails(self) -> None:
        with self.assertRaises(statistics_export.StatisticsExportError):
            statistics_export.build_statistics(self.root / "missing")
        empty = write_csv(
            self.root / "empty.csv",
            [make_row(**{"Media type": "VIDEO"}), make_row(**{"Track Description": "Apple Music 1"})],
        )
        with self.assertRaises(statistics_export.StatisticsExportError):
            statistics_export.build_statistics(empty)


if __name__ == "__main__":
    unittest.main()
