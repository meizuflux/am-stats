#!/usr/bin/env python3
"""Focused synthetic tests for DuckDB Replay summary and ranking tables."""

from __future__ import annotations

import datetime as dt
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.reports import replay as replay_report  # noqa: E402
from amstats.storage import duckdb_replay  # noqa: E402
from tests import test_replay  # noqa: E402

try:
    import duckdb
except ImportError:  # pragma: no cover - dependency is declared in pyproject
    duckdb = None


def rank(name, ms, plays, *, item_id=None, **extra):
    item = {"name": name, "milliseconds": ms, "plays": plays, **extra}
    if item_id is not None:
        item["id"] = item_id
    return item


def period(key, *, first, last, partial, albums, daily=None,
           streak_start="2024-05-02", streak_end="2024-05-03"):
    return {
        "key": key, "firstDay": first, "lastDay": last, "partial": partial,
        "milliseconds": 90000, "plays": 7, "skips": 2, "activeDays": 4,
        "artistCount": 2, "songCount": 3,
        "streakDays": 2 if streak_start else 0,
        "streakStart": streak_start, "streakEnd": streak_end,
        "genreMilliseconds": 80000,
        "artists": [rank("Zeta", 60000, 4, item_id="artist-z"), rank("Alpha", 30000, 3)],
        "songs": [rank("Song B", 50000, 5, item_id="song-b"), rank("Song A", 40000, 2)],
        "albums": albums,
        "genres": [rank("Pop", 70000, 6, item_id="genre-pop"), rank("Rock", 10000, 1)],
        "daily": daily if daily is not None else [
            {"date": first, "milliseconds": 90000, "plays": 7}
        ],
    }


def make_report():
    return {
        "schemaVersion": 1, "through": "2024-05-31",
        "periods": [
            period(
                "2024", first="2024-01-01", last="2024-05-31", partial=False,
                albums=[
                    rank("Album B", 50000, None, item_id="album-b",
                         albumContextMilliseconds=40000, unknownContextMilliseconds=0),
                    rank("Album A", 20000, None,
                         albumContextMilliseconds=None, unknownContextMilliseconds=None),
                ],
                daily=[
                    {"date": "2024-01-01", "milliseconds": 10000, "plays": 1},
                    {"date": "2024-05-31", "milliseconds": 80000, "plays": 6},
                ],
            ),
            period(
                "2024-05", first="2024-05-02", last="2024-05-31", partial=True,
                albums=[
                    rank("Album C", 30000, None, albumContextMilliseconds=10000,
                         unknownContextMilliseconds=5000),
                ],
                daily=[
                    {"date": "2024-05-02", "milliseconds": 30000, "plays": 2},
                    {"date": "2024-05-31", "milliseconds": 60000, "plays": 5},
                ],
                streak_start=None, streak_end=None,
            ),
        ],
    }


