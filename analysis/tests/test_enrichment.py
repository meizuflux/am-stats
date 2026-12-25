#!/usr/bin/env python3
"""Unit and mock-network tests for analysis/enrichment.py.

Uses synthetic fixtures and injectable fake HTTP transports only — zero live
network requests, zero real export reads, zero credentials.
"""

from __future__ import annotations

import csv
import json
import os
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

_THIS_DIR = Path(__file__).resolve().parent.parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats.identity import enrichment  # noqa: E402
from amstats.ingestion import library  # noqa: E402


class FakeHttp:
    """Scriptable fake HTTP transport recording URLs and headers safely."""

    def __init__(self, responses: list[tuple[int, dict[str, str], str]]) -> None:
        self._responses = list(responses)
        self.calls: list[tuple[str, dict[str, str]]] = []

    def __call__(self, url: str, headers: dict[str, str], timeout: float) -> tuple[int, dict[str, str], str]:
        self.calls.append((url, dict(headers)))
        if not self._responses:
            raise AssertionError("Unexpected extra HTTP call")
        return self._responses.pop(0)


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
        # Baseline known
        ["PLAY_END", "AUDIO", "2026-10-20T12:00:00Z", "0", "180000", "180000", "Known Song", "Known Album", "ITUNES_STORE_CONTENT"],
        # Unknown, links cleanly via (UTC date, title, dur) -> 2222222222
        ["PLAY_END", "AUDIO", "2026-10-20T13:00:00Z", "0", "200000", "200000", "Mystery Song", "Mystery Album", "ITUNES_STORE_CONTENT"],
        # Unknown, links cleanly via (UTC date, title) -> 3333333333 (collision test!)
        ["PLAY_END", "AUDIO", "2026-10-20T14:00:00Z", "0", "150000", "150000", "Colliding Song", "Other Album", "ITUNES_STORE_CONTENT"],
        # Unknown, daily tracks has TWO IDs on same date+title -> must NOT link!
        ["PLAY_END", "AUDIO", "2026-10-20T15:00:00Z", "0", "120000", "120000", "Ambiguous Daily", "Some Album", "ITUNES_STORE_CONTENT"],
        # Unknown, opt-in date+hour+dur link -> 5555555555
        ["PLAY_END", "AUDIO", "2026-10-20T16:15:00Z", "0", "191234", "191234", "Unmatched Title", "Another Album", "ITUNES_STORE_CONTENT"],
        # Blank non-catalog -> must remain unlinked
        ["PLAY_END", "AUDIO", "2026-10-20T17:00:00Z", "0", "60000", "", "", "", "AGGREGATE_NON_CATALOG_PLAY_TIME"],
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
        ["us", "3333333333", "20261020", "14", "99999", "Colliding Artist - Colliding Song"],
        ["us", "4444444441", "20261020", "15", "120000", "Artist One - Ambiguous Daily"],
        ["us", "4444444442", "20261020", "15", "120000", "Artist Two - Ambiguous Daily"],
        ["us", "5555555555", "20261020", "16", "191234", "Hour Artist - Different Subtitle"],
    ]
    with open(act / library.DAILY_TRACKS_CSV, "w", encoding="utf-8", newline="") as f:
        w = csv.writer(f)
        w.writerow(daily_cols)
        w.writerows(daily_rows)

    return act


