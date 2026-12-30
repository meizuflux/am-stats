import tempfile
import unittest
from pathlib import Path

import duckdb

from amstats.storage import export_cache, staged_reports


class StagedReportsTests(unittest.TestCase):
    def test_insert_reports_on_connection_transaction_and_schema_guard(self):
        with tempfile.TemporaryDirectory() as tmp:
            database = Path(tmp) / "listening.duckdb"
            with duckdb.connect(str(database)) as con:
                con.execute("CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR)")
                con.execute("INSERT INTO metadata VALUES ('schema_version', '2')")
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
                con.execute("UPDATE metadata SET value = '1' WHERE key = 'schema_version'")
                with self.assertRaises(ValueError):
                    staged_reports.insert_report_on_connection(con, {}, write_first)
