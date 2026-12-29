import json
import tempfile
import unittest
from collections import Counter
from datetime import datetime
from pathlib import Path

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
