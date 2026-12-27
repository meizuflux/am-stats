#!/usr/bin/env python3
"""Independent synthetic regression checks for caching, privacy, and ML leakage.

Uses temporary synthetic export fixtures only (zero personal data, zero real
ML test split). Runs baseline invariants immediately and auto-activates
``event_cache`` contract checks once ``analysis/event_cache.py`` is present.
"""

from __future__ import annotations

import concurrent.futures
import csv
import dataclasses
import importlib
import inspect
import json
import os
import stat
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

_THIS_DIR = Path(__file__).resolve().parent.parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats.ingestion import events  # noqa: E402
from amstats.ingestion import library  # noqa: E402
from experiments import ml_benchmark  # noqa: E402
from amstats.discovery import ml_data  # noqa: E402

try:
    event_cache = importlib.import_module("amstats.storage.event_cache")
except ModuleNotFoundError:
    event_cache = None

CSV_HEADERS = [
    "Event Type",
    "Media Type",
    "Event Start Timestamp",
    "UTC Offset In Seconds",
    "Play Duration Milliseconds",
    "End Reason Type",
    "Song Name",
    "Album Name",
    "Device Identifier",
    "Container Type",
    "Shuffle Play",
    "Auto Play",
    "Item Type",
    "IP Address",
    "Latitude",
    "Longitude",
]

SENTINEL_PII_IP = "198.51.100.77"
SENTINEL_PII_DEVICE = "RAW-DEVICE-SENTINEL-001"


