#!/usr/bin/env python3
"""Focused synthetic tests for dashboard DuckDB snapshot export caching."""

from __future__ import annotations

import contextlib
import csv
import gzip
import hashlib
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
from amstats.storage import export_cache  # noqa: E402

try:
    import duckdb
except ImportError:  # pragma: no cover - dependency is declared in pyproject
    duckdb = None


def write_zip(path: Path, payload: object) -> None:
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.writestr(path.name[: -len(".zip")], json.dumps(payload))


def write_export(root: Path) -> Path:
    activity = root / "export" / "Apple Music Activity"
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
    write_zip(activity / dashboard.library.PLAYLISTS_ZIP, [])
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
    ]
    rows = [
        {
            "Event Type": "PLAY_END",
            "Media Type": "AUDIO",
            "Event Start Timestamp": "2024-01-31T23:30:00Z",
            "UTC Offset In Seconds": "3600",
            "Play Duration Milliseconds": "30000",
            "Media Duration In Milliseconds": "180000",
            "Song Name": "Alpha Song",
            "Album Name": "Album One",
            "Item Type": "ITUNES_STORE_CONTENT",
        },
        {
            "Event Type": "PLAY_END",
            "Media Type": "AUDIO",
            "Event Start Timestamp": "2024-02-01T12:00:00Z",
            "UTC Offset In Seconds": "0",
            "Play Duration Milliseconds": "20000",
            "Media Duration In Milliseconds": "100000",
            "Song Name": "Unknown Song",
            "Album Name": "Unknown Album",
            "Item Type": "STREAM",
        },
    ]
    with (activity / dashboard.library.PLAY_ACTIVITY_CSV).open(
        "w", encoding="utf-8", newline=""
    ) as handle:
        writer = csv.DictWriter(handle, fieldnames=fields)
        writer.writeheader()
        writer.writerows(rows)
    daily_fields = [
        "Track Identifier",
        "Media type",
        "Date Played",
        "Play Count",
        "Skip Count",
        "Track Description",
    ]
    with (activity / dashboard.library.DAILY_TRACKS_CSV).open(
        "w", encoding="utf-8", newline=""
    ) as handle:
        writer = csv.DictWriter(handle, fieldnames=daily_fields)
        writer.writeheader()
        writer.writerow(
            {
                "Track Identifier": "t1",
                "Media type": "AUDIO",
                "Date Played": "20240201",
                "Play Count": "2",
                "Skip Count": "1",
                "Track Description": "Artist A - Alpha Song",
            }
        )
    return root / "export"