class TestValidationHelpers(unittest.TestCase):
    def test_identifiers_and_storefront(self) -> None:
        self.assertTrue(enrichment.is_valid_catalog_id("1440889445"))
        self.assertFalse(enrichment.is_valid_catalog_id("i.12345"))
        self.assertFalse(enrichment.is_valid_catalog_id(""))
        self.assertFalse(enrichment.is_valid_catalog_id(True))
        self.assertTrue(enrichment.is_valid_storefront("us"))
        self.assertFalse(enrichment.is_valid_storefront("USA"))
        self.assertTrue(enrichment.is_valid_isrc("USQE92100257"))
        self.assertFalse(enrichment.is_valid_isrc("BAD-ISRC"))
        self.assertTrue(enrichment.is_valid_mbid("0383dadf-2a4e-4d10-a46a-e9e041da8eb3"))
        self.assertFalse(enrichment.is_valid_mbid("not-an-mbid"))

    def test_response_validation_and_genre_extraction(self) -> None:
        ok, reason, norm = enrichment.validate_catalog_song_response(
            {
                "name": "Mystery\u2019s Song",
                "artistName": "Mystery Artist",
                "albumName": "Mystery Album",
                "genreNames": ["Music", "Indie Rock", "Alternative"],
                "durationInMillis": 200500,
                "isrc": "usab12345678",
            },
            local_song="Mystery's Song",
            local_media_ms=200000,
            expected_artist_norm="mystery artist",
            duration_tolerance_ms=5000,
        )
        self.assertTrue(ok)
        self.assertEqual(reason, "ok")
        assert norm is not None
        self.assertEqual(norm["genre"], "Indie Rock")
        self.assertEqual(norm["genreNames"], ["Indie Rock", "Alternative"])
        self.assertEqual(norm["isrc"], "USAB12345678")

        # Only umbrella genre -> genre must stay None (never inferred).
        ok2, _r2, norm2 = enrichment.validate_catalog_song_response(
            {"name": "Track", "artistName": "Art", "genreNames": ["Music"], "durationInMillis": 100000},
            local_song="Track",
            local_media_ms=100000,
        )
        self.assertTrue(ok2)
        assert norm2 is not None
        self.assertIsNone(norm2["genre"])

        # Title collision
        self.assertEqual(
            enrichment.validate_catalog_song_response(
                {"name": "Completely Different", "artistName": "Art", "durationInMillis": 100000},
                local_song="Track",
                local_media_ms=100000,
            )[:2],
            (False, "title_collision"),
        )
        # Daily tracks artist conflict
        self.assertEqual(
            enrichment.validate_catalog_song_response(
                {"name": "Track", "artistName": "Wrong Artist", "durationInMillis": 100000},
                local_song="Track",
                local_media_ms=100000,
                expected_artist_norm="expected artist",
            )[:2],
            (False, "artist_conflict_with_daily_tracks"),
        )
        # Duration mismatch
        self.assertEqual(
            enrichment.validate_catalog_song_response(
                {"name": "Track", "artistName": "Art", "durationInMillis": 300000},
                local_song="Track",
                local_media_ms=100000,
                duration_tolerance_ms=5000,
            )[:2],
            (False, "duration_mismatch"),
        )


class TestCache(unittest.TestCase):
    def test_atomic_persistence_ttl_and_negative_cache(self) -> None:
        clock = FakeClock()
        with tempfile.TemporaryDirectory() as tmp:
            cache_path = Path(tmp) / "cache.json"
            cache = enrichment.EnrichmentCache(cache_path, clock=clock.time)
            cache.load()
            k_ok = cache.make_key("apple-music", "us", "123")
            k_nf = cache.make_key("apple-music", "us", "456")
            cache.put(k_ok, provider="apple-music", scope="us", identifier="123", status="ok", lookup_method="batch", attributes={"artistName": "A"})
            cache.put(k_nf, provider="apple-music", scope="us", identifier="456", status="not_found", lookup_method="batch")
            cache.save()

            reloaded = enrichment.EnrichmentCache(cache_path, clock=clock.time)
            reloaded.load()
            self.assertEqual(reloaded.get(k_ok)["status"], "ok")  # type: ignore[index]
            self.assertEqual(reloaded.get(k_nf)["status"], "not_found")  # type: ignore[index]

            # Expire negative cache after 8 days, keep ok entry (30d TTL).
            clock.now += 8 * 86400
            self.assertIsNone(reloaded.get(k_nf))
            self.assertIsNotNone(reloaded.get(k_nf, allow_stale=True))
            self.assertIsNotNone(reloaded.get(k_ok))


