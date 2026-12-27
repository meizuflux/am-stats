#!/usr/bin/env python3
"""Synthetic tests for DuckDB day detail/coverage and database-only core pipeline."""

from __future__ import annotations

import csv
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats import import_pipeline  # noqa: E402
from amstats.identity import reconcile  # noqa: E402
from amstats.reports import dashboard  # noqa: E402
from amstats.storage import duckdb_snapshot, export_cache  # noqa: E402
from amstats.storage import demo  # noqa: E402
from tests import test_duckdb_snapshot as snapshot_tests  # noqa: E402

try:
    import duckdb
except ImportError:  # pragma: no cover - dependency is declared in pyproject
    duckdb = None


@unittest.skipIf(duckdb is None, "duckdb dependency missing")
class DayDetailDatabaseTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_reconcile_day_detail_tables_match_days_payload(self) -> None:
        export = snapshot_tests.build_month_boundary_export(self.root / "export")
        out = self.root / "out"
        out.mkdir()
        days_path = out / "days.json"
        db_path = out / "listening.duckdb"
        reconcile.run_reconciliation(
            export,
            out / "reconciliation.json",
            dashboard_output_path=out / "dashboard.json",
            days_output_path=days_path,
            database_output_path=db_path,
        )
        payload = json.loads(days_path.read_text(encoding="utf-8"))
        expected_rows = [
            (
                date_iso,
                position,
                row.get("title"),
                row.get("album"),
                row.get("artist"),
                row.get("genre"),
                row.get("reason"),
                row["milliseconds"],
                row.get("plays"),
                row.get("skips"),
                row.get("playSource"),
            )
            for date_iso in sorted(payload["days"])
            for position, row in enumerate(payload["days"][date_iso])
        ]
        con = duckdb.connect(str(db_path), read_only=True)
        try:
            columns = con.execute(
                "SELECT column_name, data_type FROM information_schema.columns "
                "WHERE table_name = 'day_detail' ORDER BY ordinal_position"
            ).fetchall()
            self.assertEqual(
                columns,
                [
                    ("local_date", "VARCHAR"),
                    ("position", "BIGINT"),
                    ("title", "VARCHAR"),
                    ("album", "VARCHAR"),
                    ("artist", "VARCHAR"),
                    ("genre", "VARCHAR"),
                    ("reason", "VARCHAR"),
                    ("milliseconds", "BIGINT"),
                    ("plays", "BIGINT"),
                    ("skips", "BIGINT"),
                    ("play_source", "VARCHAR"),
                ],
            )
            rows = con.execute(
                "SELECT local_date, position, title, album, artist, genre, reason, "
                "milliseconds, plays, skips, play_source FROM day_detail "
                "ORDER BY local_date, position"
            ).fetchall()
            self.assertEqual(rows, expected_rows)
            self.assertEqual(
                con.execute(
                    "SELECT available, through, matched_day_rows, unmatched_day_rows, "
                    "ambiguous_keys, unavailable_reason FROM day_play_coverage"
                ).fetchall(),
                [(True, "2024-02-01", 2, 1, 1, None)],
            )
            self.assertEqual(
                con.execute(
                    "SELECT local_date, position, milliseconds, plays, skips, play_source "
                    "FROM day_detail ORDER BY local_date, position"
                ).fetchall(),
                [
                    ("2024-01-31", 0, 60000, 3, 1, "daily_tracks_exact"),
                    ("2024-02-01", 0, 20000, None, None, None),
                    ("2024-02-01", 1, 30000, 3, 0, "daily_tracks_exact"),
                ],
            )
        finally:
            con.close()

    def test_zero_plays_preserved_and_missing_daily_coverage_is_null(self) -> None:
        export = snapshot_tests.build_month_boundary_export(self.root / "export")
        daily = export / "Apple Music Activity" / dashboard.library.DAILY_TRACKS_CSV
        daily.write_text(
            "Track Identifier,Media type,Date Played,Play Count,Skip Count,Track Description\n"
            "t1,AUDIO,20240131,0,0,Artist A - Alpha Song\n",
            encoding="utf-8",
        )
        out = self.root / "zero"
        out.mkdir()
        reconcile.run_reconciliation(
            export,
            out / "reconciliation.json",
            dashboard_output_path=out / "dashboard.json",
            database_output_path=out / "listening.duckdb",
            write_json_reports=False,
        )
        con = duckdb.connect(str(out / "listening.duckdb"), read_only=True)
        try:
            self.assertEqual(
                con.execute(
                    "SELECT local_date, position, plays, skips, play_source "
                    "FROM day_detail ORDER BY local_date, position"
                ).fetchall(),
                [
                    ("2024-01-31", 0, 0, 0, "daily_tracks_exact"),
                    ("2024-02-01", 0, None, None, None),
                    ("2024-02-01", 1, None, None, None),
                ],
            )
            self.assertEqual(
                con.execute(
                    "SELECT available, through, matched_day_rows, unmatched_day_rows, "
                    "ambiguous_keys, unavailable_reason FROM day_play_coverage"
                ).fetchall(),
                [(True, "2024-01-31", 1, 2, 0, None)],
            )
        finally:
            con.close()

        daily.unlink()
        missing_out = self.root / "missing"
        missing_out.mkdir()
        reconcile.run_reconciliation(
            export,
            missing_out / "reconciliation.json",
            dashboard_output_path=missing_out / "dashboard.json",
            database_output_path=missing_out / "listening.duckdb",
            write_json_reports=False,
        )
        con = duckdb.connect(str(missing_out / "listening.duckdb"), read_only=True)
        try:
            self.assertEqual(
                con.execute(
                    "SELECT COUNT(*), COUNT(plays), COUNT(skips), COUNT(play_source) "
                    "FROM day_detail"
                ).fetchone(),
                (3, 0, 0, 0),
            )
            self.assertEqual(
                con.execute(
                    "SELECT available, through, matched_day_rows, unmatched_day_rows, "
                    "ambiguous_keys, unavailable_reason FROM day_play_coverage"
                ).fetchall(),
                [(False, None, 0, 3, 0, "missing_file")],
            )
        finally:
            con.close()

    def test_empty_snapshot_has_detail_tables_with_zero_coverage_rows(self) -> None:
        destination = self.root / "empty" / "listening.duckdb"
        builder = duckdb_snapshot.SnapshotDatabase(destination)
        builder.close()
        builder.publish()
        con = duckdb.connect(str(destination), read_only=True)
        try:
            self.assertEqual(con.execute("SELECT COUNT(*) FROM day_detail").fetchone(), (0,))
            self.assertEqual(
                con.execute("SELECT COUNT(*) FROM day_play_coverage").fetchone(), (0,)
            )
        finally:
            con.close()

    def test_unified_core_pipeline_writes_database_only_with_detail_tables(self) -> None:
        export = self.root / "demo-export"
        output = self.root / "gen"
        demo.generate_export(export, seed=7, scale="small")
        env = {
            export_cache.ENV_CACHE: str(self.root / "cache"),
        }
        with mock.patch.dict(os.environ, env, clear=False):
            os.environ.pop(export_cache.ENV_REFRESH, None)
            rc = import_pipeline.run_pipeline(
                input_path=export,
                output_dir=output,
                profile="core",
            )
        self.assertEqual(rc, 0)
        for omitted in (
            "dashboard.json",
            "dashboard-report.json",
            "days.json",
            "songs.json",
            "library_insights.json",
        ):
            self.assertFalse((output / omitted).exists(), omitted)
        self.assertTrue((output / "reconciliation.json").is_file())
        self.assertTrue((output / "listening.duckdb").is_file())
        con = duckdb.connect(str(output / "listening.duckdb"), read_only=True)
        try:
            tables = {
                row[0]
                for row in con.execute(
                    "SELECT table_name FROM information_schema.tables "
                    "WHERE table_schema = 'main'"
                ).fetchall()
            }
            for table in (
                "day_detail",
                "day_play_coverage",
                "songs_metadata",
                "songs_catalog",
                "songs_monthly",
                "library_summary",
                "library_listening_summary",
            ):
                self.assertIn(table, tables)
            detail_count, detail_ms = con.execute(
                "SELECT COUNT(*), CAST(SUM(milliseconds) AS BIGINT) FROM day_detail"
            ).fetchone()
            self.assertGreater(detail_count, 0)
            metadata = dict(con.execute("SELECT key, value FROM metadata").fetchall())
            self.assertEqual(str(detail_ms), metadata["activity_total_ms"])
            coverage = con.execute(
                "SELECT available, through, matched_day_rows, unmatched_day_rows, "
                "ambiguous_keys, unavailable_reason FROM day_play_coverage"
            ).fetchall()
            self.assertEqual(len(coverage), 1)
            self.assertTrue(coverage[0][0])
            self.assertEqual(coverage[0][2] + coverage[0][3], detail_count)
            self.assertGreater(
                con.execute("SELECT COUNT(*) FROM songs_catalog").fetchone()[0], 0
            )
            self.assertGreater(
                con.execute("SELECT tracks FROM library_summary").fetchone()[0], 0
            )
        finally:
            con.close()


if __name__ == "__main__":
    unittest.main()