def _write_synthetic_export(
    export_dir: Path,
    *,
    song_name: str = "Synth Track A",
    album_name: str = "Synth Album A",
    artist_name: str = "Synth Artist A",
    genre_name: str = "Synth Genre A",
    daily_artist: str = "Daily Synth Artist",
    duration_ms: int = 60_000,
    include_daily_fallback: bool = True,
    preserve_mtime: tuple[int, int] | None = None,
) -> dict[str, Path]:
    export_dir.mkdir(parents=True, exist_ok=True)
    tracks_zip = export_dir / library.TRACKS_ZIP
    activity_csv = export_dir / library.PLAY_ACTIVITY_CSV
    daily_csv = export_dir / library.DAILY_TRACKS_CSV

    tracks_payload = [
        {
            "Title": song_name,
            "Album": album_name,
            "Artist": artist_name,
            "Genre": genre_name,
        }
    ]
    tmp_zip = tracks_zip.with_suffix(".zip.tmp")
    with zipfile.ZipFile(tmp_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("Apple Music Library Tracks.json", json.dumps(tracks_payload))
    os.replace(tmp_zip, tracks_zip)

    rows = [
        {
            "Event Type": "PLAY_END",
            "Media Type": "AUDIO",
            "Event Start Timestamp": "2025-01-10T10:00:00Z",
            "UTC Offset In Seconds": "0",
            "Play Duration Milliseconds": str(duration_ms),
            "End Reason Type": "NATURAL_END_OF_TRACK",
            "Song Name": song_name,
            "Album Name": album_name,
            "Device Identifier": SENTINEL_PII_DEVICE,
            "Container Type": "LIBRARY",
            "Shuffle Play": "SHUFFLE_OFF",
            "Auto Play": "AUTO_OFF",
            "Item Type": "CATALOG_TRACK",
            "IP Address": SENTINEL_PII_IP,
            "Latitude": "0.0",
            "Longitude": "0.0",
        },
        {
            "Event Type": "PLAY_END",
            "Media Type": "AUDIO",
            "Event Start Timestamp": "2025-01-10T10:02:00Z",
            "UTC Offset In Seconds": "0",
            "Play Duration Milliseconds": "45000",
            "End Reason Type": "NATURAL_END_OF_TRACK",
            "Song Name": "Daily Only Track",
            "Album Name": "Unlisted Album",
            "Device Identifier": "",
            "Container Type": "",
            "Shuffle Play": "SHUFFLE_UNKNOWN",
            "Auto Play": "",
            "Item Type": "CATALOG_TRACK",
            "IP Address": SENTINEL_PII_IP,
            "Latitude": "0.0",
            "Longitude": "0.0",
        },
        {
            # Structural row that MUST still be present in unfiltered Event cache
            # before ml_data filters it out.
            "Event Type": "PLAY_END",
            "Media Type": "AUDIO",
            "Event Start Timestamp": "2025-01-10T10:05:00Z",
            "UTC Offset In Seconds": "0",
            "Play Duration Milliseconds": "15000",
            "End Reason Type": "NATURAL_END_OF_TRACK",
            "Song Name": song_name,
            "Album Name": album_name,
            "Device Identifier": SENTINEL_PII_DEVICE,
            "Container Type": "LIBRARY",
            "Shuffle Play": "SHUFFLE_ON",
            "Auto Play": "AUTO_ON",
            "Item Type": "STREAM",
            "IP Address": SENTINEL_PII_IP,
            "Latitude": "0.0",
            "Longitude": "0.0",
        },
    ]
    tmp_csv = activity_csv.with_suffix(".csv.tmp")
    with open(tmp_csv, "w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=CSV_HEADERS)
        writer.writeheader()
        writer.writerows(rows)
    os.replace(tmp_csv, activity_csv)

    daily_rows = (
        [{"Track Description": f"{daily_artist} - Daily Only Track", "Date Played": "20250110"}]
        if include_daily_fallback
        else []
    )
    tmp_daily = daily_csv.with_suffix(".csv.tmp")
    with open(tmp_daily, "w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=["Track Description", "Date Played"])
        writer.writeheader()
        writer.writerows(daily_rows)
    os.replace(tmp_daily, daily_csv)

    if preserve_mtime is not None:
        for path in (tracks_zip, activity_csv, daily_csv):
            os.utime(path, ns=preserve_mtime)

    return {
        "tracks_zip": tracks_zip,
        "activity_csv": activity_csv,
        "daily_csv": daily_csv,
    }


def _find_event_cache_loader():
    """Locate the public load function if event_cache exposes one."""
    if event_cache is None:
        return None
    for name in ("load_events", "load_events_cached", "load"):
        fn = getattr(event_cache, name, None)
        if callable(fn):
            return fn
    return None


def _call_event_cache(fn, export_dir: Path, cache_path: Path, **extra):
    """Invoke event_cache loader using its actual signature without guessing."""
    sig = inspect.signature(fn)
    params = sig.parameters
    kwargs = {}
    if "cache_path" in params:
        kwargs["cache_path"] = cache_path
    elif "cache_file" in params:
        kwargs["cache_file"] = cache_path
    elif "cache_dir" in params:
        kwargs["cache_dir"] = cache_path.parent
    for k, v in extra.items():
        if k in params:
            kwargs[k] = v
    return fn(export_dir, **kwargs)


class BaselineEventAndLeakageRegressionTest(unittest.TestCase):
    """Baseline checks that always run on synthetic data."""

    def test_events_contract_keeps_unfiltered_fields_and_drops_pii(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            export_dir = Path(tmp) / "export"
            _write_synthetic_export(export_dir)
            loaded = events.load_events(export_dir)

        self.assertEqual(len(loaded), 3)
        expected_fields = {
            "row",
            "start_ms",
            "duration_ms",
            "offset_s",
            "device",
            "track",
            "context",
            "end_reason",
            "genre",
            "artist",
            "shuffle",
            "autoplay",
            "crossfade",
            "item_type",
        }
        actual_fields = {f.name for f in dataclasses.fields(events.Event)}
        self.assertEqual(actual_fields, expected_fields)

        # Raw PII must never enter Event objects.
        for ev in loaded:
            blob = repr(ev)
            self.assertNotIn(SENTINEL_PII_IP, blob)
            self.assertNotIn(SENTINEL_PII_DEVICE, blob)

        # Unknown flags stay None, structural item_type stays unfiltered in Event.
        self.assertIsNone(loaded[1].shuffle)
        self.assertIsNone(loaded[1].autoplay)
        self.assertEqual(loaded[2].item_type, "STREAM")
        self.assertEqual(loaded[1].artist, "Daily Synth Artist")

    def test_ml_data_filters_only_after_event_load_and_conservation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            export_dir = Path(tmp) / "export"
            _write_synthetic_export(export_dir)
            raw_events = events.load_events(export_dir)
            listens, source_times, diag = ml_data.load_with_source(export_dir)

        self.assertEqual(len(raw_events), 3)
        self.assertEqual(diag["selection"]["source_segments"], 3)
        self.assertEqual(diag["selection"]["excluded_structural_item_type"], 1)
        self.assertEqual(diag["selection"]["eligible_listens"], 2)
        self.assertEqual(len(listens), 2)
        self.assertEqual(source_times, sorted(source_times))

    def test_ml_split_purges_crossing_and_overlapping_events(self) -> None:
        from amstats.discovery.ml_contract import Listen

        # Construct synthetic sessions where a session crosses train/validation.
        items = [
            Listen("t1", 1, 0, 60_000, 60_000, False, False),
            Listen("t2", 1, 70_000, 130_000, 60_000, False, False),
            Listen("t3", 2, 140_000, 200_000, 60_000, False, False),
            Listen("t4", 2, 210_000, 270_000, 60_000, False, False),
            Listen("t5", 3, 280_000, 340_000, 60_000, False, False),
            Listen("t6", 3, 350_000, 410_000, 60_000, False, False),
            Listen("t7", 4, 420_000, 480_000, 60_000, False, False),
            Listen("t8", 4, 490_000, 550_000, 60_000, False, False),
            Listen("t9", 5, 560_000, 620_000, 60_000, False, False),
            Listen("t10", 5, 630_000, 690_000, 60_000, False, False),
        ]
        # Force an overlapping interval from session 1 into session 4's window.
        items.append(Listen("t0", 1, 0, 450_000, 450_000, False, False))
        split = ml_benchmark.split_listens(items)
        train_sessions = {x.session for x in split.train}
        val_sessions = {x.session for x in split.validation}
        test_sessions = {x.session for x in split.test}
        self.assertFalse(train_sessions & val_sessions)
        self.assertFalse(train_sessions & test_sessions)
        self.assertFalse(val_sessions & test_sessions)
        self.assertGreaterEqual(
            split.purged_crossing_events + split.purged_training_overlap_events, 1
        )

    def test_ml_data_monkeypatch_remains_supported(self) -> None:
        @dataclasses.dataclass
        class MinimalEvent:
            row: int
            start_ms: int
            duration_ms: int
            track: str | None = "trk_patch"
            device: str | None = None
            context: str | None = None
            end_reason: str = "NATURAL_END_OF_TRACK"
            shuffle: bool | None = None
            autoplay: bool | None = None
            crossfade: bool = False
            item_type: str | None = "CATALOG_TRACK"

        patched = [MinimalEvent(row=0, start_ms=0, duration_ms=40_000)]
        with mock.patch.object(ml_data.events_module, "load_events", return_value=patched):
            listens, _times, diag = ml_data.load_with_source(Path("nonexistent-unused"))
        self.assertEqual(len(listens), 1)
        self.assertEqual(diag["selection"]["source_segments"], 1)


@unittest.skipIf(event_cache is None, "analysis/event_cache.py not merged yet")
class EventCacheContractRegressionTest(unittest.TestCase):
    """Independent contract tests auto-activated once cacheevents merges."""

    def test_no_pickle_imported_or_used_in_event_cache(self) -> None:
        source = Path(event_cache.__file__).read_text(encoding="utf-8")
        self.assertNotIn("import pickle", source)
        self.assertNotIn("from pickle", source)
        self.assertNotIn("import marshal", source)
        self.assertNotIn("import shelve", source)

    def test_cold_warm_parity_and_private_permissions(self) -> None:
        loader = _find_event_cache_loader()
        self.assertIsNotNone(loader, "event_cache must expose load_events/load")
        with tempfile.TemporaryDirectory() as tmp:
            export_dir = Path(tmp) / "export"
            cache_dir = Path(tmp) / "cache"
            cache_dir.mkdir(mode=0o700)
            cache_path = cache_dir / "events.cache"
            _write_synthetic_export(export_dir)

            expected = events.load_events(export_dir)
            cold = _call_event_cache(loader, export_dir, cache_path)
            warm = _call_event_cache(loader, export_dir, cache_path)
            self.assertEqual(cold, expected)
            self.assertEqual(warm, expected)

            created = [p for p in cache_dir.rglob("*") if p.is_file()]
            self.assertTrue(created, "Expected cache file to be created under cache_dir")
            for f in created:
                mode = stat.S_IMODE(f.stat().st_mode)
                self.assertEqual(mode & 0o077, 0, f"Cache file {f.name} must not be group/world accessible (mode={oct(mode)})")
                raw = f.read_bytes()
                self.assertNotIn(SENTINEL_PII_IP.encode(), raw)
                self.assertNotIn(SENTINEL_PII_DEVICE.encode(), raw)

    def test_invalidates_on_stat_change_all_inputs(self) -> None:
        loader = _find_event_cache_loader()
        self.assertIsNotNone(loader)
        fixed_ns = 1_736_500_000_000_000_000
        with tempfile.TemporaryDirectory() as tmp:
            export_dir = Path(tmp) / "export"
            cache_dir = Path(tmp) / "cache"
            cache_dir.mkdir(mode=0o700)
            cache_path = cache_dir / "events.cache"

            # 1) Baseline
            _write_synthetic_export(
                export_dir,
                artist_name="Synth Artist A",
                daily_artist="Daily Artist A",
                duration_ms=60_000,
                preserve_mtime=(fixed_ns, fixed_ns),
            )
            e1 = _call_event_cache(loader, export_dir, cache_path)
            self.assertEqual(e1[0].duration_ms, 60_000)

            # 2) Same byte length + changed mtime in Play Activity CSV
            paths = _write_synthetic_export(
                export_dir,
                artist_name="Synth Artist A",
                daily_artist="Daily Artist A",
                duration_ms=70_000,
                preserve_mtime=(fixed_ns, fixed_ns),
            )
            os.utime(
                paths["activity_csv"],
                ns=(fixed_ns, fixed_ns + 1_000_000),
            )
            e2 = _call_event_cache(loader, export_dir, cache_path)
            self.assertEqual(e2[0].duration_ms, 70_000, "Must invalidate after Play Activity CSV mtime change")

            # 3) Same byte length + changed mtime in Tracks zip
            paths = _write_synthetic_export(
                export_dir,
                artist_name="Synth Artist B",
                daily_artist="Daily Artist A",
                duration_ms=70_000,
                preserve_mtime=(fixed_ns, fixed_ns),
            )
            os.utime(
                paths["tracks_zip"],
                ns=(fixed_ns, fixed_ns + 2_000_000),
            )
            e3 = _call_event_cache(loader, export_dir, cache_path)
            self.assertEqual(e3[0].artist, "Synth Artist B", "Must invalidate after Library Tracks zip mtime change")

            # 4) Same byte length + changed mtime in Daily Tracks CSV
            paths = _write_synthetic_export(
                export_dir,
                artist_name="Synth Artist B",
                daily_artist="Daily Artist B",
                duration_ms=70_000,
                preserve_mtime=(fixed_ns, fixed_ns),
            )
            os.utime(
                paths["daily_csv"],
                ns=(fixed_ns, fixed_ns + 3_000_000),
            )
            e4 = _call_event_cache(loader, export_dir, cache_path)
            self.assertEqual(e4[1].artist, "Daily Artist B", "Must invalidate after Daily Tracks CSV mtime change")

            # 5) Size change in an input also invalidates.
            paths = _write_synthetic_export(
                export_dir,
                artist_name="Synth Artist B",
                daily_artist="Daily Artist C",
                duration_ms=700_000,
                preserve_mtime=(fixed_ns, fixed_ns),
            )
            self.assertEqual(paths["activity_csv"].stat().st_mtime_ns, fixed_ns)
            e5 = _call_event_cache(loader, export_dir, cache_path)
            self.assertEqual(e5[0].duration_ms, 700_000, "Must invalidate after Play Activity CSV size change")

    def test_corrupt_and_truncated_cache_falls_back_cleanly(self) -> None:
        loader = _find_event_cache_loader()
        self.assertIsNotNone(loader)
        with tempfile.TemporaryDirectory() as tmp:
            export_dir = Path(tmp) / "export"
            cache_dir = Path(tmp) / "cache"
            cache_dir.mkdir(mode=0o700)
            cache_path = cache_dir / "events.cache"
            _write_synthetic_export(export_dir)
            expected = events.load_events(export_dir)

            _ = _call_event_cache(loader, export_dir, cache_path)
            created = [p for p in cache_dir.rglob("*") if p.is_file()]
            self.assertTrue(created)
            for payload in (b"", b"{broken", b"\x00\x01\x02\x03", b'{"schema_version": 999}'):
                for target in created:
                    target.write_bytes(payload)
                recovered = _call_event_cache(loader, export_dir, cache_path)
                self.assertEqual(recovered, expected)

    def test_concurrent_loads_have_zero_torn_reads_or_leftover_tmp(self) -> None:
        loader = _find_event_cache_loader()
        self.assertIsNotNone(loader)
        with tempfile.TemporaryDirectory() as tmp:
            export_dir = Path(tmp) / "export"
            cache_dir = Path(tmp) / "cache"
            cache_dir.mkdir(mode=0o700)
            cache_path = cache_dir / "events.cache"
            _write_synthetic_export(export_dir)
            expected = events.load_events(export_dir)

            with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
                futures = [
                    pool.submit(_call_event_cache, loader, export_dir, cache_path)
                    for _ in range(12)
                ]
                results = [f.result() for f in futures]

            for result in results:
                self.assertEqual(result, expected)
            leftovers = [p.name for p in cache_dir.rglob("*.tmp*")]
            self.assertEqual(leftovers, [], f"Found stray temp files: {leftovers}")


if __name__ == "__main__":
    unittest.main()
