#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/export_cache.py and CLI integration.

No personal data, real exports, or network access are used.
"""

from __future__ import annotations

import contextlib
import gzip
import io
import json
import os
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.storage import export_cache  # noqa: E402
from amstats.metrics import statistics_export  # noqa: E402

FIELDS = [
    "Track Identifier",
    "Media type",
    "Date Played",
    "Play Duration Milliseconds",
    "Play Count",
    "Skip Count",
    "Track Description",
]

BASE_ROWS = [
    ["1", "AUDIO", "20250101", "60000", "1", "0", "Artist One - Song One"],
    ["2", "AUDIO", "20250102", "120000", "2", "1", "Artist Two - Song Two"],
]


def write_daily_csv(root: Path, rows: list[list[str]] | None = None) -> Path:
    path = root / "Apple Music - Play History Daily Tracks.csv"
    lines = [",".join(FIELDS)]
    for row in BASE_ROWS if rows is None else rows:
        lines.append(",".join(row))
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return path


class ExportCacheTestCase(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.root = self.tmp / "cache"
        patcher = mock.patch.dict(os.environ, {}, clear=False)
        patcher.start()
        self.addCleanup(patcher.stop)
        os.environ.pop(export_cache.ENV_CACHE, None)
        os.environ.pop(export_cache.ENV_REFRESH, None)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def key(self, path: Path, options: dict | None = None) -> str:
        return export_cache.compute_key(
            "sample",
            1,
            inputs=[("daily", path)],
            options=options or {},
            modules=[],
        )

    def test_store_load_parity_permissions_and_invalidations(self) -> None:
        source = self.tmp / "source.csv"
        source.write_text("alpha\n", encoding="utf-8")
        key = self.key(source, {"flag": True})
        self.assertTrue(
            export_cache.store_cached(
                "sample", 1, key, {"out": b"hello\n", "stdout": b"ok\n"}, root=self.root
            )
        )
        loaded = export_cache.load_cached(
            "sample", 1, key, ["out", "stdout"], root=self.root
        )
        self.assertEqual(loaded, {"out": b"hello\n", "stdout": b"ok\n"})
        entry = self.root / "sample" / key
        manifest = entry / "manifest.json"
        self.assertEqual(stat.S_IMODE(manifest.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE((entry / "out.gz").stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(entry.stat().st_mode), 0o700)
        self.assertEqual(
            json.loads(manifest.read_text(encoding="utf-8"))["key"], key
        )

        # Unchanged source keeps the same stat-based key.
        self.assertEqual(self.key(source, {"flag": True}), key)

        # Size change invalidates the stat key.
        source.write_text("bravo\n", encoding="utf-8")
        self.assertNotEqual(self.key(source, {"flag": True}), key)

        # Same-size content change with a newer mtime also invalidates.
        size_key = self.key(source, {"flag": True})
        original = source.stat()
        os.utime(
            source,
            ns=(original.st_atime_ns, original.st_mtime_ns + 1_000_000),
        )
        self.assertEqual(source.stat().st_size, original.st_size)
        self.assertNotEqual(self.key(source, {"flag": True}), size_key)

        # Options and code stat changes also invalidate.
        self.assertNotEqual(self.key(source, {"flag": False}), self.key(source, {"flag": True}))
        module_path = self.tmp / "fake_module.py"
        module_path.write_text("version = 1\n", encoding="utf-8")
        module = type("FakeModule", (), {"__name__": "fake_module", "__file__": str(module_path)})
        before = export_cache.compute_key(
            "sample", 1, inputs=[("daily", source)], options={}, modules=[module]
        )
        module_stat = module_path.stat()
        os.utime(
            module_path,
            ns=(module_stat.st_atime_ns, module_stat.st_mtime_ns + 1_000_000),
        )
        after = export_cache.compute_key(
            "sample", 1, inputs=[("daily", source)], options={}, modules=[module]
        )
        self.assertNotEqual(before, after)

    def test_atomic_write_parent_directory_permissions(self) -> None:
        nested = self.tmp / "fresh" / "nested" / "report.json"
        export_cache.write_atomic_bytes(nested, b"{}\n")
        self.assertEqual(stat.S_IMODE(nested.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(nested.parent.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(nested.parent.parent.stat().st_mode), 0o700)

        shared = self.tmp / "shared"
        shared.mkdir()
        os.chmod(shared, 0o755)
        target = shared / "report.json"
        export_cache.write_atomic_bytes(target, b"{}\n")
        self.assertEqual(stat.S_IMODE(target.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(shared.stat().st_mode), 0o755)

    def test_store_cached_creates_private_nested_dirs(self) -> None:
        source = self.tmp / "source.csv"
        source.write_text("x\n", encoding="utf-8")
        key = self.key(source)
        root = self.tmp / "deep" / "cache"
        self.assertTrue(
            export_cache.store_cached(
                "sample", 1, key, {"out": b"x"}, root=root
            )
        )
        entry = root / "sample" / key
        self.assertEqual(stat.S_IMODE(root.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(entry.parent.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(entry.stat().st_mode), 0o700)

    def test_corrupt_cache_disabled_and_refresh(self) -> None:
        source = self.tmp / "source.csv"
        source.write_text("x\n", encoding="utf-8")
        key = self.key(source)
        outputs = {"out": b"one"}
        self.assertTrue(export_cache.store_cached("sample", 1, key, outputs, root=self.root))
        entry = self.root / "sample" / key
        (entry / "out.gz").write_bytes(b"not gzip")
        self.assertIsNone(
            export_cache.load_cached("sample", 1, key, ["out"], root=self.root)
        )
        # Missing required output name is a miss, not partial data.
        self.assertTrue(export_cache.store_cached("sample", 1, key, outputs, root=self.root))
        self.assertIsNone(
            export_cache.load_cached("sample", 1, key, ["out", "extra"], root=self.root)
        )
        with mock.patch.dict(os.environ, {export_cache.ENV_CACHE: "off"}):
            self.assertIsNone(
                export_cache.load_cached("sample", 1, key, ["out"], root=self.root)
            )
            self.assertFalse(
                export_cache.store_cached("sample", 1, key, outputs, root=self.root)
            )
        with mock.patch.dict(os.environ, {export_cache.ENV_REFRESH: "1"}):
            self.assertIsNone(
                export_cache.load_cached("sample", 1, key, ["out"], root=self.root)
            )



if __name__ == "__main__":
    unittest.main()
