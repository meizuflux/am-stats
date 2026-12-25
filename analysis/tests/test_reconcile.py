#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/reconcile.py (offline, mocked modules)."""

from __future__ import annotations

import contextlib
import csv
import io
import json
import os
import sys
import tempfile
import types
import unittest
import zipfile
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.reports import dashboard  # noqa: E402
from amstats.ingestion import library  # noqa: E402
from amstats.identity import reconcile  # noqa: E402

HEADER = [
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


def make_row(
    *,
    start: str,
    duration: str,
    media_duration: str,
    song: str,
    album: str,
    item_type: str = "",
) -> dict[str, str]:
    return {
        "Event Type": "PLAY_END",
        "Media Type": "AUDIO",
        "Event Start Timestamp": start,
        "UTC Offset In Seconds": "0",
        "Play Duration Milliseconds": duration,
        "Media Duration In Milliseconds": media_duration,
        "Song Name": song,
        "Album Name": album,
        "Item Type": item_type,
    }


def write_json_zip(path: Path, payload: object) -> None:
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.writestr(path.name[: -len(".zip")], json.dumps(payload))


def build_fixture(root: Path) -> Path:
    activity_dir = root / "synthetic export" / "Apple Music Activity"
    activity_dir.mkdir(parents=True)
    tracks = [
        {
            "Title": "Known Song",
            "Album": "Known Album",
            "Artist": "Known Artist",
            "Genre": "Rock",
            "Playlist Only Track": False,
            "Track Play Count": 0,
        },
        {
            "Title": "Known Artist Missing Genre",
            "Album": "Album G",
            "Artist": "Observed Artist",
            "Genre": "",
            "Playlist Only Track": False,
            "Track Play Count": 0,
        },
        {
            "Title": "Missing Both",
            "Album": "Album M",
            "Artist": "",
            "Genre": None,
            "Playlist Only Track": False,
            "Track Play Count": 0,
        },
        {
            "Title": "Remix Song (Live Remix)",
            "Album": "Remix Album",
            "Artist": "",
            "Genre": None,
            "Playlist Only Track": False,
            "Track Play Count": 0,
        },
        {
            "Title": "Ambiguous Song",
            "Album": "Ambiguous Album",
            "Artist": "",
            "Genre": None,
            "Playlist Only Track": False,
            "Track Play Count": 0,
        },
        {
            "Title": "Unresolved No Duration",
            "Album": "No Duration Album",
            "Artist": "",
            "Genre": None,
            "Playlist Only Track": False,
            "Track Play Count": 0,
        },
    ]
    write_json_zip(activity_dir / library.TRACKS_ZIP, tracks)
    write_json_zip(activity_dir / library.PLAYLISTS_ZIP, [])
    (activity_dir / library.DAILY_TRACKS_CSV).write_text("", encoding="utf-8")

    rows = [
        make_row(
            start="2026-10-30T12:00:00Z",
            duration="30000",
            media_duration="180000",
            song="Known Song",
            album="Known Album",
            item_type="ITUNES_STORE_CONTENT",
        ),
        make_row(
            start="2026-10-30T13:00:00Z",
            duration="15000",
            media_duration="240000",
            song="Missing Both",
            album="Album M",
            item_type="ITUNES_STORE_CONTENT",
        ),
        make_row(
            start="2026-10-28T10:00:00Z",
            duration="20000",
            media_duration="200000",
            song="Known Artist Missing Genre",
            album="Album G",
            item_type="STREAM",
        ),
        make_row(
            start="2026-10-28T11:00:00Z",
            duration="25000",
            media_duration="190000",
            song="Remix Song (Live Remix)",
            album="Remix Album",
            item_type="ITUNES_STORE_CONTENT",
        ),
        make_row(
            start="2026-09-01T10:00:00Z",
            duration="10000",
            media_duration="100000",
            song="Ambiguous Song",
            album="Ambiguous Album",
            item_type="ITUNES_STORE_CONTENT",
        ),
        make_row(
            start="2026-10-30T14:00:00Z",
            duration="5000",
            media_duration="",
            song="Unresolved No Duration",
            album="No Duration Album",
            item_type="",
        ),
    ]
    with open(
        activity_dir / library.PLAY_ACTIVITY_CSV,
        "w",
        encoding="utf-8",
        newline="",
    ) as handle:
        writer = csv.DictWriter(handle, fieldnames=HEADER)
        writer.writeheader()
        writer.writerows(rows)
    return root


FAKE_CANDIDATES = [
    {
        "title": "Missing Both",
        "artist": "Recovered Artist",
        "album": "Album M",
        "genre": "Pop",
        "duration_ms": 240000,
        "isrc": "USABC1234567",
        "catalog_id": "1001",
        "source": "library_snapshot",
    },
    {
        "title": "Known Artist Missing Genre",
        "artist": "Other Artist",
        "album": "Album G",
        "genre": "Jazz",
        "duration_ms": 200000,
        "isrc": "USABC1234568",
        "catalog_id": "1002",
        "source": "library_snapshot",
    },
    {
        "title": "Remix Song (Live Remix)",
        "artist": "Remix Artist",
        "album": "Remix Album",
        "genre": None,
        "duration_ms": 190000,
        "isrc": None,
        "catalog_id": "1003",
        "source": None,
    },
    {
        "title": "Ambiguous Song",
        "artist": "Candidate A",
        "album": "Ambiguous Album",
        "genre": "Metal",
        "duration_ms": 100000,
        "isrc": "USABC1234569",
        "catalog_id": "1004",
        "source": "itunes_cache",
    },
]

FAKE_RESULTS = {
    "Missing Both": {
        "status": "confirmed",
        "artist": "Recovered Artist",
        "genre": "Pop",
        "recording_key": "rec_isrc_1",
        "reason": "isrc_confirmed_single",
        "evidence": ["isrc:USABC1234567", "source:library_snapshot"],
    },
    "Known Artist Missing Genre": {
        "status": "confirmed",
        "artist": "Other Artist",
        "genre": "Jazz",
        "recording_key": "rec_isrc_2",
        "reason": "isrc_confirmed_single",
        "evidence": ["source:library_snapshot"],
    },
    "Remix Song (Live Remix)": {
        "status": "probable",
        "artist": "Remix Artist",
        "genre": None,
        "recording_key": None,
        "reason": "exact_release_duration",
        "evidence": ["release_preserved"],
    },
    "Ambiguous Song": {
        "status": "ambiguous",
        "artist": "Candidate A",
        "genre": "Metal",
        "recording_key": None,
        "reason": "ambiguous_same_title",
        "evidence": ["candidate_count:2"],
    },
    "Unresolved No Duration": {
        "status": "unresolved",
        "artist": None,
        "genre": None,
        "recording_key": None,
        "reason": "no_candidate",
        "evidence": [],
    },
}


class FakeModules:
    def __init__(self) -> None:
        self.roots: list[Path] = []
        self.candidates_seen: list[object] = []
        self.queries: list[dict[str, object]] = []
        outer = self

        def load_candidates(root: Path) -> list[dict[str, object]]:
            outer.roots.append(root)
            return [dict(item) for item in FAKE_CANDIDATES]

        class Resolver:
            def __init__(self, candidates: list[dict[str, object]]) -> None:
                outer.candidates_seen.append(candidates)

            def resolve(self, query: dict[str, object]) -> dict[str, object]:
                outer.queries.append(dict(query))
                return dict(FAKE_RESULTS[str(query["title"])])

        self.sources_module = types.SimpleNamespace(
            load_candidates=load_candidates
        )
        self.identity_module = types.SimpleNamespace(Resolver=Resolver)

    def patch(self):
        return mock.patch.dict(
            sys.modules,
            {
                "amstats.ingestion.recording_sources": self.sources_module,
                "amstats.identity.recording_identity": self.identity_module,
                "recording_sources": self.sources_module,
                "recording_identity": self.identity_module,
            },
        )


class ReconcileTest(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.fixture = build_fixture(self.root / "input")
        self.output = self.root / "reconciliation.json"
        self.fake = FakeModules()

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def run_pipeline(self, *, output: Path | None = None) -> dict[str, object]:
        with self.fake.patch():
            return reconcile.run_reconciliation(
                self.fixture, output or self.output
            )

    def test_streamed_queries_use_media_duration_item_type_and_exact_title(self) -> None:
        result = self.run_pipeline()
        self.assertEqual(len(self.fake.queries), 5)
        self.assertEqual(self.fake.roots, [self.fixture])
        self.assertEqual(len(self.fake.candidates_seen), 1)
        for query in self.fake.queries:
            self.assertEqual(set(query), set(reconcile.QUERY_KEYS))

        by_title = {str(query["title"]): query for query in self.fake.queries}
        missing_both = by_title["Missing Both"]
        self.assertEqual(missing_both["duration_ms"], 240000)
        self.assertEqual(missing_both["item_type"], "ITUNES_STORE_CONTENT")
        self.assertIn("Remix Song (Live Remix)", by_title)
        remix = by_title["Remix Song (Live Remix)"]
        self.assertEqual(remix["title"], "Remix Song (Live Remix)")
        self.assertEqual(remix["album"], "Remix Album")
        self.assertEqual(remix["duration_ms"], 190000)
        no_duration = by_title["Unresolved No Duration"]
        self.assertIsNone(no_duration["duration_ms"])
        self.assertIsNone(no_duration["item_type"])
        known_artist_missing_genre = by_title["Known Artist Missing Genre"]
        self.assertEqual(
            known_artist_missing_genre["artist"], "Observed Artist"
        )
        self.assertEqual(
            known_artist_missing_genre["duration_ms"], 200000
        )
        self.assertNotIn("Known Song", by_title)
        self.assertEqual(
            result["outputPath"], self.output
        )

    def test_observed_and_inferred_are_separate_and_known_fields_preserved(self) -> None:
        document = self.run_pipeline()["document"]
        self.assertEqual(document["schemaVersion"], 1)
        rows = document["overlay"]["rows"]
        self.assertEqual(set(rows), {"1", "2", "3", "4", "5"})
        for key, entry in rows.items():
            self.assertEqual(entry["row"], int(key))
            self.assertEqual(
                set(entry), {"row", "date", "observed", "inferred"}
            )
            self.assertIn("query", entry["inferred"])
            self.assertIn("evidence", entry["inferred"])

        second = rows["1"]
        self.assertIsNone(second["observed"]["artist"])
        self.assertIsNone(second["observed"]["genre"])
        self.assertEqual(second["observed"]["duration_ms"], 15000)
        self.assertEqual(second["observed"]["media_duration_ms"], 240000)
        self.assertEqual(second["inferred"]["status"], "confirmed")
        self.assertEqual(second["inferred"]["recording_key"], "rec_isrc_1")
        self.assertEqual(second["inferred"]["filledArtist"], "Recovered Artist")
        self.assertEqual(second["inferred"]["filledGenre"], "Pop")
        self.assertEqual(second["inferred"]["effectiveArtist"], "Recovered Artist")
        self.assertEqual(second["inferred"]["effectiveGenre"], "Pop")

        third = rows["2"]
        self.assertEqual(third["observed"]["artist"], "Observed Artist")
        self.assertIsNone(third["observed"]["genre"])
        self.assertEqual(third["inferred"]["artist"], "Other Artist")
        self.assertEqual(third["inferred"]["filledArtist"], None)
        self.assertEqual(third["inferred"]["effectiveArtist"], "Observed Artist")
        self.assertEqual(third["inferred"]["filledGenre"], "Jazz")
        self.assertEqual(third["inferred"]["knownFieldConflicts"], ["artist"])

        fourth = rows["3"]
        self.assertEqual(fourth["inferred"]["status"], "probable")
        self.assertEqual(fourth["inferred"]["filledArtist"], "Remix Artist")
        self.assertIsNone(fourth["inferred"]["recording_key"])

        fifth = rows["4"]
        self.assertEqual(fifth["inferred"]["status"], "ambiguous")
        self.assertIsNone(fifth["inferred"]["filledArtist"])
        self.assertIsNone(fifth["inferred"]["filledGenre"])
        self.assertEqual(fifth["inferred"]["artist"], "Candidate A")
        self.assertIsNone(fifth["inferred"]["effectiveArtist"])
        self.assertIsNone(fifth["inferred"]["effectiveGenre"])

        sixth = rows["5"]
        self.assertEqual(sixth["inferred"]["status"], "unresolved")
        self.assertIsNone(sixth["inferred"]["filledArtist"])
        self.assertIsNone(sixth["inferred"]["effectiveArtist"])

    def test_totals_preserved_and_coverage_windows(self) -> None:
        document = self.run_pipeline()["document"]
        observed = document["observed"]
        self.assertEqual(observed["includedRows"], 6)
        self.assertEqual(observed["includedMs"], 105000)
        self.assertTrue(observed["conservation"]["preserved"])
        self.assertEqual(observed["originalTotals"]["allTime"]["total"]["ms"], 105000)
        self.assertEqual(
            observed["originalTotals"]["last30Days"]["total"]["ms"], 95000
        )
        self.assertEqual(
            observed["originalTotals"]["allTime"]["unknownArtist"]["events"], 4
        )
        self.assertEqual(
            observed["originalTotals"]["allTime"]["unknownGenre"]["events"], 5
        )
        self.assertEqual(document["oct28Date"], "2026-10-28")

        all_time = document["coverage"]["allTime"]
        self.assertEqual(all_time["observed"]["total"], {"events": 6, "ms": 105000})
        self.assertEqual(
            all_time["observed"]["unknownArtist"], {"events": 4, "ms": 55000}
        )
        self.assertEqual(
            all_time["observed"]["unknownGenre"], {"events": 5, "ms": 75000}
        )
        self.assertEqual(
            all_time["observed"]["missingMetadata"], {"events": 5, "ms": 75000}
        )
        self.assertEqual(
            all_time["inferred"]["byStatus"]["confirmed"],
            {"events": 2, "ms": 35000},
        )
        self.assertEqual(
            all_time["inferred"]["byStatus"]["probable"],
            {"events": 1, "ms": 25000},
        )
        self.assertEqual(
            all_time["inferred"]["byStatus"]["ambiguous"],
            {"events": 1, "ms": 10000},
        )
        self.assertEqual(
            all_time["inferred"]["byStatus"]["unresolved"],
            {"events": 1, "ms": 5000},
        )
        self.assertEqual(
            all_time["inferred"]["filledArtist"], {"events": 2, "ms": 40000}
        )
        self.assertEqual(
            all_time["inferred"]["filledGenre"], {"events": 2, "ms": 35000}
        )
        self.assertEqual(
            all_time["inferred"]["filledAny"], {"events": 3, "ms": 60000}
        )
        self.assertEqual(
            all_time["inferred"]["remainingUnknownArtist"],
            {"events": 2, "ms": 15000},
        )
        self.assertEqual(
            all_time["inferred"]["remainingUnknownGenre"],
            {"events": 3, "ms": 40000},
        )
        self.assertEqual(
            all_time["inferred"]["remainingMissingMetadata"],
            {"events": 3, "ms": 40000},
        )
        self.assertEqual(all_time["inferred"]["confirmedRecordingKeys"], 2)
        self.assertEqual(
            all_time["observed"]["provenance"]["artist"]["library_exact"]["events"],
            2,
        )

        last_30 = document["coverage"]["last30Days"]
        self.assertEqual(last_30["window"]["startDate"], "2026-10-01")
        self.assertEqual(last_30["window"]["endDate"], "2026-10-30")
        self.assertEqual(last_30["observed"]["total"], {"events": 5, "ms": 95000})
        self.assertEqual(last_30["inferred"]["queryCount"], 4)
        self.assertEqual(
            last_30["inferred"]["byStatus"]["ambiguous"]["events"], 0
        )

        oct28 = document["coverage"]["oct28"]
        self.assertEqual(oct28["window"], {"kind": "date", "date": "2026-10-28"})
        self.assertEqual(oct28["observed"]["total"], {"events": 2, "ms": 45000})
        self.assertEqual(
            oct28["inferred"]["byStatus"]["confirmed"],
            {"events": 1, "ms": 20000},
        )
        self.assertEqual(
            oct28["inferred"]["byStatus"]["probable"],
            {"events": 1, "ms": 25000},
        )
        self.assertEqual(oct28["inferred"]["filledArtist"]["events"], 1)
        self.assertEqual(oct28["inferred"]["filledGenre"]["events"], 1)
        self.assertEqual(oct28["inferred"]["filledAny"]["ms"], 45000)
        self.assertEqual(
            oct28["byItemType"]["STREAM"]["total"], {"events": 1, "ms": 20000}
        )
        self.assertEqual(
            oct28["byItemType"]["ITUNES_STORE_CONTENT"]["inferred"]["queries"],
            {"events": 1, "ms": 25000},
        )

        provenance = document["provenance"]
        self.assertEqual(provenance["candidateCount"], 4)
        self.assertEqual(
            provenance["candidateSources"],
            {"itunes_cache": 1, "library_snapshot": 2, "unspecified": 1},
        )
        self.assertEqual(provenance["candidatesWithIsrc"], 3)
        self.assertEqual(provenance["candidatesWithCatalogId"], 4)
        self.assertEqual(
            provenance["resolverStatuses"]["confirmed"]["events"], 2
        )
        self.assertEqual(
            provenance["queryItemTypes"]["missing"]["queries"]["events"], 1
        )

    def test_output_is_atomic_private_and_summary_has_no_personal_values(self) -> None:
        buffer = io.StringIO()
        with self.fake.patch(), contextlib.redirect_stdout(buffer):
            code = reconcile.main(
                ["--input", str(self.fixture), "--output", str(self.output)]
            )
        self.assertEqual(code, 0)
        printed = buffer.getvalue()
        self.assertIn("reconciliation:", printed)
        for private in (
            "Missing Both",
            "Recovered Artist",
            "Remix Song",
            "Ambient",
            "Observed Artist",
            "USABC",
        ):
            self.assertNotIn(private, printed)
        self.assertTrue(self.output.is_file())
        payload = json.loads(self.output.read_text(encoding="utf-8"))
        self.assertEqual(payload["schemaVersion"], 1)
        leftovers = [
            path.name
            for path in self.output.parent.iterdir()
            if path.name.endswith(".tmp")
        ]
        self.assertEqual(leftovers, [])

    def test_failed_atomic_write_does_not_replace_existing_output(self) -> None:
        self.output.write_text("sentinel", encoding="utf-8")
        with self.fake.patch(), mock.patch.object(
            dashboard.os, "replace", side_effect=OSError("boom")
        ):
            with self.assertRaises(OSError):
                reconcile.run_reconciliation(self.fixture, self.output)
        self.assertEqual(self.output.read_text(encoding="utf-8"), "sentinel")
        leftovers = [
            path.name
            for path in self.output.parent.iterdir()
            if path.name.endswith(".tmp")
        ]
        self.assertEqual(leftovers, [])

    def test_dashboard_callback_does_not_change_default_outputs(self) -> None:
        base_payload, base_report = dashboard.analyze_export(self.fixture)
        events: list[dict[str, object]] = []
        with_callback_payload, with_callback_report = dashboard.analyze_export(
            self.fixture, event_callback=events.append
        )
        self.assertEqual(base_payload, with_callback_payload)
        self.assertEqual(base_report, with_callback_report)
        self.assertEqual(len(events), 6)
        self.assertTrue(all(event["date"] for event in events))
        self.assertIn("media_duration_ms", events[0])
        self.assertIn("item_type", events[0])

    def test_resolver_exception_and_invalid_result_become_unresolved(self) -> None:
        events = [
            {
                "row": 0,
                "date": "2026-10-28",
                "title": "Raise Song",
                "album": "Album",
                "artist": None,
                "genre": None,
                "duration_ms": 1000,
                "media_duration_ms": 2000,
                "item_type": "STREAM",
                "artist_provenance": "unresolved",
                "genre_provenance": "unresolved",
            },
            {
                "row": 1,
                "date": "2026-10-28",
                "title": "Bad Result Song",
                "album": "Album",
                "artist": None,
                "genre": None,
                "duration_ms": 3000,
                "media_duration_ms": 4000,
                "item_type": "STREAM",
                "artist_provenance": "unresolved",
                "genre_provenance": "unresolved",
            },
        ]

        class FlakyResolver:
            def resolve(self, query: dict[str, object]) -> dict[str, object]:
                if query["title"] == "Raise Song":
                    raise RuntimeError("boom")
                return {"status": "not-a-status"}

        reconciler = reconcile.Reconciler(FlakyResolver())
        for event in events:
            reconciler.on_event(event)
        self.assertEqual(
            reconciler.rows["0"]["inferred"]["status"], "unresolved"
        )
        self.assertEqual(
            reconciler.rows["0"]["inferred"]["reason"], "resolver_error"
        )
        self.assertEqual(
            reconciler.rows["1"]["inferred"]["status"], "unresolved"
        )
        self.assertEqual(
            reconciler.rows["1"]["inferred"]["reason"], "invalid_result"
        )

    def test_query_builder_does_not_strip_remix_or_invent_metadata(self) -> None:
        event = {
            "title": "  Track (Club Mix)  ",
            "artist": "",
            "album": None,
            "genre": None,
            "duration_ms": 12000,
            "media_duration_ms": 185000,
            "item_type": "ITUNES_STORE_CONTENT",
        }
        query = reconcile.build_query(event)
        self.assertEqual(query["title"], "Track (Club Mix)")
        self.assertIsNone(query["album"])
        self.assertEqual(query["duration_ms"], 185000)
        self.assertEqual(query["item_type"], "ITUNES_STORE_CONTENT")
        self.assertIsNone(query["isrc"])
        self.assertIsNone(query["catalog_id"])
        self.assertIsNone(query["source"])

    def test_run_reconciliation_wires_load_supplemental(self) -> None:
        supplemental_calls: list[tuple[object, object]] = []
        supplemental_row = {
            "title": "Supplement Song",
            "artist": "Supplement Artist",
            "album": "Supplement Album",
            "genre": "Electronic",
            "duration_ms": 210000,
            "isrc": "USZZZ2600099",
            "catalog_id": "9001",
            "source": "music_library",
        }

        def fake_load_supplemental(*, music_path=None, itunes_cache=None):
            supplemental_calls.append((music_path, itunes_cache))
            return [dict(supplemental_row)]

        music_path = self.root / "music.json"
        music_path.write_text(
            json.dumps({"schemaVersion": 1, "tracks": []}), encoding="utf-8"
        )
        self.fake.sources_module.load_supplemental = fake_load_supplemental
        with self.fake.patch():
            result = reconcile.run_reconciliation(
                self.fixture,
                self.output,
                music_library_path=music_path,
            )
        self.assertEqual(supplemental_calls, [(music_path, None)])
        seen = self.fake.candidates_seen[0]
        self.assertEqual(len(seen), len(FAKE_CANDIDATES) + 1)
        self.assertEqual(result["document"]["provenance"]["candidateCount"], 5)

    def test_auto_supplements_loads_present_valid_caches(self) -> None:
        music_rel = reconcile.DEFAULT_MUSIC_LIBRARY
        itunes_rel = reconcile.DEFAULT_ITUNES_CACHE
        music_path = self.root / music_rel
        itunes_path = self.root / itunes_rel
        music_path.parent.mkdir(parents=True, exist_ok=True)
        itunes_path.parent.mkdir(parents=True, exist_ok=True)
        music_path.write_text(
            json.dumps({"schemaVersion": 1, "tracks": []}), encoding="utf-8"
        )
        itunes_path.write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "provider": "itunes-lookup",
                    "entries": {},
                }
            ),
            encoding="utf-8",
        )
        supplemental_row = {
            "title": "Supplement Song",
            "artist": "Supplement Artist",
            "album": "Supplement Album",
            "genre": "Electronic",
            "duration_ms": 210000,
            "isrc": "USZZZ2600099",
            "catalog_id": "9001",
            "source": "music_library",
        }
        calls: list[tuple[object, object]] = []

        def fake_load_supplemental(*, music_path=None, itunes_cache=None):
            calls.append((music_path, itunes_cache))
            if music_path is not None and itunes_cache is not None:
                return [dict(supplemental_row)]
            return []

        self.fake.sources_module.load_supplemental = fake_load_supplemental
        previous = os.getcwd()
        os.chdir(self.root)
        try:
            with self.fake.patch():
                result = reconcile.run_reconciliation(
                    self.fixture, self.output, auto_supplements=True
                )
        finally:
            os.chdir(previous)
        self.assertEqual(
            calls[-1], (Path(music_rel), Path(itunes_rel))
        )
        self.assertEqual(
            result["document"]["provenance"]["candidateCount"],
            len(FAKE_CANDIDATES) + 1,
        )
        self.assertEqual(
            len(self.fake.candidates_seen[0]), len(FAKE_CANDIDATES) + 1
        )

    def test_auto_supplements_ignores_invalid_and_absent_caches(self) -> None:
        itunes_path = self.root / reconcile.DEFAULT_ITUNES_CACHE
        itunes_path.parent.mkdir(parents=True, exist_ok=True)
        itunes_path.write_text("{}", encoding="utf-8")
        calls: list[tuple[object, object]] = []

        def fake_load_supplemental(*, music_path=None, itunes_cache=None):
            calls.append((music_path, itunes_cache))
            if itunes_cache is not None:
                raise ValueError("invalid cache")
            return []

        self.fake.sources_module.load_supplemental = fake_load_supplemental
        previous = os.getcwd()
        os.chdir(self.root)
        try:
            stderr = io.StringIO()
            with self.fake.patch(), contextlib.redirect_stderr(stderr):
                result = reconcile.run_reconciliation(
                    self.fixture, self.output, auto_supplements=True
                )
        finally:
            os.chdir(previous)
        self.assertEqual(len(calls), 1)
        self.assertIsNone(calls[0][0])
        self.assertEqual(
            result["document"]["provenance"]["candidateCount"],
            len(FAKE_CANDIDATES),
        )
        self.assertIn("skipped invalid supplemental iTunes cache", stderr.getvalue())
        self.assertNotIn("Supplement Song", stderr.getvalue())


