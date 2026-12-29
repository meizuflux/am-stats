#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/event_cache.py and ML integration.

No personal data, real exports, or real ML splits are used.
"""

from __future__ import annotations

import csv
import gzip
import json
import os
import stat
import sys
import tempfile
import tracemalloc
import unittest
import zipfile
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.storage import event_cache  # noqa: E402
from amstats.ingestion import events  # noqa: E402
from amstats.discovery import ml_data  # noqa: E402

FIELDS = [
    "Event Type",
    "Media Type",
    "Event Start Timestamp",
    "Event End Timestamp",
    "UTC Offset In Seconds",
    "Play Duration Milliseconds",
    "Media Duration In Milliseconds",
    "End Reason Type",
    "Device Identifier",
    "Device Type",
    "Transition Type",
    "User's Transition Type",
    "Item Type",
    "Container Type",
    "Shuffle Play",
    "Auto Play",
    "Song Name",
    "Album Name",
]

TRACKS = [
    {"Title": "Alpha", "Album": "First", "Artist": "Artist One", "Genre": "Rock"},
    {"Title": "Beta", "Album": "Second", "Artist": "Artist Two", "Genre": "Pop"},
]

DAILY_ROWS = [{"Track Description": "Daily Artist - Daily Song", "Date Played": "20250102"}]


def base_row(**overrides: str) -> dict[str, str]:
    row = {
        "Event Type": "PLAY_END",
        "Media Type": "AUDIO",
        "Event Start Timestamp": "2025-01-01T00:00:10Z",
        "Event End Timestamp": "",
        "UTC Offset In Seconds": "0",
        "Play Duration Milliseconds": "60000",
        "Media Duration In Milliseconds": "60000",
        "End Reason Type": "NATURAL_END_OF_TRACK",
        "Device Identifier": "devA",
        "Device Type": "IPHONE",
        "Transition Type": "",
        "User's Transition Type": "",
        "Item Type": "ITUNES_STORE_CONTENT",
        "Container Type": "ALBUM",
        "Shuffle Play": "SHUFFLE_OFF",
        "Auto Play": "AUTO_ON",
        "Song Name": "Alpha",
        "Album Name": "First",
    }
    row.update(overrides)
    return row


def synthetic_rows() -> list[dict[str, str]]:
    return [
        base_row(),  # row 0: eligible
        base_row(
            **{
                "Event Start Timestamp": "2025-01-01T01:00:00Z",
                "Play Duration Milliseconds": "20000",
                "Media Duration In Milliseconds": "20000",
                "Song Name": "Beta",
                "Album Name": "Second",
                "Device Identifier": "devB",
                "Container Type": "",
                "Shuffle Play": "SHUFFLE_UNKNOWN",
                "Auto Play": "AUTO_OFF",
            },
        ),  # row 1: valid Event but under 30 s (excluded only by ML filter)
        base_row(**{"Event Type": "PLAY_START"}),  # row 2: ignored non-qualifying row
        base_row(
            **{
                "Event Start Timestamp": "2025-01-01T02:00:00Z",
                "Play Duration Milliseconds": "60000",
                "Media Duration In Milliseconds": "60000",
                "Song Name": "",
                "Album Name": "",
                "Item Type": "STREAM",
            }
        ),  # row 3: valid Event with unknown track/structural type (unfiltered cache)
        base_row(
            **{
                "Event Start Timestamp": "2025-01-02T05:00:00Z",
                "UTC Offset In Seconds": "3600",
                "Play Duration Milliseconds": "30000",
                "Media Duration In Milliseconds": "30000",
                "Song Name": "Daily Song",
                "Album Name": "Missing",
                "Container Type": "",
            }
        ),  # row 4: eligible Daily Tracks fallback, exact 30 s boundary
    ]


def write_export(
    root: Path,
    rows: list[dict[str, str]] | None = None,
    *,
    daily: bool = True,
) -> Path:
    activity = root / "Apple Music Activity"
    activity.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(activity / "Apple Music Library Tracks.json.zip", "w") as archive:
        archive.writestr("tracks.json", json.dumps(TRACKS))
    with open(activity / "Apple Music Play Activity.csv", "w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=FIELDS)
        writer.writeheader()
        writer.writerows(synthetic_rows() if rows is None else rows)
    if daily:
        with open(
            activity / "Apple Music - Play History Daily Tracks.csv",
            "w",
            encoding="utf-8",
            newline="",
        ) as handle:
            writer = csv.DictWriter(handle, fieldnames=["Track Description", "Date Played"])
            writer.writeheader()
            writer.writerows(DAILY_ROWS)
    with open(activity / "Apple Music Library Playlists.json.zip", "wb") as handle:
        handle.write(b"placeholder")
    return root


def rewrite_activity_csv(
    activity: Path, rows: list[dict[str, str]], *, mtime_ns: int | None = None
) -> None:
    """Atomically replace the CSV, optionally setting an explicit mtime."""
    target = activity / "Apple Music Play Activity.csv"
    original_stat = target.stat()
    temporary = activity / ".replacement.csv"
    with open(temporary, "w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=FIELDS)
        writer.writeheader()
        writer.writerows(rows)
    os.replace(temporary, target)
    if mtime_ns is not None:
        os.utime(target, ns=(original_stat.st_atime_ns, mtime_ns))


def events_equal(left: list[events.Event], right: list[events.Event]) -> bool:
    return [
        (type(e).__name__, tuple(getattr(e, name) for name in event_cache._EVENT_FIELDS))
        for e in left
    ] == [
        (type(e).__name__, tuple(getattr(e, name) for name in event_cache._EVENT_FIELDS))
        for e in right
    ]


class EventCacheTestCase(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.source = write_export(self.tmp / "export")
        self.cache = self.tmp / "private-cache" / "events.json.gz"
        self.activity = self.source / "Apple Music Activity"
        patcher = mock.patch.dict(os.environ, {}, clear=False)
        patcher.start()
        self.addCleanup(patcher.stop)
        os.environ.pop(event_cache.ENV_CACHE, None)
        os.environ.pop(event_cache.ENV_REFRESH, None)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def load_source(self) -> list[events.Event]:
        return events.load_events(self.source)

    def test_cold_warm_parity_and_private_file(self) -> None:
        expected = self.load_source()
        self.assertEqual(len(expected), 4)
        self.assertEqual([event.row for event in expected], [0, 1, 3, 4])

        with mock.patch.object(
            event_cache.events_module, "load_events", wraps=events.load_events
        ) as source_loader:
            cold = event_cache.load_events(self.source, cache_path=self.cache)
            self.assertEqual(source_loader.call_count, 1)
            self.assertTrue(self.cache.is_file())
            warm = event_cache.load_events(self.source, cache_path=self.cache)
            self.assertEqual(source_loader.call_count, 1)  # warm hit avoided source

        self.assertTrue(events_equal(expected, cold))
        self.assertTrue(events_equal(expected, warm))
        self.assertEqual([type(e) for e in warm], [events.Event] * len(warm))
        self.assertEqual(stat.S_IMODE(self.cache.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(self.cache.parent.stat().st_mode), 0o700)
        self.assertEqual([p.name for p in self.cache.parent.iterdir()], [self.cache.name])

        raw = self.cache.read_bytes()
        self.assertEqual(raw[:2], b"\x1f\x8b")  # gzip, not pickle
        payload = json.loads(gzip.decompress(raw).decode("utf-8"))
        self.assertEqual(payload["schemaVersion"], event_cache.CACHE_SCHEMA_VERSION)
        self.assertEqual(payload["columns"], list(event_cache._EVENT_FIELDS))
        self.assertEqual(payload["eventCount"], 4)
        # Raw cache retains every exact Event before ML filtering/splitting.
        self.assertEqual(len(payload["events"]), len(expected))
        self.assertTrue(payload["sourceFingerprint"])
        self.assertTrue(payload["codeFingerprint"])

    def test_existing_cache_file_is_tightened_and_outside_parent_preserved(self) -> None:
        expected = self.load_source()
        cache_dir = self.tmp / "existing-cache"
        cache_dir.mkdir()
        os.chmod(cache_dir, 0o755)
        cache_path = cache_dir / "events.json.gz"

        event_cache.load_events(self.source, cache_path=cache_path)
        self.assertEqual(stat.S_IMODE(cache_path.stat().st_mode), 0o600)
        # Pre-existing caller-supplied directory outside analysis/local is not chmod'ed.
        self.assertEqual(stat.S_IMODE(cache_dir.stat().st_mode), 0o755)

        os.chmod(cache_path, 0o644)
        with mock.patch.object(
            event_cache.events_module, "load_events", wraps=events.load_events
        ) as source_loader:
            loaded = event_cache.load_events(self.source, cache_path=cache_path)
        self.assertEqual(source_loader.call_count, 0)
        self.assertTrue(events_equal(expected, loaded))
        self.assertEqual(stat.S_IMODE(cache_path.stat().st_mode), 0o600)

    def test_ml_integration_parity_and_unfiltered_cache(self) -> None:
        with mock.patch.object(
            event_cache.events_module, "load_events", wraps=events.load_events
        ) as source_loader:
            direct = ml_data.load_with_source(
                self.source, use_cache=False
            )
            cold = ml_data.load_with_source(self.source, cache_path=self.cache)
            self.assertEqual(source_loader.call_count, 2)
            warm = ml_data.load_with_source(self.source, cache_path=self.cache)
            self.assertEqual(source_loader.call_count, 2)

        self.assertEqual(direct, cold)
        self.assertEqual(direct, warm)
        listens, source_times, diagnostics = warm
        self.assertEqual([listen.track for listen in listens], [item.track for item in direct[0]])
        self.assertEqual(len(listens), 2)
        self.assertEqual(diagnostics["selection"]["eligible_listens"], 2)
        self.assertEqual(diagnostics["selection"]["excluded_under_30s"], 1)
        self.assertEqual(diagnostics["selection"]["excluded_unknown_track"], 1)
        self.assertTrue(source_times)

        payload = json.loads(gzip.decompress(self.cache.read_bytes()).decode("utf-8"))
        cached_rows = payload["events"]
        raw_events = self.load_source()
        self.assertEqual(len(cached_rows), len(raw_events), 4)
        self.assertEqual([row[0] for row in cached_rows], [0, 1, 3, 4])
        self.assertNotIn("listens", payload)
        self.assertNotIn("labels", payload)
        self.assertNotIn("model", payload)

    def test_cache_version_and_active_inputs_exclude_daily_tracks(self) -> None:
        self.assertEqual(event_cache.CACHE_SCHEMA_VERSION, 2)
        before = event_cache.source_fingerprint(self.activity)
        daily = self.activity / "Apple Music - Play History Daily Tracks.csv"
        original = daily.stat()
        daily.write_text(
            "Track Description,Date Played\nChanged Artist - Changed Song,20250103\n",
            encoding="utf-8",
        )
        os.utime(daily, ns=(original.st_atime_ns, original.st_mtime_ns + 1_000_000))
        self.assertEqual(event_cache.source_fingerprint(self.activity), before)
        self.assertEqual(
            [label for label, _name in event_cache._ACTIVE_SOURCE_INPUTS],
            ["play_activity", "library_tracks"],
        )

    def test_source_stat_change_invalidates_cache(self) -> None:
        expected_before = event_cache.load_events(self.source, cache_path=self.cache)
        self.assertEqual(expected_before[0].duration_ms, 60_000)

        csv_path = self.activity / "Apple Music Play Activity.csv"
        original_stat = csv_path.stat()
        changed_rows = synthetic_rows()
        changed_rows[0] = base_row(**{"Play Duration Milliseconds": "70000", "Media Duration In Milliseconds": "70000"})
        rewrite_activity_csv(
            self.activity,
            changed_rows,
            mtime_ns=original_stat.st_mtime_ns + 1_000_000,
        )
        self.assertEqual(csv_path.stat().st_size, original_stat.st_size)
        self.assertNotEqual(csv_path.stat().st_mtime_ns, original_stat.st_mtime_ns)

        with mock.patch.object(
            event_cache.events_module, "load_events", wraps=events.load_events
        ) as source_loader:
            after = event_cache.load_events(self.source, cache_path=self.cache)
        self.assertEqual(source_loader.call_count, 1)
        self.assertEqual(after[0].duration_ms, 70_000)
        self.assertEqual(ml_data.load(self.source, cache_path=self.cache)[0].duration_ms, 70_000)
        self.assertEqual(stat.S_IMODE(self.cache.stat().st_mode), 0o600)

        # A size change also invalidates even if the mtime is restored.
        current_stat = csv_path.stat()
        larger_rows = synthetic_rows()
        larger_rows[0] = base_row(
            **{
                "Play Duration Milliseconds": "700000",
                "Media Duration In Milliseconds": "700000",
            }
        )
        rewrite_activity_csv(
            self.activity,
            larger_rows,
            mtime_ns=current_stat.st_mtime_ns,
        )
        self.assertNotEqual(csv_path.stat().st_size, current_stat.st_size)
        with mock.patch.object(
            event_cache.events_module, "load_events", wraps=events.load_events
        ) as source_loader:
            sized = event_cache.load_events(self.source, cache_path=self.cache)
        self.assertEqual(source_loader.call_count, 1)
        self.assertEqual(sized[0].duration_ms, 700_000)

    def test_missing_and_corrupt_cache_gracefully_fallback(self) -> None:
        expected = self.load_source()
        self.assertFalse(self.cache.exists())
        self.assertTrue(events_equal(expected, event_cache.load_events(self.source, cache_path=self.cache)))

        corruptions = [
            b"",
            b"not gzip at all",
            self.cache.read_bytes()[:20],
            gzip.compress(b"{not json"),
            gzip.compress(b"[]"),
            gzip.compress(json.dumps({"schemaVersion": 999}).encode()),
        ]
        for content in corruptions:
            self.cache.write_bytes(content)
            with mock.patch.object(
                event_cache.events_module, "load_events", wraps=events.load_events
            ) as source_loader:
                loaded = event_cache.load_events(self.source, cache_path=self.cache)
            self.assertEqual(source_loader.call_count, 1)
            self.assertTrue(events_equal(expected, loaded))
            # Failed cache is atomically replaced by a fresh valid private cache.
            self.assertEqual(stat.S_IMODE(self.cache.stat().st_mode), 0o600)
            info = event_cache.cache_info(self.source, cache_path=self.cache)
            self.assertTrue(info["valid"])
            self.assertEqual(info["eventCount"], len(expected))

    def test_wrong_fingerprints_and_payload_validation_are_misses(self) -> None:
        expected = self.load_source()
        event_cache.load_events(self.source, cache_path=self.cache)
        original = json.loads(gzip.decompress(self.cache.read_bytes()).decode())
        mutations = [
            {"sourceFingerprint": "0" * 64},
            {"codeFingerprint": "0" * 64},
            {"schemaVersion": event_cache.CACHE_SCHEMA_VERSION + 1},
            {"columns": ["wrong"]},
            {"eventCount": 999},
            {"events": [["not", "valid"]]},
        ]
        for mutation in mutations:
            payload = dict(original)
            payload.update(mutation)
            self.cache.write_bytes(gzip.compress(json.dumps(payload).encode()))
            with mock.patch.object(
                event_cache.events_module, "load_events", wraps=events.load_events
            ) as source_loader:
                loaded = event_cache.load_events(self.source, cache_path=self.cache)
            self.assertEqual(source_loader.call_count, 1, mutation)
            self.assertTrue(events_equal(expected, loaded))

    def test_cache_write_failure_falls_back(self) -> None:
        expected = self.load_source()
        blocking_file = self.tmp / "not-a-directory"
        blocking_file.write_text("x", encoding="utf-8")
        impossible = blocking_file / "nested" / "events.json.gz"
        with mock.patch.object(
            event_cache.events_module, "load_events", wraps=events.load_events
        ) as source_loader:
            loaded = event_cache.load_events(self.source, cache_path=impossible)
        self.assertEqual(source_loader.call_count, 1)
        self.assertTrue(events_equal(expected, loaded))

        directory_as_cache = self.tmp / "directory-cache"
        directory_as_cache.mkdir()
        loaded = event_cache.load_events(self.source, cache_path=directory_as_cache)
        self.assertTrue(events_equal(expected, loaded))
        self.assertTrue(directory_as_cache.is_dir())

    def test_opt_out_refresh_and_environment_controls(self) -> None:
        with mock.patch.object(
            event_cache.events_module, "load_events", wraps=events.load_events
        ) as source_loader:
            opt_out = event_cache.load_events(
                self.source, cache_path=self.cache, use_cache=False
            )
            self.assertEqual(source_loader.call_count, 1)
            self.assertFalse(self.cache.exists())
            self.assertEqual(len(opt_out), 4)

            event_cache.load_events(self.source, cache_path=self.cache)
            self.assertEqual(source_loader.call_count, 2)
            event_cache.load_events(self.source, cache_path=self.cache)
            self.assertEqual(source_loader.call_count, 2)

            refreshed = event_cache.load_events(
                self.source, cache_path=self.cache, refresh=True
            )
            self.assertEqual(source_loader.call_count, 3)
            self.assertTrue(events_equal(opt_out, refreshed))

            os.environ[event_cache.ENV_CACHE] = "off"
            disabled = event_cache.load_events(self.source, cache_path=self.cache)
            self.assertEqual(source_loader.call_count, 4)
            self.assertTrue(events_equal(opt_out, disabled))
            self.assertIsNone(event_cache.resolve_cache_path())

            env_path = self.tmp / "env-cache" / "events.json.gz"
            os.environ[event_cache.ENV_CACHE] = str(env_path)
            self.assertEqual(event_cache.resolve_cache_path(), env_path)
            event_cache.load_events(self.source)
            self.assertEqual(source_loader.call_count, 5)
            self.assertTrue(env_path.is_file())
            event_cache.load_events(self.source)
            self.assertEqual(source_loader.call_count, 5)

            os.environ.pop(event_cache.ENV_CACHE)
            os.environ[event_cache.ENV_REFRESH] = "1"
            event_cache.load_events(self.source, cache_path=self.cache)
            self.assertEqual(source_loader.call_count, 6)

    def test_stale_derived_filter_state_not_cached(self) -> None:
        with mock.patch.object(ml_data, "SUBSTANTIAL_PLAY_MS", 30_000):
            before = ml_data.load(self.source, cache_path=self.cache)
        self.assertEqual(len(before), 2)
        self.assertTrue(self.cache.is_file())
        # Changing an ML-only selection constant must apply immediately to the
        # same cached raw events (cache holds no filtered listens/stale results).
        with mock.patch.object(ml_data, "SUBSTANTIAL_PLAY_MS", 15_000):
            after = ml_data.load(self.source, cache_path=self.cache)
        self.assertEqual(len(after), 3)
        self.assertEqual([item.duration_ms for item in after], [60_000, 20_000, 30_000])

    def test_missing_source_error_preserved_without_cache(self) -> None:
        missing = self.tmp / "does-not-exist"
        with self.assertRaises(events.EventsError):
            event_cache.load_events(missing, cache_path=self.cache)
        self.assertFalse(self.cache.exists())

    def test_events_cache_does_not_hold_fitted_or_split_state(self) -> None:
        first_events = ml_data.load(self.source, cache_path=self.cache)
        with mock.patch.object(
            event_cache.events_module, "load_events", side_effect=AssertionError("must hit")
        ):
            second_events = ml_data.load(self.source, cache_path=self.cache)
        self.assertEqual(first_events, second_events)
        self.assertIsNot(first_events[0], second_events[0])
        payload_keys = set(json.loads(gzip.decompress(self.cache.read_bytes()).decode()).keys())
        self.assertEqual(
            payload_keys,
            {
                "schemaVersion",
                "sourceFingerprint",
                "codeFingerprint",
                "columns",
                "eventCount",
                "events",
            },
        )

    def test_bounded_memory_warm_load(self) -> None:
        rows = [
            base_row(
                **{
                    "Event Start Timestamp": f"2025-01-01T00:{index // 60:02d}:{index % 60:02d}Z",
                    "Play Duration Milliseconds": "1000",
                    "Media Duration In Milliseconds": "1000",
                    "Song Name": "Alpha" if index % 2 else "Beta",
                    "Album Name": "First" if index % 2 else "Second",
                }
            )
            for index in range(2500)
        ]
        source = write_export(self.tmp / "large-export", rows)
        cache = self.tmp / "large-cache" / "events.json.gz"
        expected = event_cache.load_events(source, cache_path=cache)
        self.assertEqual(len(expected), 2500)
        tracemalloc.start()
        try:
            warm = event_cache.load_events(source, cache_path=cache)
            _current, peak = tracemalloc.get_traced_memory()
        finally:
            tracemalloc.stop()
        self.assertEqual(len(warm), 2500)
        # Synthetic 2.5k-event warm load stays well under a conservative bound.
        self.assertLess(peak, 32 * 1024 * 1024)


if __name__ == "__main__":
    unittest.main()