class TestClientsMocked(unittest.TestCase):
    def test_apple_music_batch_retry_cache_and_auth_safety(self) -> None:
        clock = FakeClock()
        body = json.dumps(
            {
                "data": [
                    {
                        "id": "2222222222",
                        "attributes": {
                            "name": "Mystery Song",
                            "artistName": "Mystery Artist",
                            "albumName": "Mystery Album",
                            "genreNames": ["Pop", "Music"],
                            "durationInMillis": 200000,
                        },
                    }
                ]
            }
        )
        fake_http = FakeHttp(
            [
                (429, {"retry-after": "1"}, ""),
                (200, {}, body),
            ]
        )
        with tempfile.TemporaryDirectory() as tmp:
            cache = enrichment.EnrichmentCache(Path(tmp) / "cache.json", clock=clock.time)
            client = enrichment.AppleMusicCatalogClient(
                "us",
                token="DUMMY_SECRET_TOKEN_XYZ",
                batch_size=100,
                http_get=fake_http,
                sleep_fn=clock.sleep,
                clock=clock.time,
            )
            counts, live_ids = client.fetch_songs_by_ids(["2222222222", "9999999999", "not-numeric"], cache)
            self.assertEqual(counts["batches_sent"], 1)
            self.assertEqual(counts["fetched_ok"], 1)
            self.assertEqual(counts["not_found"], 1)
            self.assertEqual(live_ids, {"2222222222", "9999999999"})
            self.assertIn("ids=2222222222%2C9999999999", fake_http.calls[0][0])
            self.assertEqual(fake_http.calls[0][1]["Authorization"], "Bearer DUMMY_SECRET_TOKEN_XYZ")
            self.assertEqual(clock.sleeps, [1.0])

            # Second call hits cache with zero extra HTTP requests.
            counts2, live_ids2 = client.fetch_songs_by_ids(["2222222222", "9999999999"], cache)
            self.assertEqual(counts2["cache_hit"], 2)
            self.assertEqual(live_ids2, set())
            self.assertEqual(len(fake_http.calls), 2)

            cache.save()
            cache_text = (Path(tmp) / "cache.json").read_text(encoding="utf-8")
            self.assertNotIn("DUMMY_SECRET_TOKEN_XYZ", cache_text)

    def test_apple_music_auth_failure_redacts_token(self) -> None:
        fake_http = FakeHttp([(401, {}, '{"errors":[{"detail":"bad"}]}')])
        client = enrichment.AppleMusicCatalogClient(
            "us",
            token="SUPER_SECRET_SHOULD_NOT_APPEAR",
            http_get=fake_http,
            sleep_fn=lambda _s: None,
        )
        with tempfile.TemporaryDirectory() as tmp:
            cache = enrichment.EnrichmentCache(Path(tmp) / "cache.json")
            with self.assertRaises(enrichment.EnrichmentError) as ctx:
                client.fetch_songs_by_ids(["123456"], cache)
            self.assertNotIn("SUPER_SECRET_SHOULD_NOT_APPEAR", str(ctx.exception))
            self.assertIn("401", str(ctx.exception))

    def test_apple_music_batch_size_and_isrc_limit(self) -> None:
        with self.assertRaises(enrichment.EnrichmentError):
            enrichment.AppleMusicCatalogClient("us", token="tok", batch_size=301)

        fake_http = FakeHttp(
            [
                (200, {}, json.dumps({"data": []})),
                (200, {}, json.dumps({"data": []})),
            ]
        )
        client = enrichment.AppleMusicCatalogClient("us", token="tok", http_get=fake_http, sleep_fn=lambda _s: None)
        isrcs = [f"USAB1234{i:04d}" for i in range(26)]
        client.fetch_songs_by_isrcs(isrcs)
        self.assertEqual(len(fake_http.calls), 2)

    def test_musicbrainz_rate_limit_and_collision_rejection(self) -> None:
        clock = FakeClock()
        ok_body = json.dumps(
            {
                "recordings": [
                    {
                        "id": "0383dadf-2a4e-4d10-a46a-e9e041da8eb3",
                        "title": "Song",
                        "length": 180000,
                        "artist-credit": [{"name": "Artist A", "joinphrase": ""}],
                        "genres": [{"name": "indie rock"}],
                        "tags": [{"name": "chill", "count": 5}],
                    }
                ]
            }
        )
        collision_body = json.dumps(
            {
                "recordings": [
                    {"id": "1", "title": "Song", "artist-credit": [{"name": "Artist A"}]},
                    {"id": "2", "title": "Song", "artist-credit": [{"name": "Artist B"}]},
                ]
            }
        )
        fake_http = FakeHttp([(503, {}, ""), (200, {}, ok_body), (200, {}, collision_body)])
        client = enrichment.MusicBrainzClient(
            user_agent="am-stats-test/1.0 (https://example.invalid)",
            http_get=fake_http,
            sleep_fn=clock.sleep,
            clock=clock.time,
        )
        with tempfile.TemporaryDirectory() as tmp:
            cache = enrichment.EnrichmentCache(Path(tmp) / "cache.json", clock=clock.time)
            res = client.fetch_by_isrc("USAB12345678", cache)
            self.assertEqual(res["status"], "ok")
            self.assertEqual(res["attributes"]["genreNames"], ["indie rock"])
            self.assertEqual(res["attributes"]["license"], "CC0-core")
            self.assertEqual(res["folksonomyTags"][0]["name"], "chill")

            res_col = client.fetch_by_isrc("USAB87654321", cache)
            self.assertEqual(res_col["status"], "collision_rejected")

    def test_lastfm_keeps_tags_separate_from_canonical_genre(self) -> None:
        clock = FakeClock()
        body = json.dumps({"toptags": {"tag": [{"name": "dream pop", "count": 100}, {"name": "sad", "count": 50}]}})
        fake_http = FakeHttp([(200, {}, body), (200, {}, json.dumps({"error": 29})), (200, {}, json.dumps({"error": 26}))])
        client = enrichment.LastFmClient(api_key="DUMMY_LASTFM_KEY", http_get=fake_http, sleep_fn=clock.sleep, clock=clock.time)
        with tempfile.TemporaryDirectory() as tmp:
            cache = enrichment.EnrichmentCache(Path(tmp) / "cache.json", clock=clock.time)
            res = client.fetch_top_tags_by_mbid("0383dadf-2a4e-4d10-a46a-e9e041da8eb3", cache)
            self.assertEqual(res["status"], "ok")
            self.assertIsNone(res["attributes"]["genre"])
            self.assertEqual(res["attributes"]["genreNames"], [])
            self.assertEqual([t["name"] for t in res["folksonomyTags"]], ["dream pop", "sad"])

            res29 = client.fetch_top_tags_by_mbid("1383dadf-2a4e-4d10-a46a-e9e041da8eb3", cache)
            self.assertEqual(res29["status"], "error")
            self.assertEqual(res29["note"], "rate_limited_29")

            with self.assertRaises(enrichment.EnrichmentError) as ctx:
                client.fetch_top_tags_by_mbid("2383dadf-2a4e-4d10-a46a-e9e041da8eb3", cache)
            self.assertNotIn("DUMMY_LASTFM_KEY", str(ctx.exception))


