#!/usr/bin/env python3
"""Focused synthetic tests for DuckDB Songs catalog and monthly tables."""

from __future__ import annotations

import datetime as dt
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.metrics import song_explorer  # noqa: E402
from amstats.storage import duckdb_songs  # noqa: E402
from tests import test_song_explorer  # noqa: E402

try:
    import duckdb
except ImportError:  # pragma: no cover - dependency is declared in pyproject
    duckdb = None


def make_report() -> dict:
    return {
        "schemaVersion": 1,
        "through": "2025-02-02",
        "songs": [
            {
                "id": "t3",
                "title": "Untitled Label",
                "artist": None,
                "months": [
                    {"month": "2025-02", "plays": 4, "skips": 1, "milliseconds": 900},
                ],
            },
            {
                "id": "t2",
                "title": "Song Two",
                "artist": "Beta",
                "months": [
                    {"month": "2025-01", "plays": 1, "skips": 0, "milliseconds": 500},
                ],
            },
            {
                "id": "t1",
                "title": "Song One",
                "artist": "Alpha",
                "months": [
                    {"month": "2025-01", "plays": 5, "skips": 1, "milliseconds": 4200},
                    {"month": "2025-02", "plays": 0, "skips": 2, "milliseconds": 0},
                ],
            },
            {
                "id": "t4",
                "title": "Quiet",
                "artist": "Gamma",
                "months": [],
            },
        ],
    }


