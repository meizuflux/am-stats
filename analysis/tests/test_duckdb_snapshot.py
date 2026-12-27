#!/usr/bin/env python3
"""Focused synthetic tests for the private versioned DuckDB snapshot."""

from __future__ import annotations

import contextlib
import csv
import datetime as dt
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
            album = con.execute(
                "SELECT album_title FROM activity_duration WHERE song_title = 'Known Song'"
            ).fetchone()[0]
            self.assertEqual(album, "Known Album")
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

    def test_activity_duration_album_title_column_and_backward_compatible_totals(self) -> None:
        destination = self.root / "album" / "listening.duckdb"
        builder = duckdb_snapshot.SnapshotDatabase(destination)
        events = [
            {
                "date": "2024-02-01", "local_hour": 0,
                "title": "Alpha Song", "artist": "Artist A",
                "album": "  Album One  ", "duration_ms": 1000,
            },
            {
                "date": "2024-02-01", "local_hour": 1,
                "title": "Beta Song", "artist": "Artist A",
                "album": "   ", "duration_ms": 2000,
            },
            {
                "date": "2024-02-01", "local_hour": 2,
                "title": "Gamma Song", "artist": "Artist B",
                "duration_ms": 3000,
            },
        ]
        for event in events:
            builder.add_event(event)
        # Positional normalized-event path carries an album title when supplied.
        builder.add_normalized_event(
            "2024-02-02", 3, None, None, "Delta Song", "Artist C",
            "Rock", 4000, "Album Two",
        )
        # Existing eight-field positional calls still default to NULL.
        builder.add_normalized_event(
            "2024-02-03", 4, None, None, "Epsilon Song", "Artist D",
            None, 5000,
        )
        # Legacy shared-buffer rows (as appended by the reconciler) remain valid.
        builder.normalized_buffer.append(
            ("2024-02-04", 5, "Zeta Song", "Artist E", None, 6000, None, None)
        )
        builder.close()
        builder.publish()

        con = duckdb.connect(str(destination), read_only=True)
        try:
            columns = con.execute(
                "SELECT column_name, data_type FROM information_schema.columns "
                "WHERE table_name = 'activity_duration' ORDER BY ordinal_position"
            ).fetchall()
            self.assertIn(("album_title", "VARCHAR"), columns)
            rows = con.execute(
                "SELECT local_date, local_hour, artist_name, song_title, "
                "duration_ms, album_title FROM activity_duration "
                "ORDER BY local_date, local_hour"
            ).fetchall()
            self.assertEqual(
                rows,
                [
                    ("2024-02-01", 0, "Artist A", "Alpha Song", 1000, "Album One"),
                    ("2024-02-01", 1, "Artist A", "Beta Song", 2000, None),
                    ("2024-02-01", 2, "Artist B", "Gamma Song", 3000, None),
                    ("2024-02-02", 3, "Artist C", "Delta Song", 4000, "Album Two"),
                    ("2024-02-03", 4, "Artist D", "Epsilon Song", 5000, None),
                    ("2024-02-04", 5, "Artist E", "Zeta Song", 6000, None),
                ],
            )
            # Existing column-list queries and aggregates remain unchanged.
            legacy = con.execute(
                "SELECT local_date, artist_name, song_title, duration_ms "
                "FROM activity_duration ORDER BY local_date, local_hour"
            ).fetchall()
            self.assertEqual(
                legacy,
                [
                    ("2024-02-01", "Artist A", "Alpha Song", 1000),
                    ("2024-02-01", "Artist A", "Beta Song", 2000),
                    ("2024-02-01", "Artist B", "Gamma Song", 3000),
                    ("2024-02-02", "Artist C", "Delta Song", 4000),
                    ("2024-02-03", "Artist D", "Epsilon Song", 5000),
                    ("2024-02-04", "Artist E", "Zeta Song", 6000),
                ],
            )
            self.assertEqual(
                con.execute(
                    "SELECT COUNT(*), CAST(SUM(duration_ms) AS BIGINT) "
                    "FROM activity_duration"
                ).fetchone(),
                (6, 21000),
            )
            metadata = dict(con.execute("SELECT key, value FROM metadata").fetchall())
            self.assertEqual(metadata["activity_event_count"], "6")
            self.assertEqual(metadata["activity_total_ms"], "21000")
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


