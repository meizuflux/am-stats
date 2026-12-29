import json
import tempfile
import unittest
from unittest.mock import patch
import zipfile
from collections import Counter
from datetime import datetime
from pathlib import Path

import duckdb

from amstats import import_pipeline
from amstats.storage import demo
from amstats.ingestion import library
from amstats.validation import identity_audit as audit


class AuditTests(unittest.TestCase):
    def test_default_report_is_private_local_destination(self):
        self.assertEqual(audit.DEFAULT_REPORT.name, "identity-audit.json")
        self.assertEqual(audit.DEFAULT_REPORT.parent.name, "local")
        self.assertEqual(audit.DEFAULT_REPORT, audit.LOCAL / "identity-audit.json")

    def test_boundaries_and_nonunique_pairs(self):
        start = datetime(2025, 1, 1, 23, 59)
        end = datetime(2025, 1, 2, 0, 1)
        event = (start, end, start, end)
        day = (end.date(), (0,))
        result = audit.timing({"x": [event], "y": [event, event]},
                              {"x": [day], "y": [day]})
        self.assertEqual(result["pairs"], 1)
        self.assertEqual(result["midnight"]["utc_end"], 1)
        self.assertEqual(result["hour"]["utc_start"], 0)

    def test_missing_hours_and_multiple_hours(self):
        self.assertIsNone(audit.hours("24"))
        self.assertIsNone(audit.hours(""))
        self.assertEqual(audit.hours("1, 23"), (1, 23))

    def test_all_hours_required_and_multiple_days_remain_ambiguous(self):
        key = ("2025-01-01", "a", "b")
        matches = {("hour", *key, 1): {1}, ("hour", *key, 6): {2}}
        self.assertEqual(audit.hour_candidates(matches, key, (1, 6)), {1, 2})
        self.assertFalse(audit.hour_candidates(matches, key, (1, 5)))

    def test_daily_source_partition_preserves_valid_counts(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "daily.csv"
            path.write_text(
                "Media type,Date Played,Track Description,Track Identifier,Hours,"
                "Play Count,Skip Count,Play Duration Milliseconds\n"
                "AUDIO,20250101,A - Secret,1,1,2,1,500\n"
                "AUDIO,20250101,A - Secret,2,2,3,0,700\n"
                "AUDIO,20250102,Unsplit,3,2,4,0,100\n"
                "AUDIO,20250102,A - Invalid,5,2,,,bad\n"
                "AUDIO,20250102,A - Other,4,2,1,,100\n"
            )
            report = {}
            audit.daily_rows(path, report, {}, Counter())
            self.assertEqual(report["eligible"]["rows"], 4)
            self.assertEqual(report["eligible"]["plays"], 10)
            self.assertEqual(report["home_partition"]["ambiguous"]["plays"], 5)
            self.assertEqual(report["eligible"]["missing_skips"], 1)
            self.assertNotIn("Secret", json.dumps(report))

    def test_partial_and_duplicate_counts(self):
        rows = [(2, None, 300), (0, None, 200)]
        total = audit.totals(rows)
        self.assertEqual(total["plays"], 2)
        self.assertIsNone(total["skips"])
        self.assertEqual(total["missing_skips"], 2)
        self.assertEqual(total["ms"], 500)
        result = audit.contributions({"private": (3, 1)}, {"private": 2})
        self.assertEqual(result["extra_plays"], 3)
        self.assertNotIn("private", json.dumps(result))

    def test_missing_counter_does_not_become_a_measured_zero(self):
        result = audit.contributions({1: (None, 0), 2: (None, 1)}, {1: 1})
        self.assertNotIn("extra_plays", result)
        self.assertNotIn("unlinked_plays", result)
        self.assertEqual(result["unlinked_skips"], 1)
        self.assertEqual(result["extra_skips"], 0)

    def test_fields_keep_absent_blank_na_and_zero_distinct(self):
        inventory = {}
        rows = [
            {"value": 0, "label": "N/A"},
            {"value": None, "label": ""},
            {"value": "", "label": "   "},
            {"value": "N/A", "label": 0},
            {"value": "0", "label": "0"},
            {},
        ]
        self.assertEqual(len(list(audit.fields(rows, ("value", "label"), inventory))), 6)
        value = inventory["fields"]["value"]
        label = inventory["fields"]["label"]
        self.assertEqual(value["zero"], 2)
        self.assertEqual(value["present"], 2)
        self.assertEqual(value["empty"], 2)
        self.assertEqual(value["na"], 1)
        self.assertEqual(value["absent"], 1)
        self.assertEqual(label["zero"], 2)
        self.assertEqual(label["present"], 2)
        self.assertEqual(label["empty"], 2)
        self.assertEqual(label["na"], 1)
        self.assertEqual(label["absent"], 1)

    def test_catalog_inventory_documents_all_allowlisted_fields(self):
        contract = audit.field_contract()
        self.assertEqual(set(contract), set(audit.FIELD_ALLOWLISTS))
        self.assertIn("Artist Name", contract["activity"]["inventoried"])
        self.assertIn("Container Artist Name", contract["activity"]["inventoried"])
        self.assertIn("Container iTunes Playlist ID", contract["activity"]["inventoried"])
        self.assertIn("Matched IDs", contract["imports"]["inventoried"])
        self.assertEqual(contract["activity"]["not_inventoried"], [])
        self.assertTrue(contract["transactions"]["nested_not_inventoried"])
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            with zipfile.ZipFile(root / library.TRACKS_ZIP, "w") as archive:
                archive.writestr("data.json", json.dumps([{
                    "Title": "Synthetic", "Artist": "Credit", "Album": "Release",
                    "Track Play Count": 0, "Match State": "N/A",
                    "Album Artist": "   ",
                }]))
            inventory = {}
            audit.catalog_inputs(root, inventory)
            fields = inventory["tracks"]["fields"]
            self.assertEqual(set(fields), set(audit.TRACKS))
            self.assertEqual(fields["Track Play Count"]["zero"], 1)
            self.assertEqual(fields["Track Play Count"]["present"], 1)
            self.assertEqual(fields["Match State"]["na"], 1)
            self.assertEqual(fields["Album Artist"]["empty"], 1)
            self.assertEqual(fields["ISRC ID"]["absent"], 1)

    def test_candidate_unique_ambiguous_unmatched_shares_by_rule(self):
        key_unique = ("2025-01-01", "a", "secretunique")
        key_ambiguous = ("2025-01-01", "a", "secretambiguous")
        matches = {}
        for rule in ("local_start", "utc_start", "utc_end"):
            matches[(rule, *key_unique)] = {"2025-01-01"}
            matches[(rule, *key_ambiguous)] = {"2025-01-01", "2025-01-02"}
        matches[("hour", *key_unique, 1)] = {"2025-01-01"}
        matches[("hour", *key_ambiguous, 1)] = {"2025-01-01"}
        matches[("hour", *key_ambiguous, 2)] = {"2025-01-02"}
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "daily.csv"
            path.write_text(
                "Media type,Date Played,Track Description,Track Identifier,Hours,"
                "Play Count,Skip Count,Play Duration Milliseconds\n"
                "AUDIO,20250101,A - SecretUnique,1,1,10,0,1000\n"
                "AUDIO,20250101,A - SecretAmbiguous,2,\"1,2\",20,0,2000\n"
                "AUDIO,20250101,A - SecretMissing,3,1,30,0,3000\n"
            )
            report = {}
            audit.daily_rows(path, report, matches, Counter())
            self.assertEqual(report["eligible"]["rows"], 3)
            self.assertEqual(report["eligible"]["plays"], 60)
            self.assertEqual(report["eligible"]["ms"], 6000)
            coverage = report["candidate_local_days"]
            for rule in ("utc_end_all_hours", "local_start", "utc_start", "utc_end"):
                buckets = coverage[rule]
                self.assertEqual(
                    set(buckets), {"candidate", "unique", "ambiguous", "unmatched"}
                )
                self.assertEqual(buckets["candidate"]["rows"], 2)
                self.assertEqual(buckets["candidate"]["plays"], 30)
                self.assertEqual(buckets["candidate"]["ms"], 3000)
                self.assertAlmostEqual(
                    buckets["candidate"]["shares"]["rows"], 2 / 3, places=6
                )
                self.assertAlmostEqual(
                    buckets["candidate"]["shares"]["plays"], 0.5, places=6
                )
                self.assertAlmostEqual(
                    buckets["candidate"]["shares"]["ms"], 0.5, places=6
                )
                self.assertEqual(buckets["unique"]["rows"], 1)
                self.assertEqual(buckets["ambiguous"]["rows"], 1)
                self.assertEqual(buckets["unmatched"]["rows"], 1)
            self.assertNotIn("SecretUnique", json.dumps(report))
            self.assertNotIn("SecretAmbiguous", json.dumps(report))

    def test_v2_missing_daily_and_playlists_preserve_unknown_measures(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(audit, "LOCAL", Path(tmp)):
            export = Path(tmp) / "export"
            demo.generate_export(export, scale="small")
            root = library.locate_activity_dir(export)
            for name in (library.DAILY_TRACKS_CSV, library.PLAYLISTS_ZIP):
                (Path(root) / name).unlink()
            output = Path(tmp) / "published"
            self.assertEqual(import_pipeline.run_pipeline(
                input_path=export, output_dir=output, profile="core"), 0)
            report = audit.audit(export, output / "listening.duckdb", True)
            self.assertFalse(report["inventory"]["daily"]["available"])
            self.assertIsNone(report["inventory"]["daily"]["eligible"]["plays"])
            self.assertIsNone(report["published"]["daily"]["plays"])
            self.assertIsNone(report["comparison"]["metrics"]["home"]["plays"])

    def test_v2_rebuild_and_counter_drift(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(audit, "LOCAL", Path(tmp)):
            export = Path(tmp) / "export"
            demo.generate_export(export, scale="small")
            output = Path(tmp) / "published"
            self.assertEqual(import_pipeline.run_pipeline(
                input_path=export, output_dir=output, profile="core"), 0)
            database = output / "listening.duckdb"
            report = audit.audit(export, database, True)
            json.dumps(report)
            metrics = report["published"]
            self.assertGreater(metrics["daily"]["rows"], 0)
            for measure in audit.MEASURES:
                self.assertEqual(metrics["daily"][measure], metrics["home"][measure])
                self.assertEqual(metrics["daily"][measure], sum(
                    metrics[k][measure] or 0 for k in ("detail", "unallocated")))
            self.assertIn("fact_links", report["comparison"]["delta"])
            for name, delta in report["comparison"]["delta"].items():
                self.assertEqual(delta, {"published_only": 0, "fresh_only": 0}, name)
            with duckdb.connect(str(database)) as db:
                db.execute("""UPDATE daily_track_counts SET plays=coalesce(plays,0)+1
                              WHERE count_id=(SELECT min(count_id) FROM daily_track_counts)""")
            changed = audit.audit(export, database, True)
            self.assertEqual(changed["comparison"]["delta"]["daily_track_counts"],
                             {"published_only": 1, "fresh_only": 1})
            self.assertEqual(changed["published"]["daily"]["plays"], metrics["daily"]["plays"]+1)

    def test_independent_review_reports_zero_denominator_and_unknown_accuracy(self):
        db = duckdb.connect()
        self.addCleanup(db.close)
        db.execute("""
            CREATE TABLE tracks AS SELECT * FROM (VALUES
              (1,1,'Secret One','confirmed',1,1000),
              (2,2,'Secret Two','probable',NULL,2000)
            ) t(track_id,source_row,title,recording_status,recording_id,duration_ms);
            CREATE TABLE observations AS SELECT * FROM (VALUES
              (1,'A','USABC2300001'),(2,'A',NULL)
            ) o(row_id,artist,isrc);
            CREATE TABLE recordings AS SELECT 1 recording_id,'USABC2300001' isrc;
            CREATE TABLE daily_track_counts AS SELECT * FROM (VALUES
              (1,'1',3,1,1000),(2,'2',4,0,2000)
            ) d(track_id,raw_track_id,plays,skips,reported_ms);
        """)
        result = audit.identity(db, {})
        review = result["independent_review"]
        self.assertEqual(review["reviewed"], 0)
        self.assertEqual(review["correct"], 0)
        self.assertEqual(review["incorrect"], 0)
        self.assertEqual(review["undecided"], 0)
        self.assertEqual(review["denominator"], 0)
        self.assertIsNone(review["accuracy"])
        self.assertFalse(review["available"])
        self.assertEqual(result["accepted_track_link_sample"]["sample_size"], 2)
        self.assertEqual(result["accepted_track_link_sample"]["population"], 2)
        self.assertEqual(result["unlinked_pair_sample"]["sample_size"], 0)
        self.assertEqual(result["unlinked_pair_sample"]["population"], 0)
        self.assertNotIn("Secret One", json.dumps(result))