class MissingArtistInferencePipelineTest(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.fixture = build_fixture(self.root / "input")
        self.output = self.root / "reconciliation.json"
        self.dashboard_output = self.root / "reconciliation" / "dashboard.json"
        self.report = self.root / "reconciliation" / "dashboard-report.json"

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def write_music(self, tracks) -> Path:
        path = self.root / "music-library.json"
        path.write_text(
            json.dumps({"schemaVersion": 1, "tracks": tracks}),
            encoding="utf-8",
        )
        return path

    def test_probable_missing_artist_fills_dashboard_and_sidecar_aggregates(self):
        music = self.write_music(
            [
                {
                    "title": "Missing Both",
                    "artist": "Snapshot Artist",
                    "album": "Album M",
                    "genre": "Indie",
                    "durationMs": 240500,
                    "isCloud": False,
                    "hasLocalFile": True,
                },
                {
                    "title": "Remix Song (Live Remix)",
                    "artist": "Remix Snapshot",
                    "album": "Remix Album (Deluxe Edition)",
                    "genre": "Electronic",
                    "durationMs": 190000,
                    "isCloud": False,
                    "hasLocalFile": True,
                },
            ]
        )
        result = reconcile.run_reconciliation(
            self.fixture,
            self.output,
            music_library_path=music,
            dashboard_output_path=self.dashboard_output,
            dashboard_report_path=self.report,
        )
        document = result["document"]
        inferred_artist = document["inferred"]["allTime"]["inferredArtist"]
        self.assertEqual(inferred_artist["probable"], {"events": 2, "ms": 40000})
        self.assertEqual(inferred_artist["byBasis"]["exact_album"], {"events": 1, "ms": 15000})
        self.assertEqual(inferred_artist["byBasis"]["edition_album"], {"events": 1, "ms": 25000})
        self.assertEqual(inferred_artist["byBasis"]["missing_album"], {"events": 0, "ms": 0})
        self.assertEqual(
            document["inferred"]["allTime"]["filledArtist"],
            {"events": 2, "ms": 40000},
        )
        entry = [
            value
            for value in document["overlay"]["rows"].values()
            if value["observed"]["title"] == "Missing Both"
        ][0]
        self.assertEqual(entry["inferred"]["status"], "probable")
        self.assertIsNone(entry["inferred"]["recording_key"])
        self.assertEqual(entry["inferred"]["filledArtist"], "Snapshot Artist")
        self.assertEqual(entry["inferred"]["filledGenre"], "Indie")
        self.assertIsNone(entry["observed"]["artist"])
        self.assertIsNone(entry["observed"]["genre"])
        self.assertEqual(entry["inferred"]["effectiveArtist"], "Snapshot Artist")
        self.assertTrue(document["observed"]["conservation"]["preserved"])

        payload = result["dashboard"]
        self.assertEqual(payload["schemaVersion"], 1)
        self.assertIn(
            {
                "date": "2026-10-30",
                "artist": "Snapshot Artist",
                "genre": "Indie",
                "milliseconds": 15000,
            },
            payload["rows"],
        )
        self.assertIn(
            {
                "date": "2026-10-28",
                "artist": "Remix Snapshot",
                "genre": "Electronic",
                "milliseconds": 25000,
            },
            payload["rows"],
        )
        self.assertEqual(
            sum(row["milliseconds"] for row in payload["rows"]),
            105000,
        )
        summary = result["dashboardSummary"]
        self.assertTrue(summary["conservation"]["preserved"])
        self.assertEqual(summary["fills"]["artist"], {"events": 2, "ms": 40000})
        self.assertEqual(
            summary["overlay"]["inferredArtist"],
            inferred_artist,
        )
        self.assertEqual(
            summary["overlay"]["inferredArtist"]["probable"],
            {"events": 2, "ms": 40000},
        )
        self.assertNotIn("Snapshot Artist", self.report.read_text(encoding="utf-8"))
        self.assertNotIn("Album M", self.report.read_text(encoding="utf-8"))

    def test_multiple_artist_candidates_stay_ambiguous_and_never_fill(self):
        music = self.write_music(
            [
                {
                    "title": "Missing Both",
                    "artist": "Snapshot Artist A",
                    "album": "Album M",
                    "genre": "Indie",
                    "durationMs": 240500,
                    "isCloud": False,
                    "hasLocalFile": True,
                },
                {
                    "title": "Missing Both",
                    "artist": "Snapshot Artist B",
                    "album": "Album M",
                    "genre": "Indie",
                    "durationMs": 240500,
                    "isCloud": False,
                    "hasLocalFile": True,
                },
            ]
        )
        result = reconcile.run_reconciliation(
            self.fixture,
            self.output,
            music_library_path=music,
            dashboard_output_path=self.dashboard_output,
            dashboard_report_path=self.report,
        )
        inferred_artist = result["document"]["inferred"]["allTime"]["inferredArtist"]
        self.assertEqual(inferred_artist["probable"], {"events": 0, "ms": 0})
        self.assertGreaterEqual(inferred_artist["ambiguous"]["events"], 1)
        self.assertEqual(
            result["document"]["inferred"]["allTime"]["filledArtist"],
            {"events": 0, "ms": 0},
        )
        entry = [
            value
            for value in result["document"]["overlay"]["rows"].values()
            if value["observed"]["title"] == "Missing Both"
        ][0]
        self.assertEqual(entry["inferred"]["status"], "ambiguous")
        self.assertIsNone(entry["inferred"]["artist"])
        self.assertIsNone(entry["inferred"]["filledArtist"])
        self.assertTrue(result["dashboardSummary"]["conservation"]["preserved"])
        self.assertNotIn(
            {"date": "2026-10-30", "artist": "Snapshot Artist A", "genre": "Indie", "milliseconds": 15000},
            result["dashboard"]["rows"],
        )

    def test_strict_disable_keeps_missing_artist_unresolved(self):
        music = self.write_music(
            [
                {
                    "title": "Missing Both",
                    "artist": "Snapshot Artist",
                    "album": "Album M",
                    "genre": "Indie",
                    "durationMs": 240500,
                    "isCloud": False,
                    "hasLocalFile": True,
                }
            ]
        )
        result = reconcile.run_reconciliation(
            self.fixture,
            self.output,
            music_library_path=music,
            infer_missing_artist=False,
        )
        inferred_artist = result["document"]["inferred"]["allTime"]["inferredArtist"]
        self.assertEqual(inferred_artist["probable"], {"events": 0, "ms": 0})
        self.assertEqual(
            result["document"]["inferred"]["allTime"]["filledArtist"],
            {"events": 0, "ms": 0},
        )
        entry = [
            value
            for value in result["document"]["overlay"]["rows"].values()
            if value["observed"]["title"] == "Missing Both"
        ][0]
        self.assertEqual(entry["inferred"]["reason"], "missing_artist")

    def test_container_details_album_metadata_wired_into_reports(self):
        activity_dir = (
            self.fixture / "synthetic export" / "Apple Music Activity"
        )
        with (activity_dir / "Apple Music - Container Details.csv").open(
            "w", encoding="utf-8", newline=""
        ) as handle:
            writer = csv.DictWriter(
                handle,
                fieldnames=[
                    "Container Description",
                    "Container Type",
                    "Artists",
                ],
            )
            writer.writeheader()
            writer.writerow(
                {
                    "Container Description": "Album Artist - Album M",
                    "Container Type": "ALBUM",
                    "Artists": "Album Artist",
                }
            )
        result = reconcile.run_reconciliation(self.fixture, self.output)
        document = result["document"]
        inferred_artist = document["inferred"]["allTime"]["inferredArtist"]
        self.assertEqual(inferred_artist["probable"], {"events": 1, "ms": 15000})
        self.assertEqual(
            inferred_artist["byBasis"]["album_metadata"],
            {"events": 1, "ms": 15000},
        )
        self.assertEqual(
            document["provenance"]["albumMetadataCount"], 1
        )
        self.assertEqual(
            document["provenance"]["albumMetadataDistinctAlbums"], 1
        )
        self.assertEqual(
            document["provenance"]["albumMetadataSources"],
            {"container_details_album": 1},
        )
        entry = [
            value
            for value in document["overlay"]["rows"].values()
            if value["observed"]["title"] == "Missing Both"
        ][0]
        self.assertEqual(entry["inferred"]["status"], "probable")
        self.assertEqual(entry["inferred"]["reason"], "inferred_album_metadata")
        self.assertEqual(entry["inferred"]["filledArtist"], "Album Artist")

    def test_make_resolver_defaults_inference_on_and_can_disable(self):
        cands = [
            {
                "title": "Song One",
                "artist": "Artist A",
                "album": "Album One",
                "genre": "Pop",
                "duration_ms": 210000,
                "isrc": None,
                "catalog_id": "1",
                "source": "fixture",
            }
        ]
        query = {
            "title": "Song One",
            "artist": None,
            "album": "Album One",
            "genre": None,
            "duration_ms": 210000,
            "isrc": None,
            "catalog_id": None,
            "source": None,
            "item_type": "track",
        }
        self.assertEqual(
            reconcile.make_resolver(cands).resolve(query)["status"], "probable"
        )
        strict = reconcile.make_resolver(cands, infer_missing_artist=False)
        strict_result = strict.resolve(query)
        self.assertEqual(strict_result["status"], "unresolved")
        self.assertEqual(strict_result["reason"], "missing_artist")

    def test_apply_resolution_never_overwrites_known_artist_or_genre(self):
        resolution = {
            "status": "probable",
            "artist": "Inferred Artist",
            "genre": "Inferred Genre",
            "recording_key": None,
            "reason": "inferred_title_exact_album_duration",
            "evidence": ["inference:missing_artist"],
        }
        applied = reconcile.apply_resolution("Observed Artist", "Observed Genre", resolution)
        self.assertIsNone(applied["filledArtist"])
        self.assertIsNone(applied["filledGenre"])
        self.assertEqual(applied["effectiveArtist"], "Observed Artist")
        self.assertEqual(applied["effectiveGenre"], "Observed Genre")
        self.assertEqual(applied["knownFieldConflicts"], ["artist", "genre"])


if __name__ == "__main__":
    unittest.main()