@unittest.skipIf(duckdb is None, "duckdb dependency missing")
class DuckDbSongsTests(unittest.TestCase):
    def setUp(self):
        self.con = duckdb.connect()
        self.addCleanup(self.con.close)

    def rows(self, sql):
        return self.con.execute(sql).fetchall()

    def counts(self):
        """Count rows in each Songs table."""
        return tuple(
            self.rows(f"SELECT COUNT(*) FROM {table}")[0][0]
            for table in ("songs_metadata", "songs_catalog", "songs_monthly")
        )

    def test_typed_tables_source_parity_order_ids_and_unrelated_tables(self):
        self.con.execute("CREATE TABLE keep_me (id INTEGER)")
        self.con.execute("INSERT INTO keep_me VALUES (7)")
        report = make_report()
        duckdb_songs.write_songs(self.con, report)

        tables = [row[0] for row in self.rows(
            "SELECT table_name FROM information_schema.tables "
            "WHERE table_schema = 'main' ORDER BY table_name"
        )]
        self.assertEqual(
            tables, ["keep_me", "songs_catalog", "songs_metadata", "songs_monthly"]
        )
        types = dict(self.rows(
            "SELECT table_name || '.' || column_name, data_type "
            "FROM information_schema.columns WHERE table_name LIKE 'songs_%'"
        ))
        self.assertEqual(types["songs_metadata.schema_version"], "INTEGER")
        self.assertEqual(types["songs_metadata.through"], "DATE")
        self.assertEqual(types["songs_catalog.position"], "INTEGER")
        self.assertEqual(types["songs_catalog.artist"], "VARCHAR")
        self.assertEqual(types["songs_monthly.plays"], "BIGINT")
        self.assertEqual(types["songs_monthly.skips"], "BIGINT")
        self.assertEqual(types["songs_monthly.milliseconds"], "BIGINT")
        self.assertEqual(types["songs_monthly.position"], "INTEGER")
        self.assertTrue(set(types.values()).isdisjoint({"JSON", "BLOB"}))

        self.assertEqual(
            self.rows("SELECT id, schema_version, through FROM songs_metadata"),
            [(1, 1, dt.date(2025, 2, 2))],
        )
        self.assertEqual(
            self.rows(
                "SELECT id, position, title, artist FROM songs_catalog "
                "ORDER BY position"
            ),
            [
                (song["id"], position, song["title"], song["artist"])
                for position, song in enumerate(report["songs"])
            ],
        )
        self.assertEqual(
            self.rows(
                "SELECT c.id, m.position, m.month, m.plays, m.skips, "
                "m.milliseconds FROM songs_catalog c "
                "JOIN songs_monthly m ON m.song_id = c.id "
                "ORDER BY c.position, m.position"
            ),
            [
                (
                    song["id"], month_position, month["month"], month["plays"],
                    month["skips"], month["milliseconds"],
                )
                for song in report["songs"]
                for month_position, month in enumerate(song["months"])
            ],
        )
        # The unparseable label keeps NULL artist and the reported zero row stays.
        self.assertEqual(
            self.rows(
                "SELECT title, artist FROM songs_catalog WHERE id = 't3'"
            ),
            [("Untitled Label", None)],
        )
        self.assertEqual(
            self.rows(
                "SELECT plays, skips, milliseconds FROM songs_monthly "
                "WHERE song_id = 't1' AND month = '2025-02'"
            ),
            [(0, 2, 0)],
        )
        self.assertEqual(self.rows("SELECT id FROM keep_me"), [(7,)])

    def test_missing_versus_zero_coverage_and_empty_reports(self):
        duckdb_songs.write_songs(
            self.con, {"schemaVersion": 1, "through": None, "songs": []}
        )
        self.assertEqual(
            self.rows("SELECT id, schema_version, through FROM songs_metadata"),
            [(1, 1, None)],
        )
        self.assertEqual(self.counts(), (1, 0, 0))

        duckdb_songs.write_songs(self.con, make_report())
        rows = self.rows(
            "SELECT c.id, COUNT(m.song_id), SUM(m.plays), SUM(m.skips), "
            "SUM(m.milliseconds) FROM songs_catalog c "
            "LEFT JOIN songs_monthly m ON m.song_id = c.id "
            "GROUP BY c.id, c.position ORDER BY c.position"
        )
        self.assertEqual(rows, [
            ("t3", 1, 4, 1, 900),
            ("t2", 1, 1, 0, 500),
            ("t1", 2, 5, 3, 4200),
            # Absent months are no coverage, not synthesized zero counters.
            ("t4", 0, None, None, None),
        ])

    def test_repeated_writes_replace_only_songs_tables(self):
        self.con.execute("CREATE TABLE keep_me (id INTEGER)")
        self.con.execute("INSERT INTO keep_me VALUES (9)")
        report = make_report()
        duckdb_songs.write_songs(self.con, report)
        duckdb_songs.write_songs(self.con, report)
        self.assertEqual(self.counts(), (1, 4, 4))
        self.assertEqual(self.rows("SELECT id FROM keep_me"), [(9,)])

        duckdb_songs.write_songs(
            self.con, {"schemaVersion": 1, "through": "2025-02-02", "songs": []}
        )
        self.assertEqual(self.counts(), (1, 0, 0))
        self.assertEqual(self.rows("SELECT id FROM keep_me"), [(9,)])

        duckdb_songs.write_songs(self.con, report)
        self.assertEqual(self.counts(), (1, 4, 4))
        self.assertEqual(self.rows("SELECT id FROM keep_me"), [(9,)])

    def test_caller_owns_transaction_rollback_and_commit(self):
        self.con.execute("CREATE TABLE keep_me (id INTEGER)")
        self.con.execute("INSERT INTO keep_me VALUES (11)")
        self.con.execute("BEGIN TRANSACTION")
        duckdb_songs.write_songs(self.con, make_report())
        self.con.execute("INSERT INTO keep_me VALUES (12)")
        self.con.execute("ROLLBACK")
        self.assertEqual(
            self.rows(
                "SELECT COUNT(*) FROM information_schema.tables "
                "WHERE table_name LIKE 'songs_%'"
            ),
            [(0,)],
        )
        self.assertEqual(self.rows("SELECT id FROM keep_me ORDER BY id"), [(11,)])

        self.con.execute("BEGIN TRANSACTION")
        duckdb_songs.write_songs(self.con, make_report())
        self.con.execute("COMMIT")
        self.assertEqual(self.counts(), (1, 4, 4))
        self.assertEqual(self.rows("SELECT id FROM keep_me ORDER BY id"), [(11,)])

    def test_actual_song_explorer_report_contract_parity(self):
        rows = [
            test_song_explorer.make_row(**{
                "Track Identifier": " t1 ", "Date Played": "20250102",
                "Play Count": "2", "Skip Count": "1",
                "Play Duration Milliseconds": "1200",
                "Track Description": " Alpha   -  Song One ",
            }),
            test_song_explorer.make_row(**{
                "Track Identifier": "t1", "Date Played": "20250103",
                "Play Count": "3", "Skip Count": "0",
                "Play Duration Milliseconds": "3000",
                "Track Description": "Alpha - Song One",
            }),
            test_song_explorer.make_row(**{
                "Track Identifier": "t1", "Date Played": "20250201",
                "Play Count": "1", "Skip Count": "2",
                "Play Duration Milliseconds": "400",
                "Track Description": "Alpha - Song One",
            }),
            test_song_explorer.make_row(**{
                "Track Identifier": "t2", "Date Played": "20250115",
                "Play Count": "1", "Skip Count": "0",
                "Play Duration Milliseconds": "500",
                "Track Description": "Beta - Song Two",
            }),
            test_song_explorer.make_row(**{
                "Track Identifier": "t3", "Date Played": "20250202",
                "Play Count": "4", "Skip Count": "1",
                "Play Duration Milliseconds": "900",
                "Track Description": "Untitled Label",
            }),
            test_song_explorer.make_row(**{
                "Track Identifier": "t4", "Date Played": "20250202",
                "Play Count": "0", "Skip Count": "2",
                "Play Duration Milliseconds": "0",
                "Track Description": "A - B - C",
            }),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            csv_path = test_song_explorer.write_csv(
                Path(tmp) / "export" / song_explorer.CSV_NAME, rows
            )
            payload, _stats = song_explorer.build_songs(csv_path)
        report = json.loads(json.dumps(payload))
        self.assertTrue(report["songs"])

        self.con.execute("CREATE TABLE keep_me (id INTEGER)")
        self.con.execute("INSERT INTO keep_me VALUES (13)")
        duckdb_songs.write_songs(self.con, report)

        self.assertEqual(
            self.rows("SELECT id, schema_version, through FROM songs_metadata"),
            [(1, report["schemaVersion"],
              dt.date.fromisoformat(report["through"]))],
        )
        self.assertEqual(
            self.rows(
                "SELECT id, position, title, artist FROM songs_catalog "
                "ORDER BY position"
            ),
            [
                (song["id"], position, song["title"], song["artist"])
                for position, song in enumerate(report["songs"])
            ],
        )
        self.assertEqual(
            self.rows(
                "SELECT m.song_id, m.position, m.month, m.plays, m.skips, "
                "m.milliseconds FROM songs_monthly m "
                "JOIN songs_catalog c ON c.id = m.song_id "
                "ORDER BY c.position, m.position"
            ),
            [
                (
                    song["id"], month_position, month["month"], month["plays"],
                    month["skips"], month["milliseconds"],
                )
                for song in report["songs"]
                for month_position, month in enumerate(song["months"])
            ],
        )
        totals = self.rows(
            "SELECT song_id, SUM(plays), SUM(skips), SUM(milliseconds) "
            "FROM songs_monthly GROUP BY song_id ORDER BY song_id"
        )
        self.assertEqual(totals, [
            (
                song["id"],
                sum(month["plays"] for month in song["months"]),
                sum(month["skips"] for month in song["months"]),
                sum(month["milliseconds"] for month in song["months"]),
            )
            for song in sorted(report["songs"], key=lambda item: item["id"])
            if song["months"]
        ])
        self.assertEqual(
            self.rows("SELECT title, artist FROM songs_catalog WHERE id = 't4'"),
            [("A - B - C", None)],
        )
        self.assertEqual(self.rows("SELECT id FROM keep_me"), [(13,)])


if __name__ == "__main__":
    unittest.main()