def _rollup_spans_from_metadata(
    metadata: dict[str, str],
) -> tuple[tuple[dt.date, dt.date] | None, tuple[dt.date, dt.date] | None]:
    def parse(start_key: str, end_key: str, available_key: str | None = None):
        if available_key is not None and metadata.get(available_key) != "1":
            return None
        start = metadata.get(start_key) or ""
        end = metadata.get(end_key) or ""
        if not start or not end:
            return None
        try:
            first = dt.date.fromisoformat(start)
            last = dt.date.fromisoformat(end)
        except ValueError:
            return None
        return (first, last) if first <= last else None

    return (
        parse("activity_start_date", "activity_end_date"),
        parse("daily_tracks_start_date", "daily_tracks_through_date", "daily_tracks_available"),
    )


def _rollup_period_keys(
    activity_span: tuple[dt.date, dt.date] | None,
    daily_span: tuple[dt.date, dt.date] | None,
) -> set[str]:
    keys = {"all"}
    for span in (activity_span, daily_span):
        if span is None:
            continue
        first, last = span
        for year in range(first.year, last.year + 1):
            keys.add(f"{year:04d}")
        year, month = first.year, first.month
        while (year, month) <= (last.year, last.month):
            keys.add(f"{year:04d}-{month:02d}")
            month += 1
            if month == 13:
                year += 1
                month = 1
    return keys


def _rollup_period_bounds(
    key: str,
    activity_span: tuple[dt.date, dt.date] | None,
    daily_span: tuple[dt.date, dt.date] | None,
) -> tuple[tuple[dt.date, dt.date] | None, bool, bool]:
    def intersects(span: tuple[dt.date, dt.date] | None, first: dt.date, last: dt.date) -> bool:
        return span is not None and first <= span[1] and last >= span[0]

    if key == "all":
        return None, activity_span is not None, daily_span is not None
    if len(key) == 7:
        year, month = (int(part) for part in key.split("-"))
        first = dt.date(year, month, 1)
        following = dt.date(year + 1, 1, 1) if month == 12 else dt.date(year, month + 1, 1)
        last = following - dt.timedelta(days=1)
    else:
        year = int(key)
        first = dt.date(year, 1, 1)
        last = dt.date(year, 12, 31)
    return (
        (first, last),
        intersects(activity_span, first, last),
        intersects(daily_span, first, last),
    )


def _rollup_in_period(local_date: str, key: str) -> bool:
    return key == "all" or local_date[: len(key)] == key


def _max_nullable(values: list[str | None]) -> str | None:
    present = [value for value in values if value is not None]
    return max(present) if present else None


def _expected_top_songs(
    activity_rows: list[tuple[object, ...]],
    daily_rows: list[tuple[object, ...]],
    activity_span: tuple[dt.date, dt.date] | None,
    daily_span: tuple[dt.date, dt.date] | None,
    key: str,
    limit: int = 100,
) -> list[tuple[object, ...]]:
    _bounds, activity_covered, daily_covered = _rollup_period_bounds(
        key, activity_span, daily_span
    )
    accumulators: dict[tuple[str, str], dict[str, object]] = {}
    if activity_covered:
        groups: dict[
            tuple[str | None, str],
            dict[str, object],
        ] = {}
        for row in activity_rows:
            local_date, artist_key, artist_name, song_key, song_title, duration_ms = row
            if not _rollup_in_period(str(local_date), key) or song_key is None:
                continue
            group = groups.setdefault(
                (artist_key, str(song_key)),
                {"names": [], "titles": [], "duration_ms": 0},
            )
            assert isinstance(group["names"], list)
            assert isinstance(group["titles"], list)
            group["names"].append(artist_name)
            group["titles"].append(song_title)
            group["duration_ms"] = int(group["duration_ms"]) + int(duration_ms)
        for (artist_key, song_key), group in groups.items():
            effective = (artist_key or "", song_key)
            artist_name = _max_nullable(group["names"])  # type: ignore[arg-type]
            song_title = _max_nullable(group["titles"])  # type: ignore[arg-type]
            existing = accumulators.get(effective)
            if existing is None:
                accumulators[effective] = {
                    "artist_key": artist_key,
                    "artist_name": artist_name,
                    "song_key": song_key,
                    "song_title": song_title,
                    "plays": 0 if daily_covered else None,
                    "skips": 0 if daily_covered else None,
                    "duration_ms": group["duration_ms"],
                }
            else:
                if artist_name is not None:
                    existing["artist_name"] = artist_name
                if song_title is not None:
                    existing["song_title"] = song_title
                existing["duration_ms"] = int(existing["duration_ms"] or 0) + int(
                    group["duration_ms"]
                )
    if daily_covered:
        groups = {}
        for row in daily_rows:
            local_date, artist_key, artist_name, song_key, song_title, plays, skips = row
            if not _rollup_in_period(str(local_date), key):
                continue
            group = groups.setdefault(
                (str(artist_key), str(song_key)),
                {"names": [], "titles": [], "plays": 0, "skips": 0},
            )
            assert isinstance(group["names"], list)
            assert isinstance(group["titles"], list)
            group["names"].append(artist_name)
            group["titles"].append(song_title)
            group["plays"] = int(group["plays"]) + int(plays)
            group["skips"] = int(group["skips"]) + int(skips)
        for (artist_key, song_key), group in groups.items():
            effective = (artist_key, song_key)
            artist_name = _max_nullable(group["names"])  # type: ignore[arg-type]
            song_title = _max_nullable(group["titles"])  # type: ignore[arg-type]
            existing = accumulators.get(effective)
            if existing is None:
                existing = {
                    "artist_key": artist_key,
                    "artist_name": None,
                    "song_key": song_key,
                    "song_title": None,
                    "plays": 0,
                    "skips": 0,
                    "duration_ms": 0 if activity_covered else None,
                }
                accumulators[effective] = existing
            if artist_name is not None:
                existing["artist_name"] = artist_name
            if song_title is not None:
                existing["song_title"] = song_title
            existing["plays"] = int(existing["plays"] or 0) + int(group["plays"])
            existing["skips"] = int(existing["skips"] or 0) + int(group["skips"])

    def sort_key(item: dict[str, object]) -> tuple[object, ...]:
        plays = item["plays"]
        duration_ms = item["duration_ms"]
        title = (
            item["song_title"]
            if item["song_title"] is not None
            else (item["song_key"] if item["song_key"] is not None else "")
        )
        return (
            0 if plays is not None else 1,
            -(int(plays) if plays is not None else 0),
            0 if duration_ms is not None else 1,
            -(int(duration_ms) if duration_ms is not None else 0),
            str(title),
            str(item["artist_name"] or ""),
            str(item["artist_key"] or ""),
            str(item["song_key"] or ""),
        )

    ordered = sorted(accumulators.values(), key=sort_key)[:limit]
    return [
        (
            item["artist_key"],
            item["artist_name"],
            item["song_key"],
            item["song_title"],
            item["plays"],
            item["skips"],
            item["duration_ms"],
        )
        for item in ordered
    ]


