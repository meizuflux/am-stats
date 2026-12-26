import contextlib
import io
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import duckdb

from amstats.reports import replay
from amstats.storage import export_cache, staged_reports
from tests.test_replay import daily_row, write_fixture


class StagedReportsTests(unittest.TestCase):
    def test_cold_and_warm_generations_and_rollback(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            activity = write_fixture(root, daily=[
                daily_row(date="2024-05-02", duration="3000"),
                daily_row(date="2024-05-01", duration="2000"),
            ])
            for generation in ("cold", "warm"):
                directory = root / generation
                directory.mkdir()
                database = directory / "listening.duckdb"
                output = directory / "replay.json"
                with duckdb.connect(str(database)) as con:
                    con.execute("CREATE TABLE metadata AS SELECT 'schema_version' AS key, '1' AS value")
                with contextlib.ExitStack() as stack:
                    stack.enter_context(patch.dict(os.environ, {export_cache.ENV_CACHE: str(root / "cache")}))
                    stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
                    if generation == "warm":
                        stack.enter_context(patch.object(replay, "build_archive", side_effect=AssertionError))
                    self.assertEqual(replay.main([
                        "--input", str(activity), "--output", str(output),
                        "--staged-database", str(database),
                    ]), 0)
                archive = json.loads(output.read_text())
                with duckdb.connect(str(database), read_only=True) as con:
                    self.assertEqual(con.execute(
                        "SELECT period_key, date::VARCHAR, milliseconds, plays FROM replay_daily "
                        "ORDER BY period_key, position"
                    ).fetchall(), [
                        (p["key"], d["date"], d["milliseconds"], d["plays"])
                        for p in archive["periods"] for d in p["daily"]
                    ])
                    self.assertEqual(con.execute("SELECT through::VARCHAR FROM replay_metadata").fetchone(),
                                     (archive["through"],))

            def fail(con, report):
                con.execute("DROP TABLE replay_daily")
                raise RuntimeError("synthetic failure")

            with self.assertRaises(RuntimeError):
                staged_reports.insert_report(database, archive, fail)
            with duckdb.connect(str(database), read_only=True) as con:
                self.assertEqual(con.execute("SELECT count(*) FROM replay_daily").fetchone(), (4,))
            (directory / "manifest.json").write_text("{}")
            with self.assertRaises(ValueError):
                staged_reports.insert_report(database, archive, fail)

    def test_insert_reports_on_connection_transaction_and_schema_guard(self):
        with tempfile.TemporaryDirectory() as tmp:
            database = Path(tmp) / "listening.duckdb"
            with duckdb.connect(str(database)) as con:
                con.execute("CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR)")
                con.execute("INSERT INTO metadata VALUES ('schema_version', '1')")
                con.execute("CREATE TABLE first_table (id INTEGER)")
                con.execute("CREATE TABLE second_table (id INTEGER)")

            def write_first(con, report):
                con.execute("INSERT INTO first_table VALUES (1)")

            def failing_second(con, report):
                con.execute("INSERT INTO second_table VALUES (2)")
                raise RuntimeError("synthetic failure")

            with duckdb.connect(str(database)) as con:
                staged_reports.insert_reports(con, [({}, write_first), ({}, write_first)])
                self.assertEqual(
                    con.execute("SELECT COUNT(*) FROM first_table").fetchone(), (2,)
                )
                with self.assertRaises(RuntimeError):
                    staged_reports.insert_reports(
                        con, [({}, write_first), ({}, failing_second)]
                    )
                self.assertEqual(
                    con.execute("SELECT COUNT(*) FROM first_table").fetchone(), (2,)
                )
                self.assertEqual(
                    con.execute("SELECT COUNT(*) FROM second_table").fetchone(), (0,)
                )
                con.execute("UPDATE metadata SET value = '2' WHERE key = 'schema_version'")
                with self.assertRaises(ValueError):
                    staged_reports.insert_report_on_connection(con, {}, write_first)
