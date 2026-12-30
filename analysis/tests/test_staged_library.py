import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4

import duckdb

from amstats.reports import library_insights as library
from amstats.storage import duckdb_library, facts, staged_reports
from tests.test_library_insights import build_fixture


class StagedLibraryTests(unittest.TestCase):
    def test_repeat_and_rollback(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = build_fixture(root)
            database = root / "listening.duckdb"
            with duckdb.connect(str(database)) as con:
                facts.build(con, source, str(uuid4()), resolve=True, utc_end=True)
                con.execute("CHECKPOINT")
            for _ in range(2):
                staged_reports.insert_report(database, None, library.write_library_staged)
            with duckdb.connect(str(database), read_only=True) as con:
                report = library.build_insights(con)
                self.assertEqual(
                    con.execute("SELECT tracks FROM library_summary").fetchone(),
                    (report["summary"]["tracks"],),
                )
                self.assertEqual(
                    con.execute(
                        "SELECT value FROM metadata WHERE key = 'library_playback_available'"
                    ).fetchone(),
                    ("1",),
                )
                self.assertEqual(
                    con.execute(
                        "SELECT position, month FROM library_stream_months ORDER BY position"
                    ).fetchall(),
                    [
                        (index, point["month"])
                        for index, point in enumerate(
                            report["extended"]["growth"]["genreStreamgraph"]["months"]
                        )
                    ],
                )
                self.assertEqual(
                    con.execute(
                        "SELECT month, count FROM library_additions_monthly "
                        "WHERE entity='tracks' ORDER BY position"
                    ).fetchall(),
                    [(p["month"], p["count"]) for p in report["additions"]["tracksByMonth"]],
                )
                self.assertEqual(
                    con.execute(
                        "SELECT month, cumulative_tracks FROM library_growth_monthly ORDER BY position"
                    ).fetchall(),
                    [
                        (p["month"], p["cumulativeTracks"])
                        for p in report["extended"]["growth"]["cumulativeByMonth"]
                    ],
                )

            def fail(con, payload):
                con.execute("DROP TABLE library_summary")
                raise RuntimeError("synthetic failure")

            with patch.object(duckdb_library, "write_library", fail):
                with self.assertRaises(RuntimeError):
                    staged_reports.insert_report(database, None, library.write_library_staged)
            with duckdb.connect(str(database), read_only=True) as con:
                self.assertEqual(
                    con.execute("SELECT tracks FROM library_summary").fetchall(),
                    [(report["summary"]["tracks"],)],
                )
