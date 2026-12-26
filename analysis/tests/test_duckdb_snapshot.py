#!/usr/bin/env python3
"""Focused synthetic tests for the private versioned DuckDB snapshot."""

from __future__ import annotations

import contextlib
import csv
import io
import json
import os
import stat
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.reports import dashboard  # noqa: E402
from amstats.storage import duckdb_snapshot, export_cache  # noqa: E402
from tests import test_reconcile  # noqa: E402
from amstats.identity import reconcile  # noqa: E402

try:
    import duckdb
except ImportError:  # pragma: no cover - dependency is declared in pyproject
    duckdb = None


def write_zip(path: Path, payload: object) -> None:
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.writestr(path.name[: -len(".zip")], json.dumps(payload))


def write_daily(path: Path, rows: list[dict[str, str]]) -> None:
    fields = [
        "Track Identifier", "Media type", "Date Played", "Play Count",
        "Skip Count", "Track Description",
    ]
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=fields)
        writer.writeheader()
        writer.writerows(rows)


def build_month_boundary_export(root: Path, *, daily: bool = True) -> Path:
    activity = root / "export" / "Apple Music Activity"
    activity.mkdir(parents=True)
    write_zip(
        activity / dashboard.library.TRACKS_ZIP,
        [
            {
                "Title": "Alpha Song",
                "Album": "Album One",
                "Artist": "Artist A",
                "Genre": "Rock",
                "Playlist Only Track": False,
                "Track Play Count": 0,
            },
            {
                "Title": " alpha   song ",
                "Album": "album one",
                "Artist": "artist a",
                "Genre": "rock",
                "Playlist Only Track": False,
                "Track Play Count": 0,
            },
        ],
    )
    write_zip(activity / dashboard.library.PLAYLISTS_ZIP, [])
    fields = [
        "Event Type", "Media Type", "Event Start Timestamp",
        "UTC Offset In Seconds", "Play Duration Milliseconds",
        "Media Duration In Milliseconds", "Song Name", "Album Name", "Item Type",
    ]
    rows = [
        # 2024-02-01 03:00 UTC with -04:00 => local 2024-01-31 23:00.
        {
            "Event Type": "PLAY_END", "Media Type": "AUDIO",
            "Event Start Timestamp": "2024-02-01T03:00:00Z",
            "UTC Offset In Seconds": "-14400",
            "Play Duration Milliseconds": "60000",
            "Media Duration In Milliseconds": "180000",
            "Song Name": "Alpha Song", "Album Name": "Album One",
            "Item Type": "ITUNES_STORE_CONTENT",
        },
        # 2024-01-31 23:30 UTC with +01:00 => local 2024-02-01 00:30.
        {
            "Event Type": "PLAY_END", "Media Type": "AUDIO",
            "Event Start Timestamp": "2024-01-31T23:30:00Z",
            "UTC Offset In Seconds": "3600",
            "Play Duration Milliseconds": "30000",
            "Media Duration In Milliseconds": "180000",
            "Song Name": " alpha   song ", "Album Name": " ALBUM ONE ",
            "Item Type": "ITUNES_STORE_CONTENT",
        },
        # Local 2024-02-01 12:00, unresolved metadata remains unassigned.
        {
            "Event Type": "PLAY_END", "Media Type": "AUDIO",
            "Event Start Timestamp": "2024-02-01T12:00:00Z",
            "UTC Offset In Seconds": "0",
            "Play Duration Milliseconds": "20000",
            "Media Duration In Milliseconds": "100000",
            "Song Name": "Unknown Song", "Album Name": "Unknown Album",
            "Item Type": "STREAM",
        },
        # Excluded malformed duration must not enter the database.
        {
            "Event Type": "PLAY_END", "Media Type": "AUDIO",
            "Event Start Timestamp": "2024-02-01T12:00:00Z",
            "UTC Offset In Seconds": "0",
            "Play Duration Milliseconds": "0",
            "Media Duration In Milliseconds": "100000",
            "Song Name": "Alpha Song", "Album Name": "Album One",
            "Item Type": "STREAM",
        },
    ]
    fields.extend(["Container Type", "Container ID", "Container Description"])
    for row, kind, key in zip(rows, ["PLAYLIST", "ALBUM", "PLAYLIST", "PLAYLIST"],
                              ["p1", "p2", " ", "p3"], strict=True):
        row.update({"Container Type": kind, "Container ID": key, "Container Description": "Mix"})
    with (activity / dashboard.library.PLAY_ACTIVITY_CSV).open(
        "w", encoding="utf-8", newline=""
    ) as handle:
        writer = csv.DictWriter(handle, fieldnames=fields)
        writer.writeheader()
        writer.writerows(rows)
    daily_path = activity / dashboard.library.DAILY_TRACKS_CSV
    if daily:
        write_daily(
            daily_path,
            [
                {"Track Identifier": "t1", "Media type": "AUDIO", "Date Played": "20240131", "Play Count": "2", "Skip Count": "1", "Track Description": "Artist A - Alpha Song"},
                {"Track Identifier": "t1", "Media type": "AUDIO", "Date Played": "20240131", "Play Count": "1", "Skip Count": "0", "Track Description": "ARTIST A - ALPHA SONG"},
                {"Track Identifier": "t1", "Media type": "AUDIO", "Date Played": "20240201", "Play Count": "3", "Skip Count": "0", "Track Description": "Artist A - Alpha Song"},
                {"Track Identifier": "t2", "Media type": "AUDIO", "Date Played": "20240201", "Play Count": "4", "Skip Count": "0", "Track Description": "Artist B - Beta Song"},
                {"Track Identifier": "t2b", "Media type": "AUDIO", "Date Played": "20240201", "Play Count": "9", "Skip Count": "0", "Track Description": "Artist B - Beta Song"},
                {"Track Identifier": "t3", "Media type": "VIDEO", "Date Played": "20240201", "Play Count": "5", "Skip Count": "0", "Track Description": "Artist C - Ignored Video"},
            ],
        )
    else:
        daily_path.write_text("", encoding="utf-8")
    return root / "export"


