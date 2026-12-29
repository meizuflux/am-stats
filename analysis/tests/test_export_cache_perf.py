#!/usr/bin/env python3

from __future__ import annotations

import hashlib
import json
import os
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.storage import export_cache, private_io  # noqa: E402


class ExportCachePerformanceTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.root = self.tmp / "cache"
        private_io.clear_digest_cache()
        self.addCleanup(private_io.clear_digest_cache)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_fingerprint_inputs_uses_stat_and_invalidates_on_size_or_mtime(
        self,
    ) -> None:
        source = self.tmp / "source.csv"
        source.write_text("alpha\n", encoding="utf-8")
        inputs = [("daily", source)]

        with mock.patch.object(
            private_io,
            "file_digest_cached",
            side_effect=AssertionError("input stat fingerprint must not hash"),
        ), mock.patch.object(
            hashlib,
            "file_digest",
            side_effect=AssertionError("input stat fingerprint must not hash"),
        ):
            first = export_cache.fingerprint_inputs(inputs)
            second = export_cache.fingerprint_inputs(inputs)
        self.assertEqual(first, second)

        # A same-size edit with a changed mtime invalidates the stat key.
        original = source.stat()
        source.write_text("bravo\n", encoding="utf-8")
        os.utime(
            source,
            ns=(original.st_atime_ns, original.st_mtime_ns + 1_000_000),
        )
        self.assertEqual(source.stat().st_size, original.st_size)
        self.assertNotEqual(export_cache.fingerprint_inputs(inputs), first)

        # Restoring the original stat tuple hits the same key again.
        after_mtime = export_cache.fingerprint_inputs(inputs)
        os.utime(source, ns=(original.st_atime_ns, original.st_mtime_ns))
        self.assertEqual(export_cache.fingerprint_inputs(inputs), first)
        self.assertNotEqual(after_mtime, first)

        # A size change also invalidates even with the original mtime.
        source.write_text("bravo-extra\n", encoding="utf-8")
        os.utime(source, ns=(original.st_atime_ns, original.st_mtime_ns))
        self.assertNotEqual(export_cache.fingerprint_inputs(inputs), first)

    def test_compute_key_accepts_precomputed_digests_without_hashing(self) -> None:
        source = self.tmp / "source.csv"
        payload = b"date,plays\n2025-01-01,3\n"
        source.write_bytes(payload)
        digest = hashlib.sha256(payload).hexdigest()
        precomputed = {source: (len(payload), digest)}

        expected_fp = export_cache.fingerprint_inputs([("daily", source)])
        with mock.patch.object(
            private_io,
            "file_digest_cached",
            side_effect=AssertionError("stat key must not hash precomputed inputs"),
        ):
            self.assertEqual(
                export_cache.fingerprint_inputs(
                    [("daily", source)], precomputed_digests=precomputed
                ),
                expected_fp,
            )
            self.assertEqual(
                export_cache.fingerprint_inputs(
                    [("daily", source)],
                    precomputed_digests={str(source): (len(payload), digest)},
                ),
                expected_fp,
            )

        key = export_cache.compute_key(
            "sample", 1, inputs=[("daily", source)], options={}, modules=[]
        )
        precomputed_key = export_cache.compute_key(
            "sample",
            1,
            inputs=[("daily", source)],
            options={},
            modules=[],
            precomputed_digests=precomputed,
        )
        self.assertEqual(precomputed_key, key)

    def test_code_fingerprint_uses_stat_and_invalidates_on_size_or_mtime(
        self,
    ) -> None:
        module_path = self.tmp / "fake_module.py"
        module_path.write_text("version = 1\n", encoding="utf-8")
        module = type(
            "FakeModule",
            (),
            {"__name__": "fake_module", "__file__": str(module_path)},
        )

        with mock.patch.object(
            private_io,
            "file_digest_cached",
            side_effect=AssertionError("code fingerprint must not hash"),
        ), mock.patch.object(
            hashlib,
            "file_digest",
            side_effect=AssertionError("code fingerprint must not hash"),
        ):
            first = export_cache.code_fingerprint([module])
            second = export_cache.code_fingerprint([module])
        self.assertEqual(first, second)

        module_stat = module_path.stat()
        os.utime(
            module_path,
            ns=(module_stat.st_atime_ns, module_stat.st_mtime_ns + 1_000_000),
        )
        self.assertNotEqual(export_cache.code_fingerprint([module]), first)

        module_path.write_text("version = 2-extra\n", encoding="utf-8")
        os.utime(
            module_path,
            ns=(module_stat.st_atime_ns, module_stat.st_mtime_ns + 2_000_000),
        )
        self.assertNotEqual(export_cache.code_fingerprint([module]), first)

    def test_raw_duckdb_stream_store_and_restore_byte_parity(self) -> None:
        source = self.tmp / "snapshot.duckdb"
        payload = b"SQLite format 3\x00" + bytes(range(256)) * 4096
        source.write_bytes(payload)
        key = export_cache.compute_key(
            "snapshot", 1, inputs=[("db", source)], options={}, modules=[]
        )
        self.assertTrue(
            export_cache.store_cached(
                "snapshot",
                1,
                key,
                {},
                source_paths={"duckdb": source},
                root=self.root,
            )
        )
        entry = self.root / "snapshot" / key
        stored = entry / "duckdb.gz"
        self.assertEqual(stored.read_bytes(), payload)
        self.assertEqual(stat.S_IMODE(stored.stat().st_mode), 0o600)
        manifest = json.loads(
            (entry / "manifest.json").read_text(encoding="utf-8")
        )
        self.assertEqual(manifest["files"]["duckdb"]["encoding"], "raw")
        self.assertEqual(manifest["files"]["duckdb"]["size"], len(payload))
        self.assertEqual(
            manifest["files"]["duckdb"]["sha256"],
            hashlib.sha256(payload).hexdigest(),
        )

        destination = self.tmp / "restored" / "listening.duckdb"
        self.assertEqual(
            export_cache.restore_cached_files(
                "snapshot",
                1,
                key,
                ["duckdb"],
                {"duckdb": destination},
                root=self.root,
            ),
            {},
        )
        self.assertEqual(destination.read_bytes(), payload)
        self.assertEqual(stat.S_IMODE(destination.stat().st_mode), 0o600)
        self.assertEqual(
            [p.name for p in destination.parent.iterdir() if p.name.endswith(".tmp")],
            [],
        )

        stored.write_bytes(b"corrupt raw bytes")
        destination.write_bytes(b"sentinel")
        self.assertIsNone(
            export_cache.restore_cached_files(
                "snapshot",
                1,
                key,
                ["duckdb"],
                {"duckdb": destination},
                root=self.root,
            )
        )
        self.assertEqual(destination.read_bytes(), b"sentinel")

    def test_skip_names_and_manifest_summary(self) -> None:
        source = self.tmp / "input.csv"
        source.write_text("col\nval\n", encoding="utf-8")
        key = export_cache.compute_key(
            "summary_test", 1, inputs=[("src", source)], options={}, modules=[]
        )
        self.assertTrue(
            export_cache.store_cached(
                "summary_test",
                1,
                key,
                {"big": b"x" * 1024, "small": b"ok"},
                summary={"count": 7},
                root=self.root,
            )
        )
        summary: dict[str, object] = {}
        entry = self.root / "summary_test" / key
        real_read_bytes = Path.read_bytes

        def guarded_read_bytes(path: Path) -> bytes:
            if path.name == "big.gz":
                raise AssertionError("skip_names should not read big.gz")
            return real_read_bytes(path)

        with mock.patch.object(Path, "read_bytes", guarded_read_bytes):
            loaded = export_cache.load_cached(
                "summary_test",
                1,
                key,
                ["big", "small"],
                root=self.root,
                skip_names=("big",),
                summary_out=summary,
            )
        self.assertEqual(loaded, {"small": b"ok"})
        self.assertEqual(summary, {"count": 7})

        (entry / "big.gz").unlink()
        self.assertIsNone(
            export_cache.load_cached(
                "summary_test",
                1,
                key,
                ["big", "small"],
                root=self.root,
                skip_names=("big",),
            )
        )


if __name__ == "__main__":
    unittest.main()