class TestEndToEndOverlay(unittest.TestCase):
    def test_offline_dry_run_and_mock_online_overlay_conservation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            act = _write_synthetic_export(root)
            cache_path = root / "cache.json"

            # 1. Offline dry run (default): must NOT invoke urllib.request.urlopen.
            with mock.patch("urllib.request.urlopen", side_effect=AssertionError("Network forbidden")):
                payload_dry, report_dry = enrichment.run_enrichment(
                    act, cache_path=cache_path, enable_network=False
                )
            self.assertTrue(report_dry["conservation"]["exactMatch"])
            self.assertEqual(report_dry["eligibleCatalogIds"]["allTimeUniqueIds"], 2)  # 2222222222 & 3333333333
            self.assertEqual(report_dry["dailyTracksIndex"]["collisionCounts"]["daily_utc_date_title"], 1)

            # Safe stdout summary contains NO names or catalog IDs.
            summary_text = enrichment.format_report(report_dry)
            for forbidden in ("Mystery Song", "Mystery Artist", "2222222222", "3333333333", "Ambiguous Daily"):
                self.assertNotIn(forbidden, summary_text)

            # Check independent export vs Apple catalog states on offline dry run.
            self.assertEqual(
                report_dry["exportMatchStateBreakdown"]["unique_match"]["ms"], 180000
            )
            self.assertEqual(
                report_dry["exportMatchStateBreakdown"]["unmatched_not_in_library"]["ms"],
                661234,
            )
            self.assertEqual(
                report_dry["exportMatchStateBreakdown"]["unmatched_missing_title_or_album"]["ms"],
                60000,
            )
            self.assertEqual(
                report_dry["appleCatalogLookupStateBreakdown"]["unchecked_uncached"]["ms"],
                350000,
            )
            self.assertEqual(
                report_dry["appleCatalogLookupStateBreakdown"]["no_link_missing_song_name"]["ms"],
                60000,
            )
            self.assertEqual(
                report_dry["appleCatalogLookupStateBreakdown"]["no_link_no_daily_id"]["ms"],
                311234,
            )
            self.assertEqual(
                report_dry["appleCatalogSourceBreakdown"]["none"]["ms"],
                901234,
            )

            # Pre-seed cache with a failed lookup + storefront miss + no-usable-genre record
            # and verify live vs cache source separation on a second export run.
            seed_cache = enrichment.EnrichmentCache(cache_path)
            seed_cache.load()
            seed_cache.put(
                seed_cache.make_key("apple-music", "us", "5555555555"),
                provider="apple-music",
                scope="us",
                identifier="5555555555",
                status="not_found",
                lookup_method="catalog_songs_batch_id",
            )
            seed_cache.save()

            # 2. Mock online Apple Music run with one valid match + one duration collision!
            fake_http = FakeHttp(
                [
                    (
                        200,
                        {},
                        json.dumps(
                            {
                                "data": [
                                    {
                                        "id": "2222222222",
                                        "attributes": {
                                            "name": "Mystery Song",
                                            "artistName": "Mystery Artist",
                                            "albumName": "Mystery Album",
                                            "genreNames": ["Music", "Electronic"],
                                            "durationInMillis": 200000,
                                        },
                                    },
                                    {
                                        "id": "3333333333",
                                        "attributes": {
                                            "name": "Colliding Song",
                                            "artistName": "Colliding Artist",
                                            "albumName": "Other Album",
                                            "genreNames": ["Jazz"],
                                            "durationInMillis": 999999,  # triggers duration_mismatch!
                                        },
                                    },
                                ]
                            }
                        ),
                    )
                ]
            )
            client = enrichment.AppleMusicCatalogClient(
                "us", token="DUMMY_TOK", http_get=fake_http, sleep_fn=lambda _s: None
            )
            payload_on, report_on = enrichment.run_enrichment(
                act,
                cache_path=cache_path,
                enable_network=True,
                provider="apple-music",
                include_date_hour_dur=False,
                apple_client=client,
            )
            self.assertTrue(report_on["conservation"]["exactMatch"])
            self.assertEqual(report_on["allTime"]["recoveredArtistMs"], 200000)
            self.assertEqual(report_on["allTime"]["recoveredGenreMs"], 200000)
            self.assertEqual(report_on["collisionRejections"]["duration_mismatch"]["events"], 1)

            # Check provenance, independent state dimensions, and non-mutation of baseline fields.
            enriched_rows = [r for r in payload_on["rows"] if r["enrichmentStatus"] == "enriched_apple_music"]
            self.assertEqual(len(enriched_rows), 1)
            self.assertIsNone(enriched_rows[0]["baselineArtist"])
            self.assertEqual(enriched_rows[0]["exportMatchState"], "unmatched_not_in_library")
            self.assertEqual(enriched_rows[0]["exportGenreState"], "unavailable_due_to_match")
            self.assertEqual(enriched_rows[0]["appleCatalogLookupState"], "returned_record")
            self.assertEqual(enriched_rows[0]["appleCatalogGenreState"], "returned_genre")
            self.assertEqual(enriched_rows[0]["appleCatalogSource"], "live")
            self.assertEqual(enriched_rows[0]["artist"], "Mystery Artist")
            self.assertEqual(enriched_rows[0]["genre"], "Electronic")
            self.assertEqual(enriched_rows[0]["provenance"]["catalogId"], "2222222222")
            self.assertEqual(enriched_rows[0]["provenance"]["source"], "live")

            rejected_rows = [r for r in payload_on["rows"] if r["enrichmentStatus"] == "collision_rejected"]
            self.assertEqual(len(rejected_rows), 1)
            self.assertIsNone(rejected_rows[0]["artist"])
            self.assertIsNone(rejected_rows[0]["genre"])
            self.assertEqual(rejected_rows[0]["appleCatalogLookupState"], "inconclusive_collision")
            self.assertEqual(rejected_rows[0]["appleCatalogGenreState"], "not_applicable")
            self.assertEqual(rejected_rows[0]["appleCatalogSource"], "live")

            # Re-run offline against the populated cache: live becomes cache, storefront_miss & no_usable_genre verified!
            payload_cache, report_cache = enrichment.run_enrichment(
                act,
                cache_path=cache_path,
                enable_network=False,
                include_date_hour_dur=True,
            )
            self.assertTrue(report_cache["conservation"]["exactMatch"])
            self.assertEqual(report_cache["appleCatalogSourceBreakdown"]["cache"]["ms"], 541234)
            self.assertEqual(report_cache["appleCatalogLookupStateBreakdown"]["storefront_miss"]["ms"], 191234)
            self.assertEqual(report_cache["appleCatalogLookupStateBreakdown"]["returned_record"]["ms"], 200000)
            self.assertEqual(report_cache["appleCatalogLookupStateBreakdown"]["inconclusive_collision"]["ms"], 150000)
            self.assertIn("storefront_miss", payload_cache["semanticNote"])

            # Verify returned record with umbrella-only genre -> returned_no_usable_genre, failed -> failed_lookup.
            seed2 = enrichment.EnrichmentCache(cache_path)
            seed2.load()
            seed2.put(
                seed2.make_key("apple-music", "us", "2222222222"),
                provider="apple-music",
                scope="us",
                identifier="2222222222",
                status="ok",
                lookup_method="catalog_songs_batch_id",
                attributes={
                    "name": "Mystery Song",
                    "artistName": "Mystery Artist",
                    "genreNames": ["Music"],
                    "durationInMillis": 200000,
                },
            )
            seed2.put(
                seed2.make_key("apple-music", "us", "3333333333"),
                provider="apple-music",
                scope="us",
                identifier="3333333333",
                status="error",
                lookup_method="catalog_songs_batch_id",
                note="http_503",
            )
            seed2.save()
            _p3, report_edge = enrichment.run_enrichment(
                act,
                cache_path=cache_path,
                enable_network=False,
                include_date_hour_dur=True,
            )
            self.assertEqual(report_edge["appleCatalogGenreStateBreakdown"]["returned_no_usable_genre"]["ms"], 200000)
            self.assertEqual(report_edge["appleCatalogLookupStateBreakdown"]["failed_lookup"]["ms"], 150000)
            self.assertEqual(report_edge["allTime"]["recoveredArtistMs"], 200000)
            self.assertEqual(report_edge["allTime"]["recoveredGenreMs"], 0)


if __name__ == "__main__":
    unittest.main()
