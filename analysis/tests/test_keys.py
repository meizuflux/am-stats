"""Bulk key checks must reject what the declared schema would reject."""
import unittest

import duckdb

from amstats.storage import facts, keys
from amstats.storage.duckdb_bulk import insert_columns


class KeyTests(unittest.TestCase):
    def setUp(self):
        self.db = duckdb.connect()
        self.addCleanup(self.db.close)
        keys.create(self.db, facts.BULK)
        self.db.execute("""
            INSERT INTO sources VALUES (1, 'tracks', 0, 'available', 'snapshot', NULL, NULL, 2);
            INSERT INTO source_rows SELECT i, 1, i, 0, 'included', NULL FROM range(1, 4) t(i);
            INSERT INTO artists VALUES (1, 1, NULL, 'A', 'a');
            INSERT INTO tracks(track_id, source_row, recording_status, recording_reason)
            VALUES (2, 2, 'unresolved', 'x');
            INSERT INTO track_artists VALUES (2, 1, 1, 'A', 'primary'), (2, 2, NULL, 'B', 'featured');
        """)

    def rejects(self, sql, message):
        keys.check(self.db, facts.BULK)
        self.db.execute(sql)
        with self.assertRaisesRegex(ValueError, message):
            keys.check(self.db, facts.BULK)

    def test_duplicate_primary_key(self):
        self.rejects("INSERT INTO track_artists VALUES (2, 1, 1, 'A', 'primary')",
                     r"PRIMARY KEY violated: track_artists\(track_id, credit_no\)")

    def test_duplicate_unique_key(self):
        self.rejects("INSERT INTO source_rows VALUES (9, 1, 1, 0, 'included', NULL)",
                     r"UNIQUE violated: source_rows")

    def test_dangling_reference(self):
        self.rejects("UPDATE track_artists SET artist_id=99 WHERE credit_no=1",
                     r"FOREIGN KEY violated: track_artists\(artist_id\)")

    def test_every_declared_key_is_enforced_or_checked(self):
        with duckdb.connect() as full:
            full.execute(keys.SCHEMA.read_text())
            count = """SELECT count(*) FROM duckdb_constraints()
                       WHERE constraint_type IN ('PRIMARY KEY', 'UNIQUE', 'FOREIGN KEY')"""
            declared = full.execute(count).fetchone()[0]
            other = """SELECT table_name, constraint_type, constraint_text FROM duckdb_constraints()
                       WHERE constraint_type IN ('CHECK', 'NOT NULL') ORDER BY ALL"""
            self.assertEqual(self.db.execute(other).fetchall(), full.execute(other).fetchall())
        self.assertEqual(self.db.execute(count).fetchone()[0] + len(keys.rules(facts.BULK)), declared)

    def test_check_constraints_stay_inline(self):
        with self.assertRaises(duckdb.ConstraintException):
            self.db.execute("INSERT INTO track_artists VALUES (2, 3, NULL, NULL, 'x')")

    def test_insert_columns_maps_names_and_rejects_unknown(self):
        insert_columns(self.db, "artists", ("name_key", "artist_id", "source_row", "name"),
                       [("b", 7, 3, "B")] * 1)
        self.assertEqual(self.db.execute("SELECT * FROM artists WHERE artist_id=7").fetchone(),
                         (7, 3, None, "B", "b"))
        with self.assertRaisesRegex(ValueError, "Unknown artists columns"):
            insert_columns(self.db, "artists", ("nope",), [])


if __name__ == "__main__":
    unittest.main()