@unittest.skipIf(duckdb is None, "duckdb dependency missing")
class DuckDBSnapshotTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_polars_daily_batches_group_keys_and_exclude_ambiguity(self) -> None:
        path = self.root / "daily.csv"
        write_daily(
            path,
            [
                {"Track Identifier": "t1", "Media type": "AUDIO", "Date Played": "20240131", "Play Count": "2", "Skip Count": "1", "Track Description": "Alpha - Song One"},
                {"Track Identifier": "t1", "Media type": "AUDIO", "Date Played": "20240131", "Play Count": "3", "Skip Count": "1", "Track Description": "  alpha - song   one "},
                {"Track Identifier": "t1", "Media type": "AUDIO", "Date Played": "20240201", "Play Count": "4", "Skip Count": "0", "Track Description": "Alpha - Song One"},
                {"Track Identifier": "t2", "Media type": "AUDIO", "Date Played": "20240201", "Play Count": "7", "Skip Count": "1", "Track Description": "Beta - Song Two"},
                {"Track Identifier": "t3", "Media type": "AUDIO", "Date Played": "20240201", "Play Count": "9", "Skip Count": "0", "Track Description": "Beta - Song Two"},
                {"Track Identifier": "t4", "Media type": "VIDEO", "Date Played": "20240201", "Play Count": "5", "Skip Count": "0", "Track Description": "Alpha - Song One"},
            ],
        )
        records, stats, coverage = duckdb_snapshot.load_daily_tracks_records(
            path, batch_size=1
        )
        self.assertTrue(stats["available"])
        self.assertEqual(stats["rowsScanned"], 6)
        self.assertEqual(stats["includedRows"], 5)
        self.assertEqual(stats["invalidRows"], 0)
        self.assertEqual(stats["ambiguousKeys"], 1)
        self.assertEqual(stats["matchedKeys"], 2)
        self.assertEqual(stats["through"], "2024-02-01")
        self.assertEqual(coverage["startDate"], "2024-01-31")
        self.assertEqual(coverage["through"], "2024-02-01")
        self.assertEqual(
            [
                (r["local_date"], r["artist_key"], r["song_key"], r["plays"], r["skips"])
                for r in records
            ],
            [
                ("2024-01-31", "alpha", "song one", 5, 2),
                ("2024-02-01", "alpha", "song one", 4, 0),
            ],
        )
        counts, legacy_stats = dashboard.load_daily_tracks_day_counts(path)
        self.assertEqual(
            counts,
            {
                ("2024-01-31", "song one", "alpha"): {"plays": 5, "skips": 2},
                ("2024-02-01", "song one", "alpha"): {"plays": 4, "skips": 0},
            },
        )
        self.assertEqual(legacy_stats["matchedKeys"], 2)
        self.assertEqual(legacy_stats["ambiguousKeys"], 1)

    def assert_dashboard_projection(self, con, dashboard_path: Path) -> None:
        rows = json.loads(dashboard_path.read_text())["rows"]
        projected = con.execute(
            "SELECT local_date, artist_name, genre, SUM(duration_ms) "
            "FROM activity_duration GROUP BY local_date, artist_name, genre"
        ).fetchall()
        self.assertCountEqual(
            projected,
            [(r["date"], r["artist"], r["genre"], r["milliseconds"]) for r in rows],
        )
        metadata = dict(con.execute("SELECT key, value FROM metadata").fetchall())
        self.assertEqual(metadata["activity_genre_version"], "1")
        self.assertEqual(metadata.get("activity_playlist_version"), "1")

    def test_cli_database_month_boundaries_counts_cache_and_privacy(self) -> None:
        export = build_month_boundary_export(self.root)
        out = self.root / "out"
        cache = self.root / "cache"
        args = [
            "--input", str(export),
            "--output", str(out / "dashboard.json"),
            "--days-output", str(out / "days.json"),
            "--duckdb-output", str(out / "listening.duckdb"),
        ]
        with mock.patch.dict(os.environ, {export_cache.ENV_CACHE: str(cache)}):
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(dashboard.main(args), 0)
            self.assertEqual(
                sorted(path.name for path in out.iterdir()),
                ["dashboard-report.json", "dashboard.json", "days.json", "listening.duckdb"],
            )
            db_path = out / "listening.duckdb"
            self.assertEqual(stat.S_IMODE(db_path.stat().st_mode), 0o600)
            raw = db_path.read_bytes()
            con = duckdb.connect(str(db_path), read_only=True)
            try:
                metadata = dict(con.execute("SELECT key, value FROM metadata").fetchall())
                self.assertEqual(metadata["schema_version"], "1")
                self.assertEqual(metadata["activity_start_date"], "2024-01-31")
                self.assertEqual(metadata["activity_end_date"], "2024-02-01")
                self.assertEqual(metadata["activity_event_count"], "3")
                self.assertEqual(metadata["activity_total_ms"], "110000")
                self.assertEqual(metadata["daily_tracks_available"], "1")
                self.assertEqual(metadata["daily_tracks_start_date"], "2024-01-31")
                self.assertEqual(metadata["daily_tracks_through_date"], "2024-02-01")
                self.assert_dashboard_projection(con, out / "dashboard.json")
                self.assertEqual(con.execute(
                    "SELECT local_date, playlist_id, playlist_title, duration_ms "
                    "FROM activity_duration WHERE playlist_id IS NOT NULL"
                ).fetchall(), [("2024-01-31", "p1", "Mix", 60000)])
                self.assertEqual(
                    con.execute("SELECT SUM(duration_ms) FROM activity_duration WHERE genre IS NULL").fetchone(),
                    (20000,),
                )
                activity = con.execute(
                    "SELECT local_date, local_hour, artist_key, song_key, duration_ms "
                    "FROM activity_duration ORDER BY local_date, local_hour, song_key"
                ).fetchall()
                self.assertEqual(
                    activity,
                    [
                        ("2024-01-31", 23, "artist a", "alpha song", 60000),
                        ("2024-02-01", 0, "artist a", "alpha song", 30000),
                        ("2024-02-01", 12, None, "unknown song", 20000),
                    ],
                )
                plays = con.execute(
                    "SELECT local_date, artist_key, song_key, plays, skips "
                    "FROM daily_song_plays ORDER BY local_date, artist_key, song_key"
                ).fetchall()
                self.assertEqual(
                    plays,
                    [
                        ("2024-01-31", "artist a", "alpha song", 3, 1),
                        ("2024-02-01", "artist a", "alpha song", 3, 0),
                    ],
                )
            finally:
                con.close()
            dashboard_payload = json.loads((out / "dashboard.json").read_text())
            self.assertEqual(
                metadata["activity_total_ms"],
                str(sum(row["milliseconds"] for row in dashboard_payload["rows"])),
            )

            # A warm export-cache hit must restore the DuckDB bytes too.
            db_path.unlink()
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(dashboard.main(args), 0)
            self.assertEqual(db_path.read_bytes(), raw)

        # A second fresh run with missing Daily Tracks keeps coverage honest.
        export_missing = build_month_boundary_export(self.root / "no-daily", daily=False)
        out_missing = self.root / "out-missing"
        with mock.patch.dict(os.environ, {export_cache.ENV_CACHE: "off"}):
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(
                    dashboard.main(
                        [
                            "--input", str(export_missing),
                            "--output", str(out_missing / "dashboard.json"),
                            "--duckdb-output", str(out_missing / "listening.duckdb"),
                        ]
                    ),
                    0,
                )
        con = duckdb.connect(str(out_missing / "listening.duckdb"), read_only=True)
        try:
            metadata = dict(con.execute("SELECT key, value FROM metadata").fetchall())
            self.assertEqual(metadata["daily_tracks_available"], "0")
            self.assertEqual(metadata["daily_tracks_start_date"], "")
            self.assertEqual(metadata["daily_tracks_through_date"], "")
            self.assertEqual(con.execute("SELECT COUNT(*) FROM daily_song_plays").fetchone()[0], 0)
            self.assertEqual(con.execute("SELECT COUNT(*) FROM activity_duration").fetchone()[0], 3)
        finally:
            con.close()

    def test_playlist_titles_resolve_from_library_itunes_id_without_container_description(self) -> None:
        export = self.root / "export_lib_pl"
        activity = export / "Apple Music Activity"
        activity.mkdir(parents=True)
        write_zip(
            activity / dashboard.library.TRACKS_ZIP,
            [
                {
                    "Title": "Alpha Song",
                    "Album": "Album One",
                    "Artist": "Artist A",
                    "Genre": "Pop",
                    "Playlist Only Track": False,
                    "Track Play Count": 0,
                }
            ],
        )
        playlists_path = activity / dashboard.library.PLAYLISTS_ZIP
        write_zip(
            playlists_path,
            [
                {"Container Identifier": 101, "Title": "Library Mix", "Container Type": "Playlist"},
                {"Container Identifier": 102, "Title": "Ignored Folder", "Container Type": "Folder"},
            ],
        )
        fields = [
            "Event Type",
            "Media Type",
            "Event Start Timestamp",
            "UTC Offset In Seconds",
            "Play Duration Milliseconds",
            "Media Duration In Milliseconds",
            "Song Name",
            "Album Name",
            "Item Type",
            "Container Type",
            "Container ID",
            "Container iTunes Playlist ID",
            "Container Name",
        ]
        rows = [
            {
                "Event Type": "PLAY_END", "Media Type": "AUDIO",
                "Event Start Timestamp": "2024-02-01T10:00:00Z", "UTC Offset In Seconds": "0",
                "Play Duration Milliseconds": "60000", "Media Duration In Milliseconds": "180000",
                "Song Name": "Alpha Song", "Album Name": "Album One", "Item Type": "STREAM",
                "Container Type": "PLAYLIST", "Container ID": "pl.global-1",
                "Container iTunes Playlist ID": "101", "Container Name": "",
            },
            {
                "Event Type": "PLAY_END", "Media Type": "AUDIO",
                "Event Start Timestamp": "2024-02-01T11:00:00Z", "UTC Offset In Seconds": "0",
                "Play Duration Milliseconds": "30000", "Media Duration In Milliseconds": "180000",
                "Song Name": "Alpha Song", "Album Name": "Album One", "Item Type": "STREAM",
                "Container Type": "PLAYLIST", "Container ID": "",
                "Container iTunes Playlist ID": "101", "Container Name": "",
            },
            {
                "Event Type": "PLAY_END", "Media Type": "AUDIO",
                "Event Start Timestamp": "2024-02-01T12:00:00Z", "UTC Offset In Seconds": "0",
                "Play Duration Milliseconds": "20000", "Media Duration In Milliseconds": "180000",
                "Song Name": "Alpha Song", "Album Name": "Album One", "Item Type": "STREAM",
                "Container Type": "PLAYLIST", "Container ID": "pl.unmatched",
                "Container iTunes Playlist ID": "999", "Container Name": "",
            },
            {
                "Event Type": "PLAY_END", "Media Type": "AUDIO",
                "Event Start Timestamp": "2024-02-01T13:00:00Z", "UTC Offset In Seconds": "0",
                "Play Duration Milliseconds": "10000", "Media Duration In Milliseconds": "180000",
                "Song Name": "Alpha Song", "Album Name": "Album One", "Item Type": "STREAM",
                "Container Type": "PLAYLIST", "Container ID": "pl.folder",
                "Container iTunes Playlist ID": "102", "Container Name": "",
            },
        ]
        with (activity / dashboard.library.PLAY_ACTIVITY_CSV).open(
            "w", encoding="utf-8", newline=""
        ) as handle:
            writer = csv.DictWriter(handle, fieldnames=fields)
            writer.writeheader()
            writer.writerows(rows)
        (activity / dashboard.library.DAILY_TRACKS_CSV).write_text("", encoding="utf-8")

        out = self.root / "out_lib_pl"
        cache_dir = self.root / "cache_lib_pl"
        db_path = out / "listening.duckdb"
        argv = [
            "--input", str(export),
            "--output", str(out / "dashboard.json"),
            "--duckdb-output", str(db_path),
        ]
        with mock.patch.dict(os.environ, {export_cache.ENV_CACHE: str(cache_dir)}):
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(dashboard.main(argv), 0)
            con = duckdb.connect(str(db_path), read_only=True)
            try:
                grouped = con.execute(
                    "SELECT playlist_id, playlist_title, CAST(SUM(duration_ms) AS BIGINT) "
                    "FROM activity_duration GROUP BY playlist_id, playlist_title "
                    "ORDER BY SUM(duration_ms) DESC"
                ).fetchall()
            finally:
                con.close()
            self.assertEqual(
                grouped,
                [
                    ("101", "Library Mix", 90000),
                    ("pl.unmatched", None, 20000),
                    ("pl.folder", None, 10000),
                ],
            )

            # Renaming a library playlist must invalidate the cached database.
            write_zip(
                playlists_path,
                [
                    {"Container Identifier": 101, "Title": "Renamed Mix", "Container Type": "Playlist"},
                    {"Container Identifier": 102, "Title": "Ignored Folder", "Container Type": "Folder"},
                ],
            )
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(dashboard.main(argv), 0)
            con = duckdb.connect(str(db_path), read_only=True)
            try:
                renamed = con.execute(
                    "SELECT playlist_id, playlist_title, CAST(SUM(duration_ms) AS BIGINT) "
                    "FROM activity_duration WHERE playlist_id = '101' "
                    "GROUP BY playlist_id, playlist_title"
                ).fetchall()
            finally:
                con.close()
            self.assertEqual(renamed, [("101", "Renamed Mix", 90000)])

    def test_reconcile_snapshot_adds_default_database_with_final_attribution(self) -> None:
        fixture = test_reconcile.build_fixture(self.root / "input")
        activity = next(fixture.rglob(dashboard.library.PLAY_ACTIVITY_CSV))
        with activity.open(encoding="utf-8", newline="") as handle:
            rows = list(csv.DictReader(handle))
        rows[1].update({"Container Type": "PLAYLIST", "Container ID": "p9"})
        with activity.open("w", encoding="utf-8", newline="") as handle:
            writer = csv.DictWriter(handle, fieldnames=[*test_reconcile.HEADER, "Container Type", "Container ID"])
            writer.writeheader()
            writer.writerows(rows)
        snapshot = self.root / "snapshot"
        report = self.root / "reconciliation.json"
        with test_reconcile.FakeModules().patch():
            result = reconcile.run_reconciliation(
                fixture,
                report,
                dashboard_output_path=snapshot / "dashboard.json",
            )
        db_path = snapshot / "listening.duckdb"
        self.assertEqual(result["duckdbOutputPath"], db_path)
        self.assertTrue(db_path.is_file())
        con = duckdb.connect(str(db_path), read_only=True)
        try:
            total = con.execute("SELECT SUM(duration_ms) FROM activity_duration").fetchone()[0]
            self.assertEqual(total, 105000)
            self.assert_dashboard_projection(con, snapshot / "dashboard.json")
            recovered = con.execute(
                "SELECT artist_name, duration_ms, genre, playlist_id FROM activity_duration "
                "WHERE song_title = 'Missing Both'"
            ).fetchone()
            self.assertEqual(recovered, ("Recovered Artist", 15000, "Pop", "p9"))
            meta = dict(con.execute("SELECT key, value FROM metadata").fetchall())
            self.assertEqual(meta["schema_version"], "1")
            self.assertEqual(meta["daily_tracks_available"], "0")
        finally:
            con.close()

    def test_bulk_inserts_are_bounded_set_based_and_preserve_literals(self) -> None:
        destination = self.root / "bulk" / "listening.duckdb"
        statements: list[tuple[str, str]] = []
        real_connect = duckdb.connect

        class SpyConnection:
            def __init__(self, inner):
                self._inner = inner

            def execute(self, query, *args, **kwargs):
                statements.append(("execute", query))
                return self._inner.execute(query, *args, **kwargs)

            def executemany(self, query, params, *args, **kwargs):
                statements.append(("executemany", query))
                return self._inner.executemany(query, params, *args, **kwargs)

            def __getattr__(self, name):
                return getattr(self._inner, name)

        def connect(*args, **kwargs):
            return SpyConnection(real_connect(*args, **kwargs))

        events = [
            {
                "date": "2024-02-01", "local_hour": 0,
                "title": "Don't Stop", "artist": "Artist \\ One",
                "duration_ms": 1000,
            },
            {
                "date": "2024-02-01", "local_hour": 23,
                "title": "üñíçødé 🎵", "artist": "Artist Two",
                "duration_ms": 2000,
            },
            {
                "date": "2024-02-02", "local_hour": 12,
                "title": None, "artist": "",
                "duration_ms": 3000,
            },
            {
                "date": "2024-02-02", "local_hour": 13,
                "title": "  spaced   out  ", "artist": "Artist Three",
                "duration_ms": 4000,
            },
            {
                "date": "2024-02-03", "local_hour": 5,
                "title": "Quote ' and \\ slash", "artist": None,
                "duration_ms": 5000,
            },
        ]
        daily = {
            "local_date": "2024-02-01",
            "artist_key": "artist 'a'",
            "artist_name": "Artist 'A'",
            "song_key": "nul\x00key",
            "song_title": "Rock 'n' Roll \\ Test\nLine",
            "plays": 3,
            "skips": 1,
            "source": "daily_tracks_exact",
        }
        with mock.patch.object(
            duckdb_snapshot.duckdb, "connect", connect
        ), mock.patch.object(
            duckdb_snapshot, "EVENT_BATCH_SIZE", 5
        ), mock.patch.object(
            duckdb_snapshot, "INSERT_CHUNK_SIZE", 2
        ):
            builder = duckdb_snapshot.SnapshotDatabase(destination)
            for event in events:
                builder.add_event(event)
            builder.add_daily_tracks(
                [daily],
                {"available": True, "through": "2024-02-01"},
                {"available": True, "startDate": "2024-02-01", "through": "2024-02-01"},
            )
            builder.close()
            builder.publish()

        self.assertFalse(
            [query for kind, query in statements if kind == "executemany"]
        )
        activity_inserts = [
            query
            for kind, query in statements
            if kind == "execute"
            and query.startswith("INSERT INTO activity_duration VALUES ")
        ]
        self.assertEqual(
            [query.count("),(") + 1 for query in activity_inserts],
            [2, 2, 1],
        )
        self.assertEqual(
            sum(1 for kind, query in statements if kind == "execute" and query == "BEGIN"),
            3,
        )
        self.assertEqual(
            sum(1 for kind, query in statements if kind == "execute" and query == "COMMIT"),
            3,
        )

        con = real_connect(str(destination), read_only=True)
        try:
            activity = con.execute(
                "SELECT local_date, local_hour, artist_key, artist_name, "
                "song_key, song_title, duration_ms FROM activity_duration "
                "ORDER BY local_hour, duration_ms"
            ).fetchall()
            self.assertEqual(
                activity,
                [
                    ("2024-02-01", 0, "artist \\ one", "Artist \\ One", "don't stop", "Don't Stop", 1000),
                    ("2024-02-03", 5, None, None, "quote ' and \\ slash", "Quote ' and \\ slash", 5000),
                    ("2024-02-02", 12, None, None, None, None, 3000),
                    ("2024-02-02", 13, "artist three", "Artist Three", "spaced out", "spaced out", 4000),
                    ("2024-02-01", 23, "artist two", "Artist Two", "üñíçødé 🎵", "üñíçødé 🎵", 2000),
                ],
            )
            stored = con.execute(
                "SELECT local_date, artist_key, artist_name, song_key, "
                "song_title, plays, skips, source FROM daily_song_plays"
            ).fetchone()
            self.assertEqual(
                stored,
                (
                    "2024-02-01", "artist 'a'", "Artist 'A'", "nul\x00key",
                    "Rock 'n' Roll \\ Test\nLine", 3, 1, "daily_tracks_exact",
                ),
            )
            metadata = dict(con.execute("SELECT key, value FROM metadata").fetchall())
            self.assertEqual(metadata["activity_event_count"], "5")
            self.assertEqual(metadata["activity_total_ms"], "15000")
            self.assertEqual(metadata["daily_tracks_available"], "1")
        finally:
            con.close()

    def test_daily_tracks_stream_bounded_chunks_and_roll_back(self) -> None:
        statements: list[str] = []
        real_connect = duckdb.connect

        class RecordingConnection:
            def __init__(self, inner):
                self._inner = inner

            def execute(self, query, *args, **kwargs):
                statements.append(query)
                return self._inner.execute(query, *args, **kwargs)

            def __getattr__(self, name):
                return getattr(self._inner, name)

        def connect(*args, **kwargs):
            return RecordingConnection(real_connect(*args, **kwargs))

        def record(index: int) -> dict[str, object]:
            return {
                "local_date": "2024-02-01", "artist_key": f"a{index}",
                "artist_name": f"A{index}", "song_key": f"s{index}",
                "song_title": f"S{index}", "plays": index, "skips": 0,
            }

        available = {"available": True, "through": "2024-02-01"}
        coverage = {"available": True, "startDate": "2024-02-01", "through": "2024-02-01"}
        with mock.patch.object(duckdb_snapshot.duckdb, "connect", connect), mock.patch.object(
            duckdb_snapshot, "INSERT_CHUNK_SIZE", 2
        ):
            destination = self.root / "stream" / "listening.duckdb"
            builder = duckdb_snapshot.SnapshotDatabase(destination)
            builder.add_daily_tracks((record(i) for i in range(5)), available, coverage)
            inserts = [q for q in statements if q.startswith("INSERT INTO daily_song_plays VALUES ")]
            self.assertEqual([q.count("),(") + 1 for q in inserts], [2, 2, 1])
            self.assertEqual(sum(q == "COMMIT" for q in statements), 1)
            builder.close()
            builder.publish()

            statements.clear()
            aborted = self.root / "rollback" / "listening.duckdb"
            builder = duckdb_snapshot.SnapshotDatabase(aborted)

            def failing_records():
                for index in range(3):
                    yield record(index)
                raise RuntimeError("invalid daily record")

            with self.assertRaises(RuntimeError):
                builder.add_daily_tracks(failing_records(), available, coverage)
            self.assertIn("ROLLBACK", statements)
            builder.add_daily_tracks([record(9)], available, coverage)
            builder.close()
            builder.publish()

        con = real_connect(str(aborted), read_only=True)
        try:
            self.assertEqual(
                con.execute("SELECT artist_key FROM daily_song_plays").fetchall(),
                [("a9",)],
            )
        finally:
            con.close()

    def test_vectorized_daily_loader_edge_parity_and_fallback(self) -> None:
        header = (
            "Track Identifier,Media type,Date Played,Play Count,Skip Count,"
            "Track Description"
        )
        cases = {
            "blank_and_ragged": (
                f"{header}\n\n"
                "t1,AUDIO,20240101,2,1,Alpha - Song\n"
                "\n"
                "t1,AUDIO,20240101,1,0,Alpha - Song,EXTRA\n"
                "t2,AUDIO,20240102,3,0,Beta - Other\n"
            ).encode(),
            "unicode_casefold": (
                f"{header}\n"
                "t1,AUDIO,20240101,2,1,Straße - Song\n"
                "t1,AUDIO,20240101,3,0,STRASSE - SONG\n"
                "t2,AUDIO,20240101,1,0,Σίσυφος - ﬁ\n"
                "t3,VIDEO,20240101,9,0,Ignored - Video\n"
            ).encode(),
            "missing_optional": (
                "Track Description,Date Played\nAlpha - Song,20240101\n"
            ).encode(),
            "unclosed_quote": (
                f"{header}\n\"Alpha - Song,20240101,AUDIO,t1,1,0\n"
            ).encode(),
            "bad_utf8": (
                f"{header}\nAlpha - Song,20240101,AUDIO,t1,1,0\n"
            ).encode() + b"Bad - \xff,20240101,AUDIO,t2,1,0\n",
            "duplicate_header": (
                "Track Description,Date Played,Media type,Track Identifier,"
                "Play Count,Date Played\n"
                "Alpha - Song,20240101,AUDIO,t1,1,0\n"
            ).encode(),
        }
        for name, payload in cases.items():
            with self.subTest(case=name):
                path = self.root / f"{name}.csv"
                path.write_bytes(payload)
                self.assertEqual(
                    duckdb_snapshot.load_daily_tracks_records(path),
                    duckdb_snapshot._load_daily_tracks_records_python(path),
                )
        normal = self.root / "normal_fast.csv"
        write_daily(
            normal,
            [
                {"Track Identifier": "t1", "Media type": "AUDIO", "Date Played": "20240131", "Play Count": "2", "Skip Count": "1", "Track Description": "Alpha - Song"},
                {"Track Identifier": "t1", "Media type": "AUDIO", "Date Played": "20240131", "Play Count": "3", "Skip Count": "0", "Track Description": " alpha -  song "},
            ],
        )
        with mock.patch.object(
            duckdb_snapshot,
            "_load_daily_tracks_records_python",
            side_effect=AssertionError("fast Polars path should handle this CSV"),
        ):
            records, stats, _coverage = duckdb_snapshot.load_daily_tracks_records(normal)
        self.assertEqual(stats["matchedKeys"], 1)
        self.assertEqual(stats["rowsScanned"], 2)
        self.assertEqual(records[0]["plays"], 5)

    def test_bulk_insert_arrow_threshold_and_tiny_literal_metadata(self) -> None:
        destination = self.root / "arrow" / "listening.duckdb"
        real_connect = duckdb.connect
        statements: list[str] = []
        arrow_calls: list[str] = []
        relation_inserts: list[str] = []

        class RelationSpy:
            def __init__(self, relation):
                self._relation = relation

            def insert_into(self, table):
                relation_inserts.append(table)
                return self._relation.insert_into(table)

        class SpyConnection:
            def __init__(self, inner):
                self._inner = inner

            def execute(self, query, *args, **kwargs):
                statements.append(query)
                return self._inner.execute(query, *args, **kwargs)

            def from_arrow(self, stream):
                arrow_calls.append("from_arrow")
                return RelationSpy(self._inner.from_arrow(stream))

            def __getattr__(self, name):
                return getattr(self._inner, name)

        events = [
            {
                "date": "2024-02-01", "local_hour": i % 24,
                "title": f"Song {i}", "artist": f"Artist {i % 5}",
                "duration_ms": 1000 + i,
            }
            for i in range(70)
        ]
        with mock.patch.object(
            duckdb_snapshot.duckdb, "connect", lambda *a, **k: SpyConnection(real_connect(*a, **k))
        ):
            builder = duckdb_snapshot.SnapshotDatabase(destination)
            for event in events:
                builder.add_event(event)
            builder.close()
            builder.publish()

        self.assertEqual(arrow_calls, ["from_arrow"])
        self.assertEqual(relation_inserts, ["activity_duration"])
        metadata_inserts = [
            query for query in statements
            if query.startswith("INSERT INTO metadata VALUES ")
        ]
        self.assertEqual(len(metadata_inserts), 1)
        self.assertFalse(
            [query for query in statements if query.startswith("INSERT INTO activity_duration VALUES ")]
        )
        con = real_connect(str(destination), read_only=True)
        try:
            self.assertEqual(
                con.execute("SELECT COUNT(*), SUM(duration_ms) FROM activity_duration").fetchone(),
                (70, sum(1000 + i for i in range(70))),
            )
            self.assertEqual(
                dict(con.execute("SELECT key, value FROM metadata").fetchall())["activity_event_count"],
                "70",
            )
        finally:
            con.close()

    def test_defer_close_connection_handoff_stages_same_connection_once(self) -> None:
        from amstats.storage import duckdb_songs, staged_reports
        from tests import test_duckdb_songs

        destination = self.root / "deferred" / "listening.duckdb"
        builder = duckdb_snapshot.SnapshotDatabase(destination, defer_close=True)
        builder.add_event(
            {
                "date": "2024-02-01", "local_hour": 12,
                "title": "Song", "artist": "Artist", "duration_ms": 1500,
            }
        )
        connection = builder.connection
        builder.close()
        self.assertFalse(destination.exists())
        self.assertIs(builder.connection, connection)
        with self.assertRaises(RuntimeError):
            builder.add_event({"date": "2024-02-02", "local_hour": 1,
                               "title": "Late", "artist": "Late", "duration_ms": 1})
        staged_reports.insert_reports(
            connection,
            [(test_duckdb_songs.make_report(), duckdb_songs.write_songs)],
        )
        with self.assertRaises(RuntimeError):
            builder.publish()
        builder.finalize()
        with self.assertRaises(RuntimeError):
            _ = builder.connection
        builder.publish()
        con = duckdb.connect(str(destination), read_only=True)
        try:
            self.assertEqual(
                con.execute("SELECT SUM(duration_ms) FROM activity_duration").fetchone(),
                (1500,),
            )
            self.assertEqual(
                con.execute("SELECT COUNT(*) FROM songs_catalog").fetchone(),
                (4,),
            )
        finally:
            con.close()

        # finish_writes() followed by close() seals the same connection.
        destination2 = self.root / "deferred_finish" / "listening.duckdb"
        builder = duckdb_snapshot.SnapshotDatabase(destination2, defer_close=True)
        builder.add_event(
            {
                "date": "2024-02-03", "local_hour": 2,
                "title": "Finish", "artist": "Artist", "duration_ms": 2500,
            }
        )
        handed = builder.finish_writes()
        self.assertIs(handed, builder.connection)
        staged_reports.insert_report_on_connection(
            handed, test_duckdb_songs.make_report(), duckdb_songs.write_songs
        )
        builder.close()
        builder.publish()
        con = duckdb.connect(str(destination2), read_only=True)
        try:
            self.assertEqual(
                con.execute("SELECT SUM(duration_ms) FROM activity_duration").fetchone(),
                (2500,),
            )
            self.assertEqual(
                con.execute("SELECT COUNT(*) FROM songs_monthly").fetchone(),
                (4,),
            )
        finally:
            con.close()

    def test_database_closes_before_atomic_publication_and_aborts_cleanly(self) -> None:
        destination = self.root / "db" / "listening.duckdb"
        builder = duckdb_snapshot.SnapshotDatabase(destination)
        builder.add_event(
            {
                "date": "2024-02-01",
                "local_hour": 0,
                "title": "Song",
                "artist": "Artist",
                "duration_ms": 1000,
            }
        )
        builder.close()
        self.assertFalse(destination.exists())
        self.assertNotIn(destination.name, [p.name for p in destination.parent.iterdir()])
        with self.assertRaises(RuntimeError):
            builder.add_event({})
        builder.publish()
        self.assertTrue(destination.is_file())
        self.assertEqual(stat.S_IMODE(destination.stat().st_mode), 0o600)
        self.assertEqual(
            [p.name for p in destination.parent.iterdir()], ["listening.duckdb"]
        )

        aborted = duckdb_snapshot.SnapshotDatabase(self.root / "aborted" / "listening.duckdb")
        aborted.add_event(
            {
                "date": "2024-02-02",
                "local_hour": 1,
                "title": "Song",
                "artist": "Artist",
                "duration_ms": 2000,
            }
        )
        aborted.close()
        aborted.abort()
        self.assertEqual(list(aborted.destination.parent.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
