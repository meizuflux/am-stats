#!/usr/bin/env python3
"""Focused synthetic tests for export-cache hashing memoization and raw streams."""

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

    def test_fingerprint_inputs_memoizes_and_rehashes_same_size_same_mtime_edit(
        self,
    ) -> None:
        source = self.tmp / "source.csv"
        source.write_text("alpha\n", encoding="utf-8")
        inputs = [("daily", source)]
        calls: list[str] = []
        original_file_digest = hashlib.file_digest

        def counting_file_digest(handle, algorithm):
            calls.append(str(handle.name))
            return original_file_digest(handle, algorithm)

        with mock.patch.object(
            private_io.hashlib, "file_digest", side_effect=counting_file_digest
        ):
            first = export_cache.fingerprint_inputs(inputs)
            second = export_cache.fingerprint_inputs(inputs)
        self.assertEqual(first, second)
        self.assertEqual(calls, [str(source)])

        original = source.stat()
        source.write_text("bravo\n", encoding="utf-8")
        os.utime(source, ns=(original.st_atime_ns, original.st_mtime_ns))
        self.assertEqual(source.stat().st_size, original.st_size)
        self.assertEqual(source.stat().st_mtime_ns, original.st_mtime_ns)
        with mock.patch.object(
            private_io.hashlib, "file_digest", side_effect=counting_file_digest
        ):
            third = export_cache.fingerprint_inputs(inputs)
        self.assertNotEqual(third, first)
        self.assertEqual(calls, [str(source), str(source)])

    def test_compute_key_precomputed_digests_and_fallback_on_size_mismatch(
        self,
    ) -> None:
        source = self.tmp / "source.csv"
        payload = b"date,plays\n2025-01-01,3\n"
        source.write_bytes(payload)
        digest = hashlib.sha256(payload).hexdigest()
        precomputed = {source: (len(payload), digest)}

        expected_fp = export_cache.fingerprint_inputs([("daily", source)])
        with mock.patch.object(
            private_io,
            "file_digest_cached",
            side_effect=AssertionError("precomputed digest should be reused"),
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

        fallback_calls: list[str] = []
        real_digest = private_io.file_digest_cached

        def counting_digest(path):
            fallback_calls.append(str(path))
            return real_digest(path)

        with mock.patch.object(
            private_io, "file_digest_cached", side_effect=counting_digest
        ):
            self.assertEqual(
                export_cache.fingerprint_inputs(
                    [("daily", source)],
                    precomputed_digests={source: (len(payload) + 1, digest)},
                ),
                expected_fp,
            )
        self.assertEqual(fallback_calls, [str(source)])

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

    def test_code_fingerprint_reuses_module_digest_and_invalidates_content(
        self,
    ) -> None:
        module_path = self.tmp / "fake_module.py"
        module_path.write_text("version = 1\n", encoding="utf-8")
        module = type(
            "FakeModule",
            (),
            {"__name__": "fake_module", "__file__": str(module_path)},
        )
        calls: list[str] = []
        original_file_digest = hashlib.file_digest

        def counting_file_digest(handle, algorithm):
            calls.append(str(handle.name))
            return original_file_digest(handle, algorithm)

        with mock.patch.object(
            private_io.hashlib, "file_digest", side_effect=counting_file_digest
        ):
            first = export_cache.code_fingerprint([module])
            first_calls = len(calls)
            second = export_cache.code_fingerprint([module])
        self.assertEqual(first, second)
        self.assertEqual(len(calls), first_calls)
        self.assertGreaterEqual(first_calls, 2)

        module_path.write_text("version = 2\n", encoding="utf-8")
        with mock.patch.object(
            private_io.hashlib, "file_digest", side_effect=counting_file_digest
        ):
            third = export_cache.code_fingerprint([module])
        self.assertNotEqual(third, first)
        self.assertEqual(len(calls), first_calls + 1)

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


if __name__ == "__main__":
    unittest.main()
