import tempfile
import unittest
from pathlib import Path

import sys
_ANALYSIS_DIR = Path(__file__).resolve().parent.parent
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

from amstats.reports import dashboard
from amstats.ingestion import library
from amstats.identity.itunes_lookup import ItunesLookupCache
from tests.test_dashboard import make_row, write_json_zip, write_rows


class LookupIntegration(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.folder = self.root / "Apple Music Activity"
        self.folder.mkdir()
        write_json_zip(self.folder / library.TRACKS_ZIP, [])
        self.daily = self.folder / library.DAILY_TRACKS_CSV
        self.daily.write_text("Date Played,Track Description,Track Identifier,Play Duration Milliseconds\n"
                              "20240101,Test Artist - Alpha Song,123456789,1000\n")
        self.cache = ItunesLookupCache(self.root / "cache.json")

    def run_case(self, item_type="ITUNES_STORE_CONTENT", **changes):
        row = dict(trackId="123456789", kind="song", country="USA",
                   trackName="Alpha Song", collectionName="Album One",
                   artistName="Test Artist", trackTimeMillis=201000, primaryGenreName="Pop")
        row.update(changes)
        key = self.cache.make_key("us", "123456789")
        self.cache.put(key, country="us", identifier="123456789", status="ok", attributes=row)
        self.cache.save()
        write_rows(self.folder / library.PLAY_ACTIVITY_CSV,
                   [make_row(item_type=item_type, media_duration="200000")])
        payload, report = dashboard.analyze_export(self.root, itunes_cache=self.root / "cache.json")
        self.assertEqual(report["metadataRecovery"]["catalogMetadata"]["provider"], "itunes-lookup-us")
        self.assertEqual(payload["rows"][0]["milliseconds"], 1000)
        return payload["rows"][0]["genre"]

    def test_one_second_media_tolerance(self):
        self.assertEqual(self.run_case(), "Pop")
        self.assertIsNone(self.run_case(trackTimeMillis=201001))

    def test_reject_conflicts(self):
        for field in ("country", "kind", "trackName", "artistName", "collectionName", "trackId"):
            with self.subTest(field=field):
                self.assertIsNone(self.run_case(**{field: "mismatch"}))
        self.assertIsNone(self.run_case(primaryGenreName="Music"))
        self.assertIsNone(self.run_case(item_type="AGGREGATE_NON_CATALOG_PLAY_TIME"))

    def test_reject_collision(self):
        with self.daily.open("a") as stream:
            stream.write("20240101,Test Artist - Alpha Song,987654321,1000\n")
        self.assertIsNone(self.run_case())