def _expected_top_artists(
    activity_rows: list[tuple[object, ...]],
    daily_rows: list[tuple[object, ...]],
    activity_span: tuple[dt.date, dt.date] | None,
    daily_span: tuple[dt.date, dt.date] | None,
    key: str,
    limit: int = 100,
) -> list[tuple[object, ...]]:
    _bounds, activity_covered, daily_covered = _rollup_period_bounds(
        key, activity_span, daily_span
    )
    accumulators: dict[str, dict[str, object]] = {}
    if activity_covered:
        groups: dict[str, dict[str, object]] = {}
        for row in activity_rows:
            local_date, artist_key, artist_name, _song_key, _song_title, duration_ms = row
            if not _rollup_in_period(str(local_date), key) or artist_key is None:
                continue
            group = groups.setdefault(
                str(artist_key), {"names": [], "duration_ms": 0}
            )
            assert isinstance(group["names"], list)
            group["names"].append(artist_name)
            group["duration_ms"] = int(group["duration_ms"]) + int(duration_ms)
        for artist_key, group in groups.items():
            accumulators[artist_key] = {
                "artist_key": artist_key,
                "artist_name": _max_nullable(group["names"]),  # type: ignore[arg-type]
                "duration_ms": group["duration_ms"],
                "plays": 0 if daily_covered else None,
                "skips": 0 if daily_covered else None,
            }
    if daily_covered:
        groups = {}
        for row in daily_rows:
            local_date, artist_key, artist_name, _song_key, _song_title, plays, skips = row
            if not _rollup_in_period(str(local_date), key) or artist_key is None:
                continue
            group = groups.setdefault(
                str(artist_key), {"names": [], "plays": 0, "skips": 0}
            )
            assert isinstance(group["names"], list)
            group["names"].append(artist_name)
            group["plays"] = int(group["plays"]) + int(plays)
            group["skips"] = int(group["skips"]) + int(skips)
        for artist_key, group in groups.items():
            existing = accumulators.get(artist_key)
            if existing is None:
                existing = {
                    "artist_key": artist_key,
                    "artist_name": None,
                    "duration_ms": 0 if activity_covered else None,
                    "plays": 0,
                    "skips": 0,
                }
                accumulators[artist_key] = existing
            artist_name = _max_nullable(group["names"])  # type: ignore[arg-type]
            if artist_name is not None:
                existing["artist_name"] = artist_name
            existing["plays"] = int(existing["plays"] or 0) + int(group["plays"])
            existing["skips"] = int(existing["skips"] or 0) + int(group["skips"])

    def sort_key(item: dict[str, object]) -> tuple[object, ...]:
        duration_ms = item["duration_ms"]
        plays = item["plays"]
        title = (
            item["artist_name"]
            if item["artist_name"] is not None
            else (item["artist_key"] if item["artist_key"] is not None else "")
        )
        return (
            0 if duration_ms is not None else 1,
            -(int(duration_ms) if duration_ms is not None else 0),
            0 if plays is not None else 1,
            -(int(plays) if plays is not None else 0),
            str(title),
            str(item["artist_key"] or ""),
        )

    ordered = sorted(accumulators.values(), key=sort_key)[:limit]
    return [
        (
            item["artist_key"],
            item["artist_name"],
            item["duration_ms"],
            item["plays"],
            item["skips"],
        )
        for item in ordered
    ]