@unittest.skipIf(duckdb is None, "duckdb dependency missing")
class DuckDbReplayTests(unittest.TestCase):
    def setUp(self):
        self.con = duckdb.connect()
        self.addCleanup(self.con.close)

    def count(self, table):
        return self.con.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]

    def test_typed_tables_source_parity_ordering_and_ids(self):
        self.con.execute("CREATE TABLE keep_me (id INTEGER)")
        self.con.execute("INSERT INTO keep_me VALUES (7)")
        report = make_report()
        duckdb_replay.write_replay(self.con, report)
        tables = [row[0] for row in self.con.execute(
            "SELECT table_name FROM information_schema.tables "
            "WHERE table_schema = 'main' ORDER BY table_name"
        ).fetchall()]
        self.assertEqual(tables, [
            "keep_me", "replay_album_rankings", "replay_artist_rankings",
            "replay_daily", "replay_genre_rankings", "replay_metadata",
            "replay_periods", "replay_song_rankings",
        ])
        types = dict(self.con.execute(
            "SELECT table_name || '.' || column_name, data_type "
            "FROM information_schema.columns WHERE table_name LIKE 'replay_%'"
        ).fetchall())
        self.assertEqual(types["replay_metadata.schema_version"], "INTEGER")
        self.assertEqual(types["replay_metadata.through"], "DATE")
        self.assertEqual(types["replay_daily.date"], "DATE")
        self.assertEqual(types["replay_daily.milliseconds"], "BIGINT")
        self.assertEqual(types["replay_daily.position"], "INTEGER")
        self.assertEqual(types["replay_periods.first_day"], "DATE")
        self.assertEqual(types["replay_periods.partial"], "BOOLEAN")
        self.assertEqual(types["replay_periods.milliseconds"], "BIGINT")
        self.assertEqual(types["replay_album_rankings.plays"], "BIGINT")
        self.assertEqual(types["replay_artist_rankings.position"], "INTEGER")
        self.assertTrue(set(types.values()).isdisjoint({"JSON", "BLOB"}))

        self.assertEqual(
            self.con.execute(
                "SELECT schema_version, through FROM replay_metadata"
            ).fetchall(),
            [(1, dt.date(2024, 5, 31))],
        )

        self.assertEqual(
            self.con.execute(
                "SELECT * FROM replay_periods ORDER BY period_key"
            ).fetchall(),
            [
                (
                    "2024", dt.date(2024, 1, 1), dt.date(2024, 5, 31),
                    False, 90000, 7, 2, 4, 2, 3, 2,
                    dt.date(2024, 5, 2), dt.date(2024, 5, 3), 80000,
                ),
                (
                    "2024-05", dt.date(2024, 5, 2), dt.date(2024, 5, 31),
                    True, 90000, 7, 2, 4, 2, 3, 0, None, None, 80000,
                ),
            ],
        )
        self.assertEqual(
            self.con.execute(
                "SELECT period_key, position, date, milliseconds, plays "
                "FROM replay_daily ORDER BY period_key, position"
            ).fetchall(),
            [
                ("2024", 1, dt.date(2024, 1, 1), 10000, 1),
                ("2024", 2, dt.date(2024, 5, 31), 80000, 6),
                ("2024-05", 1, dt.date(2024, 5, 2), 30000, 2),
                ("2024-05", 2, dt.date(2024, 5, 31), 60000, 5),
            ],
        )
        for field, table in (
            ("artists", "replay_artist_rankings"),
            ("songs", "replay_song_rankings"),
            ("genres", "replay_genre_rankings"),
        ):
            rows = self.con.execute(
                f"SELECT period_key, position, item_id, name, milliseconds, plays "
                f"FROM {table} ORDER BY period_key, position"
            ).fetchall()
            expected = [
                (period["key"], index, item.get("id"), item["name"],
                 item["milliseconds"], item["plays"])
                for period in report["periods"]
                for index, item in enumerate(period[field], 1)
            ]
            self.assertEqual(rows, expected)
        self.assertEqual(
            self.con.execute(
                "SELECT period_key, position, item_id, name, milliseconds, plays, "
                "album_context_milliseconds, unknown_context_milliseconds "
                "FROM replay_album_rankings ORDER BY period_key, position"
            ).fetchall(),
            [
                ("2024", 1, "album-b", "Album B", 50000, None, 40000, 0),
                ("2024", 2, None, "Album A", 20000, None, None, None),
                ("2024-05", 1, None, "Album C", 30000, None, 10000, 5000),
            ],
        )
        self.assertEqual(self.con.execute("SELECT id FROM keep_me").fetchall(), [(7,)])

    def test_empty_and_repeated_writes_replace_only_replay_tables(self):
        self.con.execute("CREATE TABLE keep_me (id INTEGER)")
        self.con.execute("INSERT INTO keep_me VALUES (9)")
        report = make_report()
        duckdb_replay.write_replay(self.con, report)
        duckdb_replay.write_replay(self.con, report)
        counts = tuple(self.count(table) for table in (
            "replay_metadata", "replay_periods", "replay_daily",
            "replay_artist_rankings", "replay_song_rankings",
            "replay_album_rankings", "replay_genre_rankings",
        ))
        self.assertEqual(counts, (1, 2, 4, 4, 4, 3, 4))
        self.assertEqual(self.con.execute("SELECT id FROM keep_me").fetchall(), [(9,)])
        duckdb_replay.write_replay(
            self.con, {"schemaVersion": 1, "through": None, "periods": []}
        )
        counts = tuple(self.count(table) for table in (
            "replay_metadata", "replay_periods", "replay_daily",
            "replay_artist_rankings", "replay_song_rankings",
            "replay_album_rankings", "replay_genre_rankings",
        ))
        self.assertEqual(counts, (1, 0, 0, 0, 0, 0, 0))
        self.assertEqual(
            self.con.execute(
                "SELECT schema_version, through FROM replay_metadata"
            ).fetchall(),
            [(1, None)],
        )
        self.assertEqual(self.con.execute("SELECT id FROM keep_me").fetchall(), [(9,)])
        duckdb_replay.write_replay(self.con, report)
        self.assertEqual(
            (
                self.count("replay_metadata"), self.count("replay_periods"),
                self.count("replay_daily"),
            ),
            (1, 2, 4),
        )

    def test_caller_owns_transaction(self):
        self.con.execute("CREATE TABLE keep_me (id INTEGER)")
        self.con.execute("INSERT INTO keep_me VALUES (11)")
        self.con.execute("BEGIN TRANSACTION")
        duckdb_replay.write_replay(self.con, make_report())
        self.con.execute("ROLLBACK")
        self.assertEqual(
            self.con.execute(
                "SELECT COUNT(*) FROM information_schema.tables "
                "WHERE table_name LIKE 'replay_%'"
            ).fetchone()[0],
            0,
        )
        self.assertEqual(
            self.con.execute("SELECT id FROM keep_me").fetchall(), [(11,)]
        )
        self.con.execute("BEGIN TRANSACTION")
        duckdb_replay.write_replay(self.con, make_report())
        self.con.execute("COMMIT")
        self.assertEqual(
            (
                self.count("replay_metadata"), self.count("replay_periods"),
                self.count("replay_daily"),
            ),
            (1, 2, 4),
        )

    def test_actual_replay_report_contract_parity(self):
        daily = [
            test_replay.daily_row(
                track_id="t1", date="2024-01-31", duration="1000", plays="2",
                skips="1", description="Artist A - Song A",
            ),
            test_replay.daily_row(
                track_id="t2", date="2024-02-01", duration="4000", plays="3",
                skips="0", description="Artist B - Song B",
            ),
        ]
        tracks = [
            test_replay.make_track(apple_id="t1", artist="Artist A", genre="Pop"),
            test_replay.make_track(apple_id="t2", artist="Artist B", genre="Rock"),
        ]
        play = [test_replay.play_row(
            timestamp="2024-02-01T12:00:00Z", duration="5000",
            album="Album A", song="Song A",
        )]
        with tempfile.TemporaryDirectory() as tmp:
            activity = test_replay.write_fixture(
                Path(tmp), tracks=tracks, daily=daily, play=play
            )
            report = replay_report.build_archive(activity)
        self.con.execute("CREATE TABLE keep_me (id INTEGER)")
        self.con.execute("INSERT INTO keep_me VALUES (13)")
        duckdb_replay.write_replay(self.con, report)
        self.assertEqual(
            self.con.execute(
                "SELECT schema_version, through FROM replay_metadata"
            ).fetchall(),
            [(report["schemaVersion"], dt.date.fromisoformat(report["through"]))],
        )
        self.assertEqual(
            self.con.execute(
                "SELECT period_key, first_day, last_day, partial, milliseconds, "
                "plays, skips, active_days, artist_count, song_count, streak_days, "
                "streak_start, streak_end, genre_milliseconds "
                "FROM replay_periods ORDER BY period_key"
            ).fetchall(),
            [
                (
                    p["key"], dt.date.fromisoformat(p["firstDay"]),
                    dt.date.fromisoformat(p["lastDay"]), p["partial"],
                    p["milliseconds"], p["plays"], p["skips"], p["activeDays"],
                    p["artistCount"], p["songCount"], p["streakDays"],
                    None if p["streakStart"] is None else dt.date.fromisoformat(p["streakStart"]),
                    None if p["streakEnd"] is None else dt.date.fromisoformat(p["streakEnd"]),
                    p["genreMilliseconds"],
                )
                for p in report["periods"]
            ],
        )
        daily_rows = self.con.execute(
            "SELECT period_key, position, date, milliseconds, plays "
            "FROM replay_daily ORDER BY period_key, position"
        ).fetchall()
        self.assertEqual(
            daily_rows,
            [
                (p["key"], index, dt.date.fromisoformat(day["date"]),
                 day["milliseconds"], day["plays"])
                for p in report["periods"]
                for index, day in enumerate(p["daily"], 1)
            ],
        )
        self.assertTrue(daily_rows)
        for field, table in (
            ("artists", "replay_artist_rankings"),
            ("songs", "replay_song_rankings"),
            ("genres", "replay_genre_rankings"),
        ):
            self.assertEqual(
                self.con.execute(
                    f"SELECT period_key, position, item_id, name, milliseconds, plays "
                    f"FROM {table} ORDER BY period_key, position"
                ).fetchall(),
                [
                    (p["key"], index, item.get("id"), item["name"],
                     item["milliseconds"], item["plays"])
                    for p in report["periods"]
                    for index, item in enumerate(p[field], 1)
                ],
            )
        self.assertEqual(
            self.con.execute(
                "SELECT period_key, position, item_id, name, milliseconds, plays, "
                "album_context_milliseconds, unknown_context_milliseconds "
                "FROM replay_album_rankings ORDER BY period_key, position"
            ).fetchall(),
            [
                (p["key"], index, item.get("id"), item["name"],
                 item["milliseconds"], item["plays"],
                 item["albumContextMilliseconds"],
                 item["unknownContextMilliseconds"])
                for p in report["periods"]
                for index, item in enumerate(p["albums"], 1)
            ],
        )
        self.assertEqual(self.con.execute("SELECT id FROM keep_me").fetchall(), [(13,)])


if __name__ == "__main__":
    unittest.main()
