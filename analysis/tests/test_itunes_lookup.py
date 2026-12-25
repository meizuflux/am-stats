#!/usr/bin/env python3
"""Mock-only tests for analysis/itunes_lookup.py and the eligible-ID callback."""

from __future__ import annotations

import csv
import io
import json
import stat
import sys
import tempfile
import unittest
import urllib.parse
import zipfile
from contextlib import redirect_stdout, redirect_stderr
from pathlib import Path

_THIS_DIR = Path(__file__).resolve().parent.parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats.identity import enrichment  # noqa: E402
from amstats.identity import itunes_lookup  # noqa: E402
from amstats.ingestion import library  # noqa: E402


class FakeHttp:
    def __init__(self, responses: list[object]) -> None:
        self._responses = list(responses)
        self.calls: list[tuple[str, dict[str, str]]] = []

    def __call__(
        self, url: str, headers: dict[str, str], timeout: float
    ) -> tuple[int, dict[str, str], str]:
        self.calls.append((url, dict(headers)))
        if not self._responses:
            raise AssertionError("Unexpected extra HTTP call")
        item = self._responses.pop(0)
        if isinstance(item, Exception):
            raise item
        return item  # type: ignore[return-value]


class FakeClock:
    def __init__(self, start: float = 1_700_000_000.0) -> None:
        self.now = start
        self.sleeps: list[float] = []

    def time(self) -> float:
        return self.now

    def sleep(self, seconds: float) -> None:
        self.sleeps.append(seconds)
        self.now += seconds


