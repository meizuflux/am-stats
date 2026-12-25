#!/usr/bin/env python3
"""Synthetic offline tests for analysis/catalog_metadata.py.

Uses temporary synthetic exports and mock cache JSON only: no live network
queries, no real export reads, no credentials, and no personal data.
"""

from __future__ import annotations

import contextlib
import csv
import io
import json
import sys
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path

_THIS_DIR = Path(__file__).resolve().parent.parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats.ingestion import catalog_metadata  # noqa: E402
from amstats.ingestion import library  # noqa: E402

NOW_ISO = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _cache_entry(
    cid: str,
    *,
    scope: str = "us",
    provider: str = "apple-music",
    status: str = "ok",
    name: str = "Song One",
    artist: str = "Artist A",
    album: str = "Album One",
    genres: list[str] | None = None,
    fetched_at: str = NOW_ISO,
    ttl_seconds: int = 999999,
) -> dict:
    record = {
        "provider": provider,
        "scope": scope,
        "catalogId": cid,
        "status": status,
        "lookupMethod": "catalog_songs_batch_id",
        "fetchedAt": fetched_at,
        "ttlSeconds": ttl_seconds,
    }
    if status == "ok":
        record["attributes"] = {
            "name": name,
            "artistName": artist,
            "albumName": album,
            "genreNames": genres if genres is not None else ["Pop", "Music"],
        }
    return record


def _write_fixture(root: Path) -> tuple[Path, Path]:
    activity = root / "Apple Music Activity"
    activity.mkdir(parents=True, exist_ok=True)
    for name in (
        library.TRACKS_ZIP,
        library.PLAYLISTS_ZIP,
        library.PLAY_ACTIVITY_CSV,
    ):
        (activity / name).write_bytes(b"")

    rows = [
        ("101", "20250102", "Artist A - Song One"),
        ("102", "20250102", "Expected Artist - Song Two"),
        ("103", "20250102", "Artist C - Song Three"),
        ("104", "20250102", "Artist D - Song Four"),
        ("105", "20250102", "Artist E - Song Five"),
        ("106", "20250102", "Artist F - Song Six"),
        ("107", "20250102", "Artist G - Song Seven"),
        ("108", "20250102", "Artist H - Song Eight"),
        ("109", "20250102", "Artist I - Song Nine"),
        ("110", "20250102", "Artist J - Song Ten"),
        ("111", "20250102", "Artist K - Song Eleven"),
        ("201", "20250103", "Artist L - Collision Song"),
        ("202", "20250103", "Artist L - Collision Song"),
        ("301", "20250104", "Artist M - Curly Song"),
    ]
    with open(activity / library.DAILY_TRACKS_CSV, "w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(
            handle,
            fieldnames=[
                "Track Identifier",
                "Date Played",
                "Track Description",
                "Country",
                "Hours",
                "Play Duration Milliseconds",
            ],
        )
        writer.writeheader()
        for cid, date_played, description in rows:
            writer.writerow(
                {
                    "Track Identifier": cid,
                    "Date Played": date_played,
                    "Track Description": description,
                    "Country": "US",
                    "Hours": "1",
                    "Play Duration Milliseconds": "180000",
                }
            )

    entries = {
        "apple-music:us:101": _cache_entry(
            "101", name="Song One", artist="Artist A", album="Album One"
        ),
        "apple-music:us:102": _cache_entry(
            "102", name="Song Two", artist="Wrong Artist", album="Album Two"
        ),
        "apple-music:us:103": _cache_entry(
            "103", name="Different Title", artist="Artist C", album="Album Three"
        ),
        "apple-music:us:104": _cache_entry(
            "104", name="Song Four", artist="Artist D", album=""
        ),
        "apple-music:us:105": _cache_entry(
            "105", name="Song Five", artist="Artist E", album="Album Five",
            genres=["Music"],
        ),
        "apple-music:us:106": _cache_entry(
            "106", name="Song Six", artist="Artist F", album="Album Six", genres=[]
        ),
        "apple-music:us:108": _cache_entry(
            "108", name="Song Eight", artist="Artist H", album="Album Eight", scope="gb"
        ),
        "apple-music:us:109": _cache_entry(
            "109", name="Song Nine", artist="Artist I", album="Album Nine", provider="other"
        ),
        "apple-music:us:110": _cache_entry(
            "110", name="Song Ten", artist="Artist J", album="Album Ten",
            fetched_at="2000-01-01T00:00:00Z", ttl_seconds=1,
        ),
        "apple-music:us:111": _cache_entry(
            "111", name="Song Eleven", artist="Artist K", album="Album Eleven", status="error"
        ),
        "apple-music:us:201": _cache_entry(
            "201", name="Collision Song", artist="Artist L", album="Album Collision"
        ),
        "apple-music:us:202": _cache_entry(
            "202", name="Collision Song", artist="Artist L", album="Album Collision"
        ),
        "apple-music:us:301": _cache_entry(
            "301", name="Curly Song", artist="Artist M", album="Album Curly",
            genres=["R&B/Soul"],
        ),
    }
    cache_path = root / "cache.json"
    cache_path.write_text(
        json.dumps({"schemaVersion": 1, "updatedAt": NOW_ISO, "entries": entries}),
        encoding="utf-8",
    )
    return activity, cache_path


class CatalogMetadataTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.activity, self.cache_path = _write_fixture(self.root)
        self.output_path = self.root / "catalog-metadata.json"
        self.summary = catalog_metadata.build_catalog_metadata(
            self.activity,
            storefront="us",
            cache_path=self.cache_path,
            output_path=self.output_path,
        )
        self.store = catalog_metadata.load(self.output_path)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_valid_lookup_with_optional_artist(self) -> None:
        self.assertEqual(
            self.store.lookup("2025-01-02", "Song One", "Album One", None),
            ("Artist A", "Pop"),
        )
        self.assertEqual(
            self.store.lookup("2025-01-02", "  SONG   one ", "album one", "artist a"),
            ("Artist A", "Pop"),
        )

    def test_lookup_rejects_album_artist_date_and_title_mismatch(self) -> None:
        self.assertEqual(self.store.lookup("2025-01-02", "Song One", "Other Album", None), (None, None))
        self.assertEqual(self.store.lookup("2025-01-02", "Song One", "", None), (None, None))
        self.assertEqual(
            self.store.lookup("2025-01-02", "Song One", "Album One", "Other Artist"),
            (None, None),
        )
        self.assertEqual(self.store.lookup("2025-01-03", "Song One", "Album One", None), (None, None))
        self.assertEqual(self.store.lookup("2025-01-02", "Song One!", "Album One", None), (None, None))

    def test_rejects_invalid_cache_entries_and_placeholders(self) -> None:
        cases = [
            "Song Two",
            "Song Three",
            "Song Four",
            "Song Five",
            "Song Six",
            "Song Seven",
            "Song Eight",
            "Song Nine",
            "Song Ten",
            "Song Eleven",
        ]
        for title in cases:
            with self.subTest(title=title):
                entry = self.store._entries.get(("2025-01-02", library.normalize_text(title)))
                self.assertIsNone(entry)

    def test_collision_is_rejected(self) -> None:
        self.assertIsNone(
            self.store._entries.get(("2025-01-03", library.normalize_text("Collision Song")))
        )
        reasons = self.summary["reasons"]
        self.assertEqual(reasons.get("daily_collisions_daily_utc_date_title"), 1)
        self.assertEqual(reasons.get("rejected:missing_or_placeholder_genre"), 2)

    def test_validated_and_unknown_counts(self) -> None:
        self.assertEqual(self.summary["validated"], 2)
        self.assertEqual(self.summary["indexedKeys"], 12)
        reasons = self.summary["reasons"]
        self.assertEqual(reasons.get("rejected:validation_failed:artist_conflict_with_daily_tracks"), 1)
        self.assertEqual(reasons.get("rejected:validation_failed:title_collision"), 1)
        self.assertEqual(reasons.get("rejected:missing_album"), 1)
        self.assertEqual(reasons.get("rejected:cache_miss_or_expired"), 2)
        self.assertEqual(reasons.get("rejected:wrong_storefront"), 1)
        self.assertEqual(reasons.get("rejected:wrong_provider"), 1)
        self.assertEqual(reasons.get("rejected:cache_status_not_ok"), 1)

    def test_load_rejects_bad_schema_and_missing_file(self) -> None:
        bad = self.root / "bad.json"
        bad.write_text(json.dumps({"schemaVersion": 99}), encoding="utf-8")
        with self.assertRaises(catalog_metadata.CatalogMetadataError):
            catalog_metadata.load(bad)
        with self.assertRaises(catalog_metadata.CatalogMetadataError):
            catalog_metadata.load(self.root / "absent.json")

    def test_cli_is_offline_and_aggregate_only(self) -> None:
        out = self.root / "cli-output.json"
        stdout = io.StringIO()
        with contextlib.redirect_stdout(stdout):
            code = catalog_metadata.main(
                [
                    "--input",
                    str(self.root),
                    "--storefront",
                    "us",
                    "--cache",
                    str(self.cache_path),
                    "--output",
                    str(out),
                ]
            )
        self.assertEqual(code, 0)
        text = stdout.getvalue()
        self.assertIn("validated=2", text)
        for secret in ("Artist A", "Song One", "Album One", "101"):
            self.assertNotIn(secret, text)
        self.assertTrue(out.is_file())
        self.assertEqual(
            catalog_metadata.load(out).lookup("2025-01-02", "Song One", "Album One", None),
            ("Artist A", "Pop"),
        )

    def test_wrong_storefront_cache_is_miss(self) -> None:
        other_output = self.root / "gb.json"
        summary = catalog_metadata.build_catalog_metadata(
            self.activity,
            storefront="gb",
            cache_path=self.cache_path,
            output_path=other_output,
        )
        self.assertEqual(summary["validated"], 0)
        self.assertEqual(catalog_metadata.load(other_output).lookup(
            "2025-01-02", "Song One", "Album One", None
        ), (None, None))


if __name__ == "__main__":
    unittest.main()
