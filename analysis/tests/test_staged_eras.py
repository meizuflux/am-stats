import contextlib
import io
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import duckdb

from amstats.reports import eras
from amstats.storage import duckdb_eras, duckdb_replay
from tests.test_duckdb_eras import read_report
from tests.test_duckdb_replay import make_report
from tests.test_eras import synthetic_export


class StagedErasTests(unittest.TestCase):
    def test_fresh_cached_and_rollback(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.ExitStack() as stack:
            root = Path(tmp)
            stack.enter_context(patch.dict(os.environ, {"AM_STATS_EXPORT_CACHE": str(root / "cache")}))
            os.environ.pop("AM_STATS_EXPORT_CACHE_REFRESH", None)
            stack.enter_context(patch.object(eras.events.dashboard, "locate_activity_dir", return_value=root))
            stack.enter_context(patch.object(eras.event_cache, "load_events", return_value=synthetic_export(12, 16)))
            stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            for run in ("cold", "warm"):
                folder = root / run
                folder.mkdir()
                database = folder / "listening.duckdb"
                with duckdb.connect(str(database)) as con:
                    con.execute("CREATE TABLE metadata AS SELECT 'schema_version' AS key, '1' AS value")
                    duckdb_replay.write_replay(con, make_report())
                    prior = con.execute("SELECT * FROM replay_periods ORDER BY period_key").fetchall()
                if run == "warm":
                    stack.enter_context(patch.object(eras, "run_analysis", side_effect=AssertionError("cache miss")))
                args = ["--input", str(root), "--output-prefix", str(folder / "eras"),
                        "--staged-database", str(database), "--skip-sensitivity"]
                self.assertEqual(eras.main(args), 0)
                expected = json.loads((folder / "eras.json").read_bytes())
                with duckdb.connect(str(database), read_only=True) as con:
                    self.assertEqual(read_report(con), expected)
                    self.assertEqual(con.execute("SELECT * FROM replay_periods ORDER BY period_key").fetchall(), prior)

            def fail(con, report):
                con.execute("DROP TABLE eras_report")
                raise RuntimeError("synthetic rollback")

            with patch.object(duckdb_eras, "write_eras", fail), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(eras.main(args), 2)
            with duckdb.connect(str(database), read_only=True) as con:
                self.assertEqual(read_report(con), expected)
                self.assertEqual(con.execute("SELECT * FROM replay_periods ORDER BY period_key").fetchall(), prior)