def _write_synthetic_export(root: Path) -> Path:
    act = root / "Apple Music Activity"
    act.mkdir(parents=True, exist_ok=True)
    tracks = [
        {
            "Title": "Known Song",
            "Album": "Known Album",
            "Artist": "Known Artist",
            "Genre": "Rock",
            "Track Duration": 180000,
            "Apple Music Track Identifier": "1111111111",
            "Track Identifier": "10",
        }
    ]
    with zipfile.ZipFile(act / library.TRACKS_ZIP, "w") as zf:
        zf.writestr("Apple Music Library Tracks.json", json.dumps(tracks))
    with zipfile.ZipFile(act / library.PLAYLISTS_ZIP, "w") as zf:
        zf.writestr("Apple Music Library Playlists.json", json.dumps([]))

    play_cols = [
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
    play_rows = [
        ["PLAY_END", "AUDIO", "2026-10-20T12:00:00Z", "0", "180000", "180000", "Known Song", "Known Album", "ITUNES_STORE_CONTENT"],
        ["PLAY_END", "AUDIO", "2026-10-20T13:00:00Z", "0", "200000", "200000", "Mystery Song", "Mystery Album", "ITUNES_STORE_CONTENT"],
        ["PLAY_END", "AUDIO", "2026-10-20T14:00:00Z", "0", "150000", "150000", "Second Mystery", "Other Album", "ITUNES_STORE_CONTENT"],
    ]
    with open(act / library.PLAY_ACTIVITY_CSV, "w", encoding="utf-8", newline="") as f:
        w = csv.writer(f)
        w.writerow(play_cols)
        w.writerows(play_rows)

    daily_cols = [
        "Country",
        "Track Identifier",
        "Date Played",
        "Hours",
        "Play Duration Milliseconds",
        "Track Description",
    ]
    daily_rows = [
        ["us", "1111111111", "20261020", "12", "180000", "Known Artist - Known Song"],
        ["us", "2222222222", "20261020", "13", "200000", "Mystery Artist - Mystery Song"],
        ["us", "3333333333", "20261020", "14", "150000", "Other Artist - Second Mystery"],
    ]
    with open(act / library.DAILY_TRACKS_CSV, "w", encoding="utf-8", newline="") as f:
        w = csv.writer(f)
        w.writerow(daily_cols)
        w.writerows(daily_rows)
    return act


def _item(track_id: int | str, **extra: object) -> dict[str, object]:
    base: dict[str, object] = {
        "wrapperType": "track",
        "kind": "song",
        "trackId": track_id,
        "trackName": "Mock Song",
        "artistName": "Mock Artist",
        "collectionName": "Mock Album",
        "primaryGenreName": "Pop",
        "trackTimeMillis": 200000,
        "isrc": "usabc1234567",
        "artworkUrl30": "https://example.invalid/art30.jpg",
        "artworkUrl100": "https://example.invalid/art100.jpg",
        "previewUrl": "https://example.invalid/preview.m4a",
        "trackViewUrl": "https://example.invalid/track",
        "collectionViewUrl": "https://example.invalid/album",
    }
    base.update(extra)
    return base


class TestSanitizeAndCache(unittest.TestCase):
    def test_sanitize_drops_all_media_urls_and_keeps_allowlist(self) -> None:
        cleaned = itunes_lookup.sanitize_itunes_item(_item(12345))
        assert cleaned is not None
        self.assertEqual(cleaned["trackId"], "12345")
        self.assertEqual(cleaned["isrc"], "USABC1234567")
        self.assertEqual(cleaned["primaryGenreName"], "Pop")
        for key, value in cleaned.items():
            self.assertNotIn("Url", key)
            self.assertNotIn("example.invalid", str(value))
        self.assertIsNone(itunes_lookup.sanitize_itunes_item(_item("abc")))
        self.assertIsNone(itunes_lookup.sanitize_itunes_item({"trackId": True}))

    def test_cache_atomic_private_0600_provenance_and_ttl(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "nested" / "cache.json"
            clock = FakeClock()
            cache = itunes_lookup.ItunesLookupCache(path, clock=clock.time)
            cache.load()
            cache.put(
                cache.make_key("us", "123"),
                country="us",
                identifier="123",
                status="ok",
                attributes={"trackId": "123", "trackName": "Mock"},
            )
            cache.save()
            mode = stat.S_IMODE(path.stat().st_mode)
            self.assertEqual(mode, 0o600)
            data = json.loads(path.read_text(encoding="utf-8"))
            entry = data["entries"]["itunes-lookup:us:123"]
            self.assertEqual(entry["provenance"]["provider"], "itunes-lookup")
            self.assertEqual(entry["provenance"]["country"], "us")
            self.assertEqual(entry["lookupMethod"], "itunes_lookup_batch_id")
            self.assertEqual(entry["fetchedAt"], "2023-11-14T22:13:20Z")
            self.assertEqual(entry["ttlSeconds"], itunes_lookup.OK_TTL_SECONDS)
            # TTL expiry
            clock.now += itunes_lookup.OK_TTL_SECONDS + 1
            cache2 = itunes_lookup.ItunesLookupCache(path, clock=clock.time)
            cache2.load()
            self.assertIsNone(cache2.get(cache2.make_key("us", "123")))

    def test_corrupt_cache_fails_safely_without_leaking(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "cache.json"
            path.write_text("{not json SECRET", encoding="utf-8")
            err = io.StringIO()
            with redirect_stderr(err), redirect_stdout(io.StringIO()):
                code = itunes_lookup.main(["--input", tmp, "--cache", str(path)], http_get=FakeHttp([]))
            self.assertEqual(code, 1)
            self.assertIn("unreadable", err.getvalue())
            self.assertNotIn("SECRET", err.getvalue())


class TestClient(unittest.TestCase):
    def test_batches_100_numeric_only_throttle_and_cache(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "cache.json"
            clock = FakeClock()
            cache = itunes_lookup.ItunesLookupCache(path, clock=clock.time)
            cache.load()
            ids: list[object] = [str(100000 + i) for i in range(205)]
            ids.extend(["bad", "-1", "  ", "", True, None, "100000"])
            responses = [
                (200, {}, json.dumps({"resultCount": 100, "results": [_item(100000 + i) for i in range(99)]})),
                (200, {}, json.dumps({"resultCount": 0, "results": []})),
                (200, {}, json.dumps({"resultCount": 5, "results": [_item(100200 + i) for i in range(5)]})),
            ]
            http = FakeHttp(responses)
            client = itunes_lookup.ItunesLookupClient(
                "us",
                http_get=http,
                sleep_fn=clock.sleep,
                clock=clock.time,
            )
            counts = client.fetch_by_ids(ids, cache)  # type: ignore[arg-type]
            self.assertEqual(len(http.calls), 3)
            self.assertEqual(counts["validIds"], 205)
            self.assertEqual(counts["batches_sent"], 3)
            self.assertEqual(counts["fetched_ok"], 104)
            self.assertEqual(counts["not_found"], 101)
            batch_lens = [
                len(urllib.parse.parse_qs(urllib.parse.urlparse(url).query)["id"][0].split(","))
                for url, _ in http.calls
            ]
            self.assertEqual(batch_lens, [100, 100, 5])
            self.assertEqual(clock.sleeps, [3.2, 3.2])
            for url, headers in http.calls:
                self.assertTrue(url.startswith("https://itunes.apple.com/lookup?"))
                self.assertIn("country=us", url)
                self.assertNotIn("Authorization", headers)
            cache.save()
            raw = path.read_text(encoding="utf-8")
            self.assertNotIn("example.invalid", raw)
            self.assertNotIn("previewUrl", raw)
            self.assertNotIn("artworkUrl", raw)
            self.assertNotIn("trackViewUrl", raw)
            data = json.loads(raw)
            self.assertEqual(data["entries"]["itunes-lookup:us:100000"]["status"], "ok")
            self.assertEqual(data["entries"]["itunes-lookup:us:100099"]["status"], "not_found")

            # Second run uses cache and makes no network calls.
            http2 = FakeHttp([])
            client2 = itunes_lookup.ItunesLookupClient(
                "us", http_get=http2, sleep_fn=clock.sleep, clock=clock.time
            )
            counts2 = client2.fetch_by_ids(ids, cache)  # type: ignore[arg-type]
            self.assertEqual(http2.calls, [])
            self.assertEqual(counts2["cache_hit"], 205)

    def test_retry_429_and_safe_failures(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "cache.json"
            clock = FakeClock()
            cache = itunes_lookup.ItunesLookupCache(path, clock=clock.time)
            cache.load()
            http = FakeHttp(
                [
                    (429, {"retry-after": "1.5"}, "{}"),
                    (200, {}, json.dumps({"results": [_item(1)]})),
                    (200, {}, json.dumps({"results": []})),
                    (500, {}, "{}"),
                    (500, {}, "{}"),
                    (500, {}, "{}"),
                    (200, {}, "not json"),
                    OSError("network down"),
                    OSError("network down"),
                    OSError("network down"),
                ]
            )
            client = itunes_lookup.ItunesLookupClient(
                "us", http_get=http, sleep_fn=clock.sleep, clock=clock.time
            )
            totals = {"batches_sent": 0, "fetched_ok": 0, "not_found": 0, "batch_errors": 0}
            for cid in ("1", "2", "3", "4", "5"):
                counts = client.fetch_by_ids([cid], cache)
                for key in totals:
                    totals[key] += counts.get(key, 0)
            self.assertEqual(totals, {"batches_sent": 5, "fetched_ok": 1, "not_found": 1, "batch_errors": 3})
            self.assertEqual(cache._entries["itunes-lookup:us:1"]["status"], "ok")
            self.assertEqual(cache._entries["itunes-lookup:us:2"]["status"], "not_found")
            for cid, note in (("3", "http_500"), ("4", "invalid_response"), ("5", "http_0")):
                entry = cache._entries[f"itunes-lookup:us:{cid}"]
                self.assertEqual(entry["status"], "error")
                self.assertEqual(entry["note"], note)
                self.assertEqual(entry["ttlSeconds"], itunes_lookup.ERROR_TTL_SECONDS)
            self.assertIn(1.5, clock.sleeps)


class TestCli(unittest.TestCase):
    def test_offline_default_collects_ids_without_network(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            act = _write_synthetic_export(Path(tmp) / "export")
            cache_path = Path(tmp) / "cache" / "cache.json"
            http = FakeHttp([])
            clock = FakeClock()
            out = io.StringIO()
            with redirect_stdout(out):
                code = itunes_lookup.main(
                    ["--input", str(act.parent), "--cache", str(cache_path), "--country", "us"],
                    http_get=http,
                    sleep_fn=clock.sleep,
                    clock=clock.time,
                )
            self.assertEqual(code, 0)
            self.assertEqual(http.calls, [])
            self.assertFalse(cache_path.exists())
            text = out.getvalue()
            self.assertIn("mode=offline_dry_run", text)
            self.assertIn("eligibleIds=2", text)
            self.assertIn("requestsMade=0", text)
            self.assertNotIn("2222222222", text)
            self.assertNotIn("Mystery", text)

    def test_online_mock_end_to_end_private_cache_aggregate_stdout(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            act = _write_synthetic_export(Path(tmp) / "export")
            cache_path = Path(tmp) / "private" / "cache.json"
            http = FakeHttp(
                [
                    (
                        200,
                        {},
                        json.dumps(
                            {
                                "resultCount": 1,
                                "results": [_item(2222222222, previewUrl="https://example.invalid/p.m4a")],
                            }
                        ),
                    )
                ]
            )
            clock = FakeClock()
            out = io.StringIO()
            args = ["--input", str(act.parent), "--cache", str(cache_path), "--country", "us", "--enable-network"]
            with redirect_stdout(out):
                code = itunes_lookup.main(
                    args, http_get=http, sleep_fn=clock.sleep, clock=clock.time
                )
            self.assertEqual(code, 0)
            self.assertEqual(len(http.calls), 1)
            sent_ids = urllib.parse.parse_qs(urllib.parse.urlparse(http.calls[0][0]).query)["id"][0].split(",")
            self.assertEqual(len(sent_ids), 2)
            self.assertEqual(stat.S_IMODE(cache_path.stat().st_mode), 0o600)
            raw = cache_path.read_text(encoding="utf-8")
            self.assertIn("2222222222", raw)
            self.assertIn('"provenance"', raw)
            self.assertNotIn("example.invalid", raw)
            data = json.loads(raw)
            self.assertEqual(data["entries"]["itunes-lookup:us:2222222222"]["status"], "ok")
            self.assertEqual(data["entries"]["itunes-lookup:us:3333333333"]["status"], "not_found")
            text = out.getvalue()
            self.assertIn("mode=online_itunes_lookup", text)
            self.assertIn("fetched_ok=1", text)
            self.assertIn("not_found=1", text)
            for secret in ("2222222222", "3333333333", "Mock Song", "Mock Artist", "example.invalid", "https://"):
                self.assertNotIn(secret, text)

            # Offline rerun reads cache, no network.
            out2 = io.StringIO()
            http2 = FakeHttp([])
            with redirect_stdout(out2):
                code2 = itunes_lookup.main(
                    ["--input", str(act.parent), "--cache", str(cache_path)],
                    http_get=http2,
                    sleep_fn=clock.sleep,
                    clock=clock.time,
                )
            self.assertEqual(code2, 0)
            self.assertEqual(http2.calls, [])
            self.assertIn("cacheHits=2", out2.getvalue())

    def test_callback_receives_sorted_eligible_ids(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            act = _write_synthetic_export(Path(tmp) / "export")
            seen: list[list[str]] = []
            enrichment.run_enrichment(
                act.parent,
                cache_path=Path(tmp) / "unused.json",
                on_eligible_ids=seen.append,
            )
            self.assertEqual(seen, [["2222222222", "3333333333"]])

    def test_fetch_by_containers_caches_songs_and_container_marker(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cache_path = Path(tmp) / "cache.json"
            cache = itunes_lookup.ItunesLookupCache(cache_path)
            cache.load()
            clock = FakeClock()
            payload = {
                "resultCount": 3,
                "results": [
                    {"wrapperType": "collection", "collectionId": 555555, "collectionName": "Album X"},
                    _item(7777771, trackName="Track 1", artistName="Artist X", collectionName="Album X", country="USA"),
                    _item(7777772, trackName="Track 2", artistName="Artist X", collectionName="Album X", country="GBR"),
                ],
            }
            http = FakeHttp([(200, {}, json.dumps(payload))])
            client = itunes_lookup.ItunesLookupClient("us", http_get=http, sleep_fn=clock.sleep, clock=clock.time)
            counts = client.fetch_by_containers(["555555", "555555", "bad"], cache)
            cache.save()

            self.assertEqual(counts["validContainers"], 1)
            self.assertEqual(counts["containers_ok"], 1)
            self.assertEqual(counts["songs_cached"], 1)
            self.assertEqual(len(http.calls), 1)
            self.assertIn("id=555555", http.calls[0][0])
            self.assertIn("entity=song", http.calls[0][0])

            from amstats.ingestion import recording_sources
            loaded = recording_sources.load_supplemental(itunes_cache=cache_path)
            self.assertEqual(len(loaded), 1)
            self.assertEqual(loaded[0]["title"], "Track 1")
            self.assertEqual(loaded[0]["artist"], "Artist X")

            # Second call hits container marker without making HTTP call.
            counts2 = client.fetch_by_containers(["555555"], cache)
            self.assertEqual(counts2["container_cache_hit"], 1)
            self.assertEqual(len(http.calls), 1)

    def test_search_missing_pairs_strict_matching_and_hashed_miss_key(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cache_path = Path(tmp) / "cache.json"
            cache = itunes_lookup.ItunesLookupCache(cache_path)
            cache.load()
            clock = FakeClock()

            ok_payload = {
                "results": [
                    _item(
                        8888881,
                        trackName="Exact Song",
                        artistName="Solo Artist",
                        collectionName="Exact Album (Deluxe)",
                        trackTimeMillis=200400,
                        primaryGenreName="Pop",
                        country="USA",
                    )
                ]
            }
            ambig_payload = {
                "results": [
                    _item(8888882, trackName="Dup Song", artistName="Artist One", collectionName="Dup Album", trackTimeMillis=180000, country="USA"),
                    _item(8888883, trackName="Dup Song", artistName="Artist Two", collectionName="Dup Album", trackTimeMillis=180000, country="USA"),
                ]
            }
            dur_miss_payload = {
                "results": [
                    _item(8888884, trackName="Wrong Dur", artistName="Artist Three", collectionName="WD Album", trackTimeMillis=240000, country="USA"),
                ]
            }
            http = FakeHttp([
                (200, {}, json.dumps(ok_payload)),
                (200, {}, json.dumps(ambig_payload)),
                (200, {}, json.dumps(dur_miss_payload)),
            ])
            client = itunes_lookup.ItunesLookupClient("us", http_get=http, sleep_fn=clock.sleep, clock=clock.time)
            counts = client.search_missing_pairs(
                [
                    {"title": "Exact Song", "album": "Exact Album", "media_durations_ms": [200000]},
                    {"title": "Dup Song", "album": "Dup Album", "media_durations_ms": [180000]},
                    {"title": "Wrong Dur", "album": "WD Album", "media_durations_ms": [180000]},
                ],
                cache,
            )
            cache.save()
            self.assertEqual(counts["search_matched"], 1)
            self.assertEqual(counts["search_not_found"], 2)
            self.assertEqual(counts["songs_cached"], 1)

            raw = cache_path.read_text(encoding="utf-8")
            # Negative cache entries must not leak titles/albums in keys or fields.
            self.assertNotIn("Dup Song", raw)
            self.assertNotIn("Wrong Dur", raw)
            self.assertNotIn("WD Album", raw)

            from amstats.ingestion import recording_sources
            loaded = recording_sources.load_supplemental(itunes_cache=cache_path)
            self.assertEqual(len(loaded), 1)
            self.assertEqual(loaded[0]["artist"], "Solo Artist")
            self.assertEqual(loaded[0]["genre"], "Pop")

    def test_containers_and_search_dry_run_make_no_network_calls(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            act = _write_synthetic_export(Path(tmp) / "export")
            rec_path = Path(tmp) / "reconciliation.json"
            rec_path.write_text(json.dumps({
                "overlay": {
                    "rows": {
                        "0": {
                            "observed": {
                                "item_type": "ITUNES_STORE_CONTENT",
                                "title": "Mystery Song",
                                "album": "Mystery Album",
                                "duration_ms": 200000,
                                "media_duration_ms": 200000,
                            },
                            "inferred": {"effectiveArtist": None},
                        }
                    }
                }
            }), encoding="utf-8")
            cache_path = Path(tmp) / "cache.json"
            http = FakeHttp([])
            clock = FakeClock()

            out_c = io.StringIO()
            with redirect_stdout(out_c):
                rc_c = itunes_lookup.main(
                    ["--input", str(act.parent), "--cache", str(cache_path), "--containers-from", str(rec_path)],
                    http_get=http, sleep_fn=clock.sleep, clock=clock.time,
                )
            self.assertEqual(rc_c, 0)
            self.assertIn("mode=offline_container_dry_run", out_c.getvalue())

            out_s = io.StringIO()
            with redirect_stdout(out_s):
                rc_s = itunes_lookup.main(
                    ["--input", str(act.parent), "--cache", str(cache_path), "--search-missing-from", str(rec_path)],
                    http_get=http, sleep_fn=clock.sleep, clock=clock.time,
                )
            self.assertEqual(rc_s, 0)
            self.assertIn("mode=offline_search_dry_run", out_s.getvalue())
            self.assertIn("search_cache_miss=1", out_s.getvalue())
            self.assertEqual(http.calls, [])


if __name__ == "__main__":
    unittest.main()