@unittest.skipIf(duckdb is None, "duckdb dependency missing")
class DuckDBHomeRollupTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def publish_fixture(
        self,
        name: str,
        events: list[dict[str, object]],
        daily_records: list[dict[str, object]] | None,
        *,
        daily_stats: dict[str, object] | None = None,
        daily_coverage: dict[str, object] | None = None,
        single_transaction: bool = False,
    ) -> Path:
        destination = self.root / name / "listening.duckdb"
        builder = duckdb_snapshot.SnapshotDatabase(
            destination, single_transaction=single_transaction
        )
        for event in events:
            builder.add_event(event)
        if daily_records is not None:
            builder.add_daily_tracks(daily_records, daily_stats, daily_coverage)
        builder.close()
        builder.publish()
        return destination

    def assert_home_rollups_match_live_sql(self, con) -> dict[str, str]:
        metadata = dict(con.execute("SELECT key, value FROM metadata").fetchall())
        self.assertEqual(metadata.get("home_rollup_version"), "1")
        activity_span, daily_span = _rollup_spans_from_metadata(metadata)

        actual_summary = {
            row[0]: row[1:]
            for row in con.execute(
                "SELECT period_key, duration_ms, plays, distinct_artists, distinct_songs "
                "FROM home_summary"
            ).fetchall()
        }
        expected_periods = _rollup_period_keys(activity_span, daily_span)
        self.assertEqual(set(actual_summary), expected_periods)
        for key in sorted(actual_summary):
            _bounds, activity_covered, daily_covered = _rollup_period_bounds(
                key, activity_span, daily_span
            )
            if key == "all":
                where = ""
                binds: list[object] = []
            else:
                period_bounds, _ac, _dc = _rollup_period_bounds(
                    key, activity_span, daily_span
                )
                assert period_bounds is not None
                where = " WHERE local_date BETWEEN ? AND ?"
                binds = [period_bounds[0].isoformat(), period_bounds[1].isoformat()]
            if activity_covered:
                activity_expected = con.execute(
                    "SELECT CAST(COALESCE(SUM(duration_ms), 0) AS BIGINT), "
                    "CAST(COUNT(DISTINCT artist_key) AS BIGINT), "
                    "CAST(COUNT(DISTINCT CASE WHEN song_key IS NOT NULL "
                    "THEN COALESCE(artist_key, '') || chr(31) || song_key END) AS BIGINT) "
                    f"FROM activity_duration{where}",
                    binds,
                ).fetchone()
            else:
                activity_expected = (None, None, None)
            if daily_covered:
                plays_expected = con.execute(
                    "SELECT CAST(COALESCE(SUM(plays), 0) AS BIGINT) "
                    f"FROM daily_song_plays{where}",
                    binds,
                ).fetchone()[0]
            else:
                plays_expected = None
            self.assertEqual(
                actual_summary[key],
                (
                    activity_expected[0],
                    plays_expected,
                    activity_expected[1],
                    activity_expected[2],
                ),
                f"summary mismatch for {key}",
            )

        actual_daily = con.execute(
            "SELECT local_date, duration_ms, plays FROM home_daily ORDER BY local_date"
        ).fetchall()
        activity_by_day = {
            row[0]: row[1]
            for row in con.execute(
                "SELECT local_date, CAST(SUM(duration_ms) AS BIGINT) "
                "FROM activity_duration GROUP BY local_date"
            ).fetchall()
        }
        plays_by_day = {
            row[0]: row[1]
            for row in con.execute(
                "SELECT local_date, CAST(SUM(plays) AS BIGINT) "
                "FROM daily_song_plays GROUP BY local_date"
            ).fetchall()
        }
        dates: set[dt.date] = set()
        for span in (activity_span, daily_span):
            if span is None:
                continue
            day = span[0]
            while day <= span[1]:
                dates.add(day)
                day += dt.timedelta(days=1)
        expected_daily = []
        for day in sorted(dates):
            iso = day.isoformat()
            activity_cov = (
                activity_span is not None and activity_span[0] <= day <= activity_span[1]
            )
            daily_cov = daily_span is not None and daily_span[0] <= day <= daily_span[1]
            expected_daily.append(
                (
                    iso,
                    activity_by_day.get(iso, 0) if activity_cov else None,
                    plays_by_day.get(iso, 0) if daily_cov else None,
                )
            )
        self.assertEqual(actual_daily, expected_daily)

        actual_hourly = con.execute(
            "SELECT local_date, local_hour, duration_ms FROM home_hourly "
            "ORDER BY local_date, local_hour"
        ).fetchall()
        expected_hourly = con.execute(
            "SELECT local_date, local_hour, CAST(SUM(duration_ms) AS BIGINT) "
            "FROM activity_duration GROUP BY local_date, local_hour "
            "ORDER BY local_date, local_hour"
        ).fetchall()
        self.assertEqual(actual_hourly, expected_hourly)

        activity_rows = con.execute(
            "SELECT local_date, artist_key, artist_name, song_key, song_title, duration_ms "
            "FROM activity_duration"
        ).fetchall()
        daily_rows = con.execute(
            "SELECT local_date, artist_key, artist_name, song_key, song_title, plays, skips "
            "FROM daily_song_plays"
        ).fetchall()
        song_periods = {
            row[0]
            for row in con.execute(
                "SELECT DISTINCT period_key FROM home_top_songs"
            ).fetchall()
        }
        artist_periods = {
            row[0]
            for row in con.execute(
                "SELECT DISTINCT period_key FROM home_top_artists"
            ).fetchall()
        }
        candidate_periods = (
            expected_periods | song_periods | artist_periods
        )
        for key in sorted(candidate_periods):
            actual_songs = con.execute(
                "SELECT rank, artist_key, artist_name, song_key, song_title, "
                "plays, skips, duration_ms FROM home_top_songs "
                "WHERE period_key = ? ORDER BY rank",
                [key],
            ).fetchall()
            expected_songs = _expected_top_songs(
                activity_rows, daily_rows, activity_span, daily_span, key
            )
            self.assertEqual(
                [row[0] for row in actual_songs],
                list(range(1, len(actual_songs) + 1)),
                f"top song rank sequence for {key}",
            )
            self.assertEqual(
                [row[1:] for row in actual_songs],
                expected_songs,
                f"top songs mismatch for {key}",
            )
            actual_artists = con.execute(
                "SELECT rank, artist_key, artist_name, duration_ms, plays, skips "
                "FROM home_top_artists WHERE period_key = ? ORDER BY rank",
                [key],
            ).fetchall()
            expected_artists = _expected_top_artists(
                activity_rows, daily_rows, activity_span, daily_span, key
            )
            self.assertEqual(
                [row[0] for row in actual_artists],
                list(range(1, len(actual_artists) + 1)),
                f"top artist rank sequence for {key}",
            )
            self.assertEqual(
                [row[1:] for row in actual_artists],
                expected_artists,
                f"top artists mismatch for {key}",
            )
        return metadata

    def test_home_rollup_empty_and_no_daily_coverage(self) -> None:
        empty = self.publish_fixture("empty", [], None)
        con = duckdb.connect(str(empty), read_only=True)
        try:
            metadata = dict(con.execute("SELECT key, value FROM metadata").fetchall())
            self.assertEqual(metadata["home_rollup_version"], "1")
            self.assertEqual(
                con.execute("SELECT * FROM home_summary").fetchall(),
                [("all", None, None, None, None)],
            )
            self.assertEqual(con.execute("SELECT COUNT(*) FROM home_daily").fetchone()[0], 0)
            self.assertEqual(con.execute("SELECT COUNT(*) FROM home_hourly").fetchone()[0], 0)
            self.assertEqual(
                con.execute("SELECT COUNT(*) FROM home_top_songs").fetchone()[0], 0
            )
            self.assertEqual(
                con.execute("SELECT COUNT(*) FROM home_top_artists").fetchone()[0], 0
            )
        finally:
            con.close()

        activity_only = self.publish_fixture(
            "activity_only",
            [
                {
                    "date": "2024-02-01", "local_hour": 5,
                    "title": "Synthetic Song", "artist": "Synthetic Artist",
                    "duration_ms": 1000,
                },
                {
                    "date": "2024-02-02", "local_hour": 6,
                    "title": "Synthetic Song", "artist": "Synthetic Artist",
                    "duration_ms": 2000,
                },
            ],
            None,
        )
        con = duckdb.connect(str(activity_only), read_only=True)
        try:
            metadata = self.assert_home_rollups_match_live_sql(con)
            self.assertEqual(metadata["daily_tracks_available"], "0")
            summary = {
                row[0]: row[1:]
                for row in con.execute(
                    "SELECT period_key, duration_ms, plays, distinct_artists, "
                    "distinct_songs FROM home_summary"
                ).fetchall()
            }
            self.assertEqual(summary["all"], (3000, None, 1, 1))
            self.assertEqual(summary["2024"], (3000, None, 1, 1))
            self.assertEqual(summary["2024-02"], (3000, None, 1, 1))
            self.assertEqual(
                con.execute(
                    "SELECT plays, skips, duration_ms FROM home_top_songs "
                    "WHERE period_key = 'all'"
                ).fetchall(),
                [(None, None, 3000)],
            )
            self.assertEqual(
                con.execute(
                    "SELECT duration_ms, plays, skips FROM home_top_artists "
                    "WHERE period_key = 'all'"
                ).fetchall(),
                [(3000, None, None)],
            )
            self.assertEqual(
                con.execute(
                    "SELECT local_date, duration_ms, plays FROM home_daily "
                    "ORDER BY local_date"
                ).fetchall(),
                [
                    ("2024-02-01", 1000, None),
                    ("2024-02-02", 2000, None),
                ],
            )
        finally:
            con.close()

    def test_home_rollup_parity_across_coverage_nulls_ties_and_years(self) -> None:
        events = [
            {
                "date": "2023-12-05", "local_hour": 9,
                "title": "Alpha Song", "artist": "Artist A",
                "genre": "Rock", "duration_ms": 30000,
            },
            {
                "date": "2023-12-05", "local_hour": 9,
                "title": "  alpha   song ", "artist": "  artist a ",
                "genre": None, "duration_ms": 15000,
            },
            {
                "date": "2023-12-05", "local_hour": 10,
                "title": None, "artist": "Artist A",
                "genre": None, "duration_ms": 5000,
            },
            {
                "date": "2023-12-05", "local_hour": 11,
                "title": "Beta Song", "artist": None,
                "genre": "Pop", "duration_ms": 7000,
            },
            {
                "date": "2024-01-10", "local_hour": 12,
                "title": "Gamma Song", "artist": "Artist B",
                "duration_ms": 25000,
            },
            {
                "date": "2024-02-14", "local_hour": 13,
                "title": "Delta Song", "artist": "Artist B",
                "duration_ms": 40000,
            },
            {
                "date": "2024-02-14", "local_hour": 14,
                "title": "Delta Song", "artist": "Artist B",
                "duration_ms": 20000,
            },
            {
                "date": "2024-02-15", "local_hour": 15,
                "title": "Tie A", "artist": "Artist C",
                "duration_ms": 50000,
            },
            {
                "date": "2024-02-15", "local_hour": 16,
                "title": "Tie B", "artist": "Artist B",
                "duration_ms": 50000,
            },
            {
                "date": "2024-02-16", "local_hour": 17,
                "title": "Epsilon Song", "artist": "Artist D",
                "duration_ms": 10000,
            },
            {
                "date": "2024-03-01", "local_hour": 18,
                "title": "Zeta Song", "artist": "Artist A",
                "duration_ms": 12000,
            },
            {
                "date": "2024-04-02", "local_hour": 19,
                "title": "Eta Song", "artist": "Artist E",
                "duration_ms": 8000,
            },
            {
                "date": "2025-01-03", "local_hour": 21,
                "title": "Theta Song", "artist": "Artist F",
                "duration_ms": 9000,
            },
        ]

        def daily(
            day: str,
            artist: str,
            artist_key: str,
            song: str,
            song_key: str,
            plays: int,
            skips: int = 0,
        ) -> dict[str, object]:
            return {
                "local_date": day,
                "artist_key": artist_key,
                "artist_name": artist,
                "song_key": song_key,
                "song_title": song,
                "plays": plays,
                "skips": skips,
                "source": "daily_tracks_exact",
            }

        daily_records = [
            daily("2023-11-15", "Daily Artist", "daily artist", "Daily Only", "daily only", 4, 1),
            daily("2023-12-05", "ARTIST A", "artist a", "ALPHA SONG", "alpha song", 3, 1),
            daily("2023-12-05", "Daily Artist", "daily artist", "Daily Only", "daily only", 2, 0),
            daily("2024-02-14", "Artist B", "artist b", "Delta Song", "delta song", 5, 2),
            daily("2024-02-14", "Artist D", "artist d", "Skip Only Song", "skip only song", 0, 5),
            daily("2024-02-15", "Artist C", "artist c", "Tie A", "tie a", 1, 0),
            daily("2024-02-15", "Artist B", "artist b", "Tie B", "tie b", 3, 1),
            daily("2024-02-16", "Artist D", "artist d", "Daily Song Two", "daily song two", 4, 0),
            daily("2024-03-15", "Artist A", "artist a", "Zeta Song", "zeta song", 2, 0),
        ]
        stats = {"available": True, "through": "2024-03-15"}
        coverage = {
            "available": True,
            "startDate": "2023-11-15",
            "through": "2024-03-15",
        }
        destination = self.publish_fixture(
            "rich",
            events,
            daily_records,
            daily_stats=stats,
            daily_coverage=coverage,
        )
        con = duckdb.connect(str(destination), read_only=True)
        try:
            self.assert_home_rollups_match_live_sql(con)
            summary = {
                row[0]: row[1:]
                for row in con.execute(
                    "SELECT period_key, duration_ms, plays, distinct_artists, "
                    "distinct_songs FROM home_summary"
                ).fetchall()
            }
            # Daily-only coverage month: activity metrics are NULL, plays present.
            self.assertEqual(summary["2023-11"], (None, 4, None, None))
            # December has both sources and includes null song_key / null artist_key rows.
            self.assertEqual(summary["2023-12"], (57000, 5, 1, 2))
            # January has activity rows but no Daily Tracks rows under daily coverage.
            self.assertEqual(summary["2024-01"], (25000, 0, 1, 1))
            # A covered zero gap month inside the activity span.
            self.assertEqual(summary["2024-06"], (0, None, 0, 0))
            # April is outside Daily Tracks coverage.
            self.assertEqual(summary["2024-04"], (8000, None, 1, 1))
            self.assertEqual(summary["2024"], (215000, 15, 5, 7))
            self.assertEqual(summary["2025"], (9000, None, 1, 1))
            self.assertEqual(summary["2023"], (57000, 9, 1, 2))
            self.assertEqual(summary["all"], (281000, 24, 6, 10))

            top_songs = con.execute(
                "SELECT rank, artist_key, artist_name, song_key, song_title, "
                "plays, skips, duration_ms FROM home_top_songs "
                "WHERE period_key = '2024-02' ORDER BY rank"
            ).fetchall()
            self.assertEqual(
                top_songs,
                [
                    (1, "artist b", "Artist B", "delta song", "Delta Song", 5, 2, 60000),
                    (2, "artist d", "Artist D", "daily song two", "Daily Song Two", 4, 0, 0),
                    (3, "artist b", "Artist B", "tie b", "Tie B", 3, 1, 50000),
                    (4, "artist c", "Artist C", "tie a", "Tie A", 1, 0, 50000),
                    (5, "artist d", "Artist D", "epsilon song", "Epsilon Song", 0, 0, 10000),
                    (6, "artist d", "Artist D", "skip only song", "Skip Only Song", 0, 5, 0),
                ],
            )
            top_artists = con.execute(
                "SELECT rank, artist_key, artist_name, duration_ms, plays, skips "
                "FROM home_top_artists WHERE period_key = '2024-02' ORDER BY rank"
            ).fetchall()
            self.assertEqual(
                top_artists,
                [
                    (1, "artist b", "Artist B", 110000, 8, 3),
                    (2, "artist c", "Artist C", 50000, 1, 0),
                    (3, "artist d", "Artist D", 10000, 4, 5),
                ],
            )
            # Daily non-null name/title overrides activity MAX and null artist_key remains null.
            dec_songs = con.execute(
                "SELECT rank, artist_key, artist_name, song_key, song_title, "
                "plays, skips, duration_ms FROM home_top_songs "
                "WHERE period_key = '2023-12' ORDER BY rank"
            ).fetchall()
            self.assertEqual(
                dec_songs,
                [
                    (1, "artist a", "ARTIST A", "alpha song", "ALPHA SONG", 3, 1, 45000),
                    (2, "daily artist", "Daily Artist", "daily only", "Daily Only", 2, 0, 0),
                    (3, None, None, "beta song", "Beta Song", 0, 0, 7000),
                ],
            )
            # No Daily Tracks coverage: plays/skips stay NULL and duration drives ranking.
            self.assertEqual(
                con.execute(
                    "SELECT artist_key, song_key, plays, skips, duration_ms "
                    "FROM home_top_songs WHERE period_key = '2024-04' ORDER BY rank"
                ).fetchall(),
                [("artist e", "eta song", None, None, 8000)],
            )
            self.assertEqual(
                con.execute(
                    "SELECT artist_key, duration_ms, plays, skips "
                    "FROM home_top_artists WHERE period_key = '2024-04' ORDER BY rank"
                ).fetchall(),
                [("artist e", 8000, None, None)],
            )
            # Empty top lists for covered-zero months.
            self.assertEqual(
                con.execute(
                    "SELECT COUNT(*) FROM home_top_songs WHERE period_key = '2024-06'"
                ).fetchone()[0],
                0,
            )
            self.assertEqual(
                con.execute(
                    "SELECT COUNT(*) FROM home_top_artists WHERE period_key = '2024-06'"
                ).fetchone()[0],
                0,
            )
            hourly = con.execute(
                "SELECT local_date, local_hour, duration_ms FROM home_hourly "
                "WHERE local_date = '2023-12-05' ORDER BY local_hour"
            ).fetchall()
            self.assertEqual(
                hourly,
                [
                    ("2023-12-05", 9, 45000),
                    ("2023-12-05", 10, 5000),
                    ("2023-12-05", 11, 7000),
                ],
            )
        finally:
            con.close()

    def test_home_rollup_single_transaction_parity(self) -> None:
        destination = self.publish_fixture(
            "single",
            [
                {
                    "date": "2024-02-01", "local_hour": 1,
                    "title": "Single Song", "artist": "Single Artist",
                    "duration_ms": 1500,
                }
            ],
            [
                {
                    "local_date": "2024-02-01",
                    "artist_key": "single artist",
                    "artist_name": "Single Artist",
                    "song_key": "single song",
                    "song_title": "Single Song",
                    "plays": 2,
                    "skips": 0,
                }
            ],
            daily_stats={"available": True, "through": "2024-02-01"},
            daily_coverage={
                "available": True,
                "startDate": "2024-02-01",
                "through": "2024-02-01",
            },
            single_transaction=True,
        )
        con = duckdb.connect(str(destination), read_only=True)
        try:
            self.assert_home_rollups_match_live_sql(con)
            self.assertEqual(
                con.execute(
                    "SELECT duration_ms, plays, distinct_artists, distinct_songs "
                    "FROM home_summary WHERE period_key = 'all'"
                ).fetchone(),
                (1500, 2, 1, 1),
            )
        finally:
            con.close()

    def test_home_rollup_top_lists_capped_at_100(self) -> None:
        events = []
        daily_records = []
        for index in range(105):
            day = f"2024-03-{(index % 28) + 1:02d}"
            events.append(
                {
                    "date": day,
                    "local_hour": index % 24,
                    "title": f"Song {index:03d}",
                    "artist": f"Artist {index:03d}",
                    "duration_ms": 1000 + index,
                }
            )
            daily_records.append(
                {
                    "local_date": day,
                    "artist_key": f"artist {index:03d}",
                    "artist_name": f"Artist {index:03d}",
                    "song_key": f"song {index:03d}",
                    "song_title": f"Song {index:03d}",
                    "plays": 1000 - index,
                    "skips": 0,
                }
            )
        destination = self.publish_fixture(
            "capped",
            events,
            daily_records,
            daily_stats={"available": True, "through": "2024-03-28"},
            daily_coverage={
                "available": True,
                "startDate": "2024-03-01",
                "through": "2024-03-28",
            },
        )
        con = duckdb.connect(str(destination), read_only=True)
        try:
            self.assert_home_rollups_match_live_sql(con)
            for table in ("home_top_songs", "home_top_artists"):
                for period_key in ("all", "2024", "2024-03"):
                    self.assertEqual(
                        con.execute(
                            f"SELECT COUNT(*) FROM {table} WHERE period_key = ?",
                            [period_key],
                        ).fetchone()[0],
                        100,
                    )
                    ranks = [
                        row[0]
                        for row in con.execute(
                            f"SELECT rank FROM {table} WHERE period_key = ? "
                            "ORDER BY rank",
                            [period_key],
                        ).fetchall()
                    ]
                    self.assertEqual(ranks, list(range(1, 101)))
            self.assertEqual(
                con.execute(
                    "SELECT artist_key FROM home_top_songs "
                    "WHERE period_key = '2024-03' AND rank = 1"
                ).fetchone(),
                ("artist 000",),
            )
        finally:
            con.close()


if __name__ == "__main__":
    unittest.main()
