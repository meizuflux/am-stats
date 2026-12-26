import contextlib
import io
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import duckdb

from amstats.reports import library_insights as library
from amstats.storage import duckdb_eras, duckdb_library, duckdb_replay
from tests.test_duckdb_eras import empty_report
from tests.test_duckdb_replay import make_report
from tests.test_library_insights import build_fixture


class StagedLibraryTests(unittest.TestCase):
    def test_cold_warm_repeat_and_rollback(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.ExitStack() as stack:
            root = Path(tmp)
            source = build_fixture(root)
            stack.enter_context(patch.dict(os.environ, {"AM_STATS_EXPORT_CACHE": str(root / "cache")}))
            os.environ.pop("AM_STATS_EXPORT_CACHE_REFRESH", None)
            stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            for run in ("cold", "warm"):
                directory = root / run
                directory.mkdir()
                database = directory / "listening.duckdb"
                output = directory / "library_insights.json"
                with duckdb.connect(str(database)) as con:
                    con.execute("CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR)")
                    con.execute("INSERT INTO metadata VALUES ('schema_version','1')")
                    duckdb_replay.write_replay(con, make_report())
                    duckdb_eras.write_eras(con, empty_report())
                    previous = con.execute("SELECT * FROM replay_metadata CROSS JOIN eras_report").fetchall()
                if run == "warm":
                    stack.enter_context(patch.object(library, "build_insights", side_effect=AssertionError("cache miss")))
                args = ["--input", str(source), "--output", str(output), "--staged-database", str(database)]
                self.assertEqual(library.main(args), 0)
                report = json.loads(output.read_bytes())
                with duckdb.connect(str(database), read_only=True) as con:
                    self.assertEqual(con.execute("SELECT tracks FROM library_summary").fetchone(),
                                     (report["summary"]["tracks"],))
                    self.assertEqual(con.execute(
                        "SELECT month, count FROM library_additions_monthly WHERE entity='tracks' ORDER BY position"
                    ).fetchall(), [(p["month"], p["count"]) for p in report["additions"]["tracksByMonth"]])
                    self.assertEqual(con.execute(
                        "SELECT month, cumulative_tracks FROM library_growth_monthly ORDER BY position"
                    ).fetchall(), [(p["month"], p["cumulativeTracks"])
                                   for p in report["extended"]["growth"]["cumulativeByMonth"]])
                    self.assertEqual(con.execute(
                        "SELECT * FROM replay_metadata CROSS JOIN eras_report").fetchall(), previous)

            self.assertEqual(library.main(args), 0)

            def fail(con, payload):
                con.execute("DROP TABLE library_summary")
                raise RuntimeError("synthetic failure")

            with patch.object(duckdb_library, "write_library", fail), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(library.main(args), 1)
            with duckdb.connect(str(database), read_only=True) as con:
                self.assertEqual(con.execute("SELECT tracks FROM library_summary").fetchall(),
                                 [(report["summary"]["tracks"],)])
                self.assertEqual(con.execute("SELECT * FROM replay_metadata CROSS JOIN eras_report").fetchall(), previous)
