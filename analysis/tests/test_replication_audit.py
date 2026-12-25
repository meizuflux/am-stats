#!/usr/bin/env python3
"""Synthetic tests for the independent replication audit."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

_THIS_DIR = Path(__file__).resolve().parent.parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats.metrics import cooccurrence  # noqa: E402
from experiments import replication_audit as ra  # noqa: E402


class ReplicationAuditTests(unittest.TestCase):
    def test_prepare_conserves_segments_and_duration(self) -> None:
        evs = ra.synth_events("null", 11)
        records, cons = ra.prepare_independent(evs)
        self.assertEqual(cons["input_segments"], cons["output_segments"])
        self.assertEqual(cons["input_ms"], cons["output_ms"])
        self.assertTrue(cons["rows_conserved"])
        self.assertTrue(cons["duration_conserved"])
        self.assertEqual(len(records), cons["plays"])
        self.assertTrue(all(r.autoplay is False for r in records))

    def test_decomposition_is_mutually_exclusive(self) -> None:
        stats = {
            ("a", "b"): {"replication": {"sessions": 0, "days": 0, "log2_effect": 0.0, "p": 1.0, "q": 1.0}},
            ("a", "c"): {"replication": {"sessions": 1, "days": 1, "log2_effect": 2.0, "p": 0.01, "q": 1.0}},
            ("a", "d"): {"replication": {"sessions": 4, "days": 2, "log2_effect": -1.0, "p": 0.9, "q": 1.0}},
            ("a", "e"): {"replication": {"sessions": 4, "days": 2, "log2_effect": 0.5, "p": 0.2, "q": 1.0}},
            ("a", "f"): {"replication": {"sessions": 4, "days": 2, "log2_effect": 1.0, "p": 0.02, "q": 0.2}},
            ("b", "c"): {"replication": {"sessions": 6, "days": 3, "log2_effect": 2.0, "p": 0.001, "q": 0.01}},
        }
        net = {"selected": list(stats.keys()), "stats": stats}
        dec = ra.decompose(net)
        self.assertEqual(
            dec["mutually_exclusive"],
            {
                "absent": 1,
                "insufficient_support": 1,
                "sign_reversal": 1,
                "weak_evidence": 1,
                "correction": 1,
                "confirmed": 1,
            },
        )
        self.assertEqual(dec["partition_total"], 6)
        self.assertEqual(dec["support_testable"], 4)
        self.assertEqual(dec["positive_support_testable"], 3)

    def test_seeded_controls_match_original_and_calibrate(self) -> None:
        controls = ra.run_controls()
        self.assertTrue(controls["null"]["all_match_original"])
        self.assertEqual(controls["null"]["total_confirmed"], 0)
        self.assertTrue(controls["strong_positive"]["all_match_original"])
        self.assertGreater(controls["strong_positive"]["total_planted_confirmed"], 0)
        self.assertEqual(
            controls["strong_positive"]["total_planted_confirmed"],
            2 * controls["strong_positive"]["seeds"],
        )
        self.assertTrue(controls["sparse_positive"]["all_match_original"])

    def test_audit_records_agrees_with_original_on_control_seed(self) -> None:
        evs = ra.synth_events("strong_positive", 23)
        recs, _ = ra.prepare_independent(evs)
        ind = ra.audit_records(recs, "artist")
        orig = cooccurrence.run_network(ra.bridge_records(recs), "artist")
        self.assertEqual(len(ind["selected"]), orig["discovery"]["selected"])
        self.assertEqual(len(ind["confirmed"]), orig["discovery"]["confirmed"])
        self.assertEqual(ind["coverage"]["evaluated"], orig["coverage_counts"]["evaluated_pairs"])
        self.assertGreater(len(ind["confirmed"]), 0)

    def test_synthetic_export_report_is_aggregate_only(self) -> None:
        evs = ra.synth_events("null", 11)
        result = ra.analyze_export(evs)
        self.assertFalse(result["validation"]["segments_match"])
        self.assertTrue(result["validation"]["rows_conserved"])
        self.assertTrue(result["validation"]["duration_conserved"])
        self.assertTrue(result["networks"]["artist"]["original_agreement"]["selected"])
        self.assertTrue(result["networks"]["track"]["original_agreement"]["confirmed"])
        report = ra.render_report(result)
        self.assertIn("Mutually exclusive zero-replication decomposition", report)
        self.assertIn("Seeded synthetic controls", report)
        self.assertNotIn("trk_", report)
        self.assertNotIn("Artist a", report)


if __name__ == "__main__":
    unittest.main()
