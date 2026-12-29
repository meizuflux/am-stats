#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/song_explorer.py (no private data)."""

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
from amstats.metrics import song_explorer  # noqa: E402

FIELDS = [
    "Track Identifier",
    "Media type",
    "Date Played",
    "Play Duration Milliseconds",
    "Play Count",
    "Skip Count",
    "Track Description",
]


def make_row(**kwargs: str) -> dict[str, str]:
    base = {
        "Track Identifier": "t1",
        "Media type": "AUDIO",
        "Date Played": "20250102",
        "Play Duration Milliseconds": "1000",
        "Play Count": "1",
        "Skip Count": "0",
        "Track Description": "Alpha - Song One",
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


class SongExplorerTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def build(self, rows: list[dict[str, str]]):
        csv_path = write_csv(self.root / "export" / song_explorer.CSV_NAME, rows)
        return song_explorer.build_songs(csv_path)

    def test_contract_metadata_monthly_aggregation_and_filtering(self) -> None:
        rows = [
            make_row(**{"Track Identifier": " t1 ", "Date Played": "20250102", "Play Count": "2", "Skip Count": "1", "Play Duration Milliseconds": "1200", "Track Description": " Alpha   -  Song One "}),
            make_row(**{"Track Identifier": "t1", "Date Played": "20250103", "Play Count": "3", "Skip Count": "0", "Play Duration Milliseconds": "3000", "Track Description": "Alpha - Song One"}),
            make_row(**{"Track Identifier": "t1", "Date Played": "20250201", "Play Count": "1", "Skip Count": "2", "Play Duration Milliseconds": "400", "Track Description": "Alpha - Song One"}),
            make_row(**{"Track Identifier": "t2", "Date Played": "20250115", "Play Count": "1", "Skip Count": "0", "Play Duration Milliseconds": "500", "Track Description": "Beta - Song Two"}),
            make_row(**{"Track Identifier": "t3", "Date Played": "20250202", "Play Count": "4", "Skip Count": "1", "Play Duration Milliseconds": "900", "Track Description": "Untitled Label"}),
            make_row(**{"Track Identifier": "t4", "Date Played": "20250202", "Play Count": "0", "Skip Count": "2", "Play Duration Milliseconds": "0", "Track Description": "A - B - C"}),
            make_row(**{"Track Identifier": "t9", "Date Played": "20250104", "Play Duration Milliseconds": "43200000", "Track Description": "Apple Music 1"}),
            make_row(**{"Track Identifier": "t10", "Date Played": "20250104", "Track Description": "Beats 1"}),
            make_row(**{"Track Identifier": "t11", "Date Played": "20250104", "Media type": "VIDEO"}),
            make_row(**{"Track Identifier": "t12", "Date Played": "20250230"}),
            make_row(**{"Track Identifier": "t13", "Play Count": "-1"}),
            make_row(**{"Track Identifier": "t14", "Play Duration Milliseconds": "abc"}),
        ]
        payload, stats = self.build(rows)

        self.assertEqual(payload["schemaVersion"], 1)
        self.assertEqual(payload["through"], "2025-02-02")
        self.assertEqual(
            payload["songs"],
            [
                {
                    "id": "t4",
                    "title": "A - B - C",
                    "artist": None,
                    "months": [
                        {"month": "2025-02", "plays": 0, "skips": 2, "milliseconds": 0}
                    ],
                },
                {
                    "id": "t1",
                    "title": "Song One",
                    "artist": "Alpha",
                    "months": [
                        {"month": "2025-01", "plays": 5, "skips": 1, "milliseconds": 4200},
                        {"month": "2025-02", "plays": 1, "skips": 2, "milliseconds": 400},
                    ],
                },
                {
                    "id": "t2",
                    "title": "Song Two",
                    "artist": "Beta",
                    "months": [
                        {"month": "2025-01", "plays": 1, "skips": 0, "milliseconds": 500}
                    ],
                },
                {
                    "id": "t3",
                    "title": "Untitled Label",
                    "artist": None,
                    "months": [
                        {"month": "2025-02", "plays": 4, "skips": 1, "milliseconds": 900}
                    ],
                },
            ],
        )

        self.assertEqual(stats["rowsScanned"], 12)
        self.assertEqual(stats["audioRows"], 11)
        self.assertEqual(stats["radioRowsExcluded"], 2)
        self.assertEqual(stats["nonAudioRowsExcluded"], 1)
        self.assertEqual(stats["invalidDateRowsExcluded"], 1)
        self.assertEqual(stats["invalidCounterRowsExcluded"], 2)
        self.assertEqual(stats["includedRows"], 6)
        self.assertEqual(stats["songs"], 4)
        self.assertEqual(stats["months"], 5)
        self.assertEqual(stats["nullArtistSongs"], 2)

    def test_colliding_ids_and_missing_id_are_excluded(self) -> None:
        rows = [
            make_row(**{"Track Identifier": "same", "Track Description": "Alpha - Song A", "Play Count": "2"}),
            make_row(**{"Track Identifier": "same", "Date Played": "20250103", "Track Description": "Beta - Song B", "Play Count": "3"}),
            make_row(**{"Track Identifier": "", "Track Description": "Solo - Tune"}),
            make_row(**{"Track Identifier": "   ", "Track Description": "Other - Tune"}),
            make_row(**{"Track Identifier": "ok", "Track Description": "Gamma - Kept"}),
        ]
        payload, stats = self.build(rows)
        self.assertEqual(
            payload["songs"],
            [
                {
                    "id": "ok",
                    "title": "Kept",
                    "artist": "Gamma",
                    "months": [
                        {"month": "2025-01", "plays": 1, "skips": 0, "milliseconds": 1000}
                    ],
                }
            ],
        )
        self.assertEqual(stats["collidingTrackIds"], 1)
        self.assertEqual(stats["excludedCollidingRows"], 2)
        self.assertEqual(stats["excludedMissingIdRows"], 2)
        self.assertEqual(stats["songs"], 1)

    def test_export_is_atomic_and_cli_prints_only_aggregates(self) -> None:
        csv_path = write_csv(self.root / "export" / "nested" / song_explorer.CSV_NAME, [
            make_row(**{"Track Identifier": "t1", "Track Description": "Secret Artist - Secret Song"})
        ])
        output = self.root / "out" / "songs.json"
        destination, stats = song_explorer.export_songs(csv_path, output)
        self.assertEqual(destination, output)
        data = json.loads(output.read_text(encoding="utf-8"))
        self.assertEqual(data["songs"][0]["title"], "Secret Song")
        self.assertEqual([p.name for p in output.parent.iterdir()], ["songs.json"])

        stdout = io.StringIO()
        with contextlib.redirect_stdout(stdout):
            code = song_explorer.main(["--input", str(csv_path), "--output", str(output)])
        self.assertEqual(code, 0)
        summary = stdout.getvalue()
        self.assertIn("song_explorer:", summary)
        self.assertIn("songs=1", summary)
        self.assertNotIn("Secret", summary)
        self.assertNotIn("t1", summary)
        self.assertEqual(stats["songs"], 1)

    def test_preloaded_daily_rows_and_dataframe_match_csv(self) -> None:
        rows = [
            make_row(**{"Track Identifier": "t1", "Date Played": "20250102", "Play Count": "2", "Skip Count": "1", "Play Duration Milliseconds": "1200", "Track Description": " Alpha   -  Song One "}),
            make_row(**{"Track Identifier": "t1", "Date Played": "20250201", "Play Count": "1", "Skip Count": "0", "Play Duration Milliseconds": "400", "Track Description": "Alpha - Song One"}),
            make_row(**{"Track Identifier": "t2", "Track Description": "Beta - Song Two"}),
            make_row(**{"Track Identifier": "bad", "Track Description": "Alpha - A"}),
            make_row(**{"Track Identifier": "bad", "Date Played": "20250103", "Track Description": "Beta - B"}),
        ]
        csv_path = write_csv(self.root / "export" / song_explorer.CSV_NAME, rows)
        expected_payload, expected_stats = song_explorer.build_songs(csv_path)
        with csv_path.open("r", encoding="utf-8-sig", newline="") as handle:
            loaded_rows = list(csv.DictReader(handle))

        missing_input = self.root / "does-not-exist"
        payload, stats = song_explorer.build_songs(
            missing_input, daily_rows=loaded_rows
        )
        self.assertEqual(payload, expected_payload)
        self.assertEqual(stats, expected_stats)

        try:
            import polars as pl
        except ImportError:  # pragma: no cover - dependency is part of the project
            self.skipTest("polars unavailable")
        dataframe = pl.read_csv(csv_path, infer_schema=False)
        payload_df, stats_df = song_explorer.build_songs(
            missing_input, daily_tracks_df=dataframe
        )
        self.assertEqual(payload_df, expected_payload)
        self.assertEqual(stats_df, expected_stats)

        with self.assertRaises(song_explorer.SongExplorerError):
            song_explorer.build_songs(
                missing_input, daily_rows=[{"Track Identifier": "t1"}]
            )

    def test_errors_are_aggregate_only(self) -> None:
        with self.assertRaises(song_explorer.SongExplorerError):
            song_explorer.build_songs(self.root / "missing")
        empty_csv = write_csv(self.root / "empty.csv", [])
        with self.assertRaises(song_explorer.SongExplorerError):
            song_explorer.build_songs(empty_csv)
        bad_csv = write_csv(self.root / "bad.csv", [{"Track Identifier": "t1"}])
        with self.assertRaises(song_explorer.SongExplorerError):
            song_explorer.build_songs(bad_csv)

    def test_stage_cache_key_invalidates_when_itunes_cache_added_or_updated(
        self,
    ) -> None:
        import os
        from unittest import mock

        export_dir = self.root / "export"
        write_csv(
            export_dir / song_explorer.CSV_NAME,
            [
                make_row(
                    **{
                        "Track Identifier": "7007",
                        "Track Description": "Alpha - Remote Cut",
                    }
                )
            ],
        )
        itunes_path = self.root / "itunes-cache.json"
        cache_dir = self.root / "cache"
        env = {"AM_STATS_EXPORT_CACHE": str(cache_dir)}

        def write_itunes(album_name: str) -> None:
            payload = {
                "schemaVersion": 1,
                "provider": "itunes-lookup",
                "entries": {
                    "itunes-lookup:us:7007": {
                        "provider": "itunes-lookup",
                        "scope": "us",
                        "catalogId": "7007",
                        "status": "ok",
                        "attributes": {
                            "trackId": "7007",
                            "trackName": "Remote Cut",
                            "artistName": "Alpha",
                            "collectionName": album_name,
                            "primaryGenreName": "Electronic",
                            "trackTimeMillis": 180000,
                            "country": "USA",
                            "kind": "song",
                        },
                    }
                },
            }
            itunes_path.write_text(json.dumps(payload), encoding="utf-8")

        with mock.patch.dict(os.environ, env, clear=False):
            first = song_explorer.run_pipeline_stage(
                export_dir,
                self.root / "out1.json",
                write_json=False,
            )
            self.assertEqual(first["exit_code"], 0)
            self.assertFalse(first["cached"])
            self.assertEqual(
                first["payload"]["songs"][0]["identityStatus"], "unresolved"
            )
            self.assertIsNone(first["payload"]["songs"][0]["catalogID"])

            write_itunes("Remote Album V1")
            second = song_explorer.run_pipeline_stage(
                export_dir,
                self.root / "out2.json",
                itunes_cache=itunes_path,
                write_json=False,
            )
            self.assertEqual(second["exit_code"], 0)
            self.assertFalse(second["cached"])
            row2 = second["payload"]["songs"][0]
            self.assertEqual(row2["identityStatus"], "probable")
            self.assertEqual(row2["albumTitle"], "Remote Album V1")
            self.assertEqual(row2["catalogID"], "7007")
            self.assertEqual(row2["metadataSource"], "itunes_lookup_us")

            # Identical supplemental file hits stage cache cleanly.
            second_warm = song_explorer.run_pipeline_stage(
                export_dir,
                self.root / "out2b.json",
                itunes_cache=itunes_path,
                write_json=False,
            )
            self.assertTrue(second_warm["cached"])

            # Updating supplemental cache invalidates the songs stage cache key.
            write_itunes("Remote Album V2 Updated")
            third = song_explorer.run_pipeline_stage(
                export_dir,
                self.root / "out3.json",
                itunes_cache=itunes_path,
                write_json=False,
            )
            self.assertEqual(third["exit_code"], 0)
            self.assertFalse(third["cached"])
            self.assertEqual(
                third["payload"]["songs"][0]["albumTitle"],
                "Remote Album V2 Updated",
            )


if __name__ == "__main__":
    unittest.main()
