import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import duckdb

from amstats.reports import library_insights as library
from amstats.storage import duckdb_library, staged_reports
from tests.test_library_insights import build_fixture


class StagedLibraryTests(unittest.TestCase):
    def test_cold_warm_repeat_and_rollback(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = build_fixture(root)
            env_patch = patch.dict(os.environ, {"AM_STATS_EXPORT_CACHE": str(root / "cache")})
            env_patch.start()
            self.addCleanup(env_patch.stop)
            os.environ.pop("AM_STATS_EXPORT_CACHE_REFRESH", None)
            for run in ("cold", "warm"):
                directory = root / run
                directory.mkdir()
                database = directory / "listening.duckdb"
                output = directory / "library_insights.json"
                with duckdb.connect(str(database)) as con:
                    con.execute("CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR)")
                    con.execute("INSERT INTO metadata VALUES ('schema_version','2')")
                warm_patch = None
                if run == "warm":
                    warm_patch = patch.object(library, "build_insights", side_effect=AssertionError("cache miss"))
                    warm_patch.start()
                    self.addCleanup(warm_patch.stop)
                result = library.run_pipeline_stage(source, output)
                self.assertEqual(result["exit_code"], 0)
                staged_reports.insert_report(database, result["payload"], library.write_library_staged)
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

            result = library.run_pipeline_stage(source, output)
            self.assertEqual(result["exit_code"], 0)
            staged_reports.insert_report(database, result["payload"], library.write_library_staged)

            def fail(con, payload):
                con.execute("DROP TABLE library_summary")
                raise RuntimeError("synthetic failure")

            with patch.object(duckdb_library, "write_library", fail):
                with self.assertRaises(RuntimeError):
                    staged_reports.insert_report(database, result["payload"], library.write_library_staged)
            with duckdb.connect(str(database), read_only=True) as con:
                self.assertEqual(con.execute("SELECT tracks FROM library_summary").fetchall(),
                                 [(report["summary"]["tracks"],)])