@unittest.skipIf(duckdb is None, "duckdb dependency missing")
class DashboardDatabaseCacheTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.cache = self.root / "cache"
        self.out = self.root / "out"
        self.export = write_export(self.root)
        self.env = mock.patch.dict(
            os.environ, {export_cache.ENV_CACHE: str(self.cache)}, clear=False
        )
        self.env.start()
        self.addCleanup(self.env.stop)
        os.environ.pop(export_cache.ENV_REFRESH, None)
        self.args = [
            "--input",
            str(self.export),
            "--output",
            str(self.out / "dashboard.json"),
            "--report",
            str(self.out / "dashboard-report.json"),
            "--days-output",
            str(self.out / "days.json"),
            "--duckdb-output",
            str(self.out / "listening.duckdb"),
        ]

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def run_dashboard(self, args: list[str] | None = None) -> str:
        buffer = io.StringIO()
        with contextlib.redirect_stdout(buffer):
            self.assertEqual(dashboard.main(args or self.args), 0)
        return buffer.getvalue()

    def output_bytes(self) -> dict[str, bytes]:
        return {
            name: (self.out / name).read_bytes()
            for name in (
                "dashboard.json",
                "dashboard-report.json",
                "days.json",
                "listening.duckdb",
            )
        }

    def cache_entry(self) -> Path:
        entries = list((self.cache / "dashboard").iterdir())
        self.assertEqual(len(entries), 1)
        return entries[0]

    def assert_cache_digests_match(self, raw: dict[str, bytes]) -> None:
        entry = self.cache_entry()
        manifest = json.loads((entry / "manifest.json").read_text("utf-8"))
        names = {
            "dashboard": "dashboard.json",
            "report": "dashboard-report.json",
            "days": "days.json",
            "duckdb": "listening.duckdb",
        }
        for cache_name, output_name in names.items():
            data = raw[output_name]
            metadata = manifest["files"][cache_name]
            self.assertEqual(metadata["size"], len(data))
            self.assertEqual(metadata["sha256"], hashlib.sha256(data).hexdigest())
            self.assertEqual(
                stat.S_IMODE((entry / f"{cache_name}.gz").stat().st_mode), 0o600
            )
        self.assertEqual(stat.S_IMODE(entry.stat().st_mode), 0o700)

    def test_cold_and_warm_restore_are_byte_identical_without_duckdb_read_bytes(
        self,
    ) -> None:
        original_read_bytes = Path.read_bytes

        def guarded_read_bytes(path: Path) -> bytes:
            if path.name.endswith(".duckdb") or path.name == "duckdb.gz":
                raise AssertionError(f"whole-file read of {path.name}")
            return original_read_bytes(path)

        with mock.patch.object(Path, "read_bytes", guarded_read_bytes):
            cold_stdout = self.run_dashboard()
        raw = self.output_bytes()
        self.assertEqual(stat.S_IMODE((self.out / "listening.duckdb").stat().st_mode), 0o600)
        self.assert_cache_digests_match(raw)
        con = duckdb.connect(str(self.out / "listening.duckdb"), read_only=True)
        try:
            self.assertEqual(
                con.execute("SELECT COUNT(*) FROM activity_duration").fetchone()[0], 2
            )
            self.assertEqual(
                con.execute("SELECT SUM(plays) FROM daily_song_plays").fetchone()[0], 2
            )
        finally:
            con.close()

        for name in (
            "dashboard.json",
            "dashboard-report.json",
            "days.json",
            "listening.duckdb",
        ):
            (self.out / name).unlink()

        with mock.patch.object(Path, "read_bytes", guarded_read_bytes):
            warm_stdout = self.run_dashboard()
        self.assertEqual(warm_stdout, cold_stdout)
        self.assertEqual(self.output_bytes(), raw)
        leftovers = [
            path.name
            for path in (*self.out.iterdir(), *self.cache_entry().iterdir())
            if path.name.endswith(".tmp")
        ]
        self.assertEqual(leftovers, [])

    def test_missing_and_corrupt_cached_database_recover_and_repair(self) -> None:
        self.run_dashboard()
        raw = self.output_bytes()
        entry = self.cache_entry()
        cached_db = entry / "duckdb.gz"
        self.assertTrue(cached_db.is_file())
        self.assert_cache_digests_match(raw)

        # Missing cached binary falls back to recomputation and repopulates.
        cached_db.unlink()
        (self.out / "listening.duckdb").unlink()
        self.run_dashboard()
        self.assertEqual(self.output_bytes(), raw)
        self.assertTrue(cached_db.is_file())
        self.assert_cache_digests_match(raw)

        # Corrupt cached bytes must not replace the destination.
        cached_db.write_bytes(b"not a gzip stream")
        (self.out / "listening.duckdb").write_bytes(b"sentinel")
        self.assertIsNone(
            export_cache.restore_cached_files(
                "dashboard",
                2,
                entry.name,
                ["dashboard", "report", "days", "duckdb", "stdout"],
                {"duckdb": self.out / "listening.duckdb"},
                root=self.cache,
            )
        )
        self.assertEqual((self.out / "listening.duckdb").read_bytes(), b"sentinel")

        # Another run repairs the corrupt cached binary and restores JSON too.
        self.run_dashboard()
        self.assertEqual(self.output_bytes(), raw)
        self.assert_cache_digests_match(raw)
        leftovers = [
            path.name
            for path in (*self.out.iterdir(), *entry.iterdir())
            if path.name.endswith(".tmp")
        ]
        self.assertEqual(leftovers, [])

        # A valid gzip whose content no longer matches the manifest also misses.
        cached_db.write_bytes(
            gzip.compress(b"wrong cached bytes", compresslevel=4, mtime=0)
        )
        (self.out / "listening.duckdb").write_bytes(b"sentinel-2")
        self.assertIsNone(
            export_cache.restore_cached_files(
                "dashboard",
                2,
                entry.name,
                ["dashboard", "report", "days", "duckdb", "stdout"],
                {"duckdb": self.out / "listening.duckdb"},
                root=self.cache,
            )
        )
        self.assertEqual((self.out / "listening.duckdb").read_bytes(), b"sentinel-2")
        self.run_dashboard()
        self.assertEqual(self.output_bytes(), raw)


if __name__ == "__main__":
    unittest.main()
