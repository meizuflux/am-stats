#!/usr/bin/env python3
"""Synthetic tests for the opt-in reconciled dashboard emitter."""

from __future__ import annotations

import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.reports import dashboard  # noqa: E402
from amstats.identity import reconcile  # noqa: E402
from amstats.identity import reconcile_dashboard  # noqa: E402
from tests import test_reconcile  # noqa: E402


class ReconcileDashboardTest(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.fixture = test_reconcile.build_fixture(self.root / "input")
        self.output = self.root / "reconciliation.json"
        self.dashboard_output = self.root / "reconciliation" / "dashboard.json"
        self.fake = test_reconcile.FakeModules()

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def run_pipeline(self, **kwargs):
        with self.fake.patch():
            return reconcile.run_reconciliation(
                self.fixture,
                self.output,
                dashboard_output_path=self.dashboard_output,
                **kwargs,
            )

    def test_reconciled_days_match_dashboard_attribution(self) -> None:
        from collections import Counter

        days_path = self.root / "days.json"
        result = self.run_pipeline(days_output_path=days_path)
        days = json.loads(days_path.read_text())["days"]
        from_days = Counter()
        for date, rows in days.items():
            for row in rows:
                from_days[(date, row["artist"], row["genre"])] += row["milliseconds"]
        from_dashboard = Counter({
            (row["date"], row["artist"], row["genre"]): row["milliseconds"]
            for row in result["dashboard"]["rows"]
        })
        self.assertEqual(from_days, from_dashboard)
        recovered = [r for r in days["2026-10-30"] if r["title"] == "Missing Both"]
        self.assertEqual(recovered[0]["artist"], "Recovered Artist")
        self.assertIsNone(recovered[0]["reason"])

    def test_schema_conservation_and_exact_grouping(self) -> None:
        result = self.run_pipeline()
        payload = result["dashboard"]
        self.assertEqual(set(payload), {"schemaVersion", "endDate", "rows"})
        self.assertEqual(payload["schemaVersion"], 1)
        self.assertEqual(payload["endDate"], "2026-10-30")
        reconcile_dashboard.validate_dashboard_payload(payload)

        expected = [
            {"date": "2026-09-01", "artist": None, "genre": None, "milliseconds": 10000},
            {"date": "2026-10-28", "artist": "Observed Artist", "genre": "Jazz", "milliseconds": 20000},
            {"date": "2026-10-28", "artist": "Remix Artist", "genre": None, "milliseconds": 25000},
            {"date": "2026-10-30", "artist": "Known Artist", "genre": "Rock", "milliseconds": 30000},
            {"date": "2026-10-30", "artist": "Recovered Artist", "genre": "Pop", "milliseconds": 15000},
            {"date": "2026-10-30", "artist": None, "genre": None, "milliseconds": 5000},
        ]
        self.assertEqual(payload["rows"], expected)

        key = reconcile_dashboard.default_row_sort_key
        items = [
            ((row["date"], row["artist"], row["genre"]), row["milliseconds"])
            for row in payload["rows"]
        ]
        self.assertEqual(items, sorted(items, key=key))

        total_ms = sum(row["milliseconds"] for row in payload["rows"])
        self.assertEqual(total_ms, 105000)
        document = result["document"]
        self.assertEqual(total_ms, document["observed"]["includedMs"])
        self.assertEqual(document["observed"]["includedRows"], 6)

        baseline_payload, baseline_report = dashboard.analyze_export(self.fixture)
        self.assertEqual(baseline_payload["schemaVersion"], 1)
        self.assertEqual(baseline_payload["endDate"], payload["endDate"])
        self.assertEqual(baseline_payload["rows"], baseline_payload["rows"])
        before_dates: dict[str, int] = {}
        for row in baseline_payload["rows"]:
            before_dates[row["date"]] = before_dates.get(row["date"], 0) + row["milliseconds"]
        after_dates: dict[str, int] = {}
        for row in payload["rows"]:
            after_dates[row["date"]] = after_dates.get(row["date"], 0) + row["milliseconds"]
        self.assertEqual(before_dates, after_dates)
        self.assertEqual(sum(before_dates.values()), baseline_report["includedMs"])

    def test_only_confirmed_probable_fill_missing_fields(self) -> None:
        payload = self.run_pipeline()["dashboard"]
        rows = {
            (row["date"], row["artist"], row["genre"]): row["milliseconds"]
            for row in payload["rows"]
        }
        # Confirmed fills both missing fields.
        self.assertEqual(rows[("2026-10-30", "Recovered Artist", "Pop")], 15000)
        # Confirmed fills only missing genre; observed artist is preserved
        # and the conflicting resolver artist is never applied.
        self.assertEqual(rows[("2026-10-28", "Observed Artist", "Jazz")], 20000)
        self.assertNotIn(("2026-10-28", "Other Artist", "Jazz"), rows)
        self.assertNotIn(("2026-10-28", "Observed Artist", None), rows)
        # Probable fills missing artist only; missing genre stays null.
        self.assertEqual(rows[("2026-10-28", "Remix Artist", None)], 25000)
        # Ambiguous and unresolved stay untouched with null attribution.
        self.assertEqual(rows[("2026-09-01", None, None)], 10000)
        self.assertEqual(rows[("2026-10-30", None, None)], 5000)
        self.assertNotIn(("2026-09-01", "Candidate A", "Metal"), rows)

    def test_deterministic_ordering_merges_groups_and_handles_nulls(self) -> None:
        reconciler = reconcile.Reconciler(object())
        events = [
            {"row": 0, "date": "2026-01-02", "title": "T", "album": "A", "artist": None, "genre": None, "duration_ms": 100, "media_duration_ms": 102, "item_type": "STREAM", "artist_provenance": "unresolved", "genre_provenance": "unresolved"},
            {"row": 1, "date": "2026-01-02", "title": "T", "album": "A", "artist": None, "genre": None, "duration_ms": 50, "media_duration_ms": 102, "item_type": "STREAM", "artist_provenance": "unresolved", "genre_provenance": "unresolved"},
            {"row": 2, "date": "2026-01-01", "title": "K", "album": "A", "artist": "Zed", "genre": None, "duration_ms": 70, "media_duration_ms": 100, "item_type": "STREAM", "artist_provenance": "library_exact", "genre_provenance": "unresolved"},
            {"row": 3, "date": "2026-01-01", "title": "K2", "album": "A", "artist": "Alpha", "genre": "Rock", "duration_ms": 30, "media_duration_ms": 100, "item_type": "STREAM", "artist_provenance": "library_exact", "genre_provenance": "library_exact"},
            {"row": 4, "date": "2026-01-01", "title": "K3", "album": "A", "artist": None, "genre": "Jazz", "duration_ms": 20, "media_duration_ms": 100, "item_type": "STREAM", "artist_provenance": "unresolved", "genre_provenance": "library_exact"},
        ]
        class NoopResolver:
            def resolve(self, query):
                return {"status": "unresolved", "artist": None, "genre": None, "recording_key": None, "reason": "no_match", "evidence": []}
        reconciler.resolver = NoopResolver()
        for event in events:
            reconciler.on_event(event)
        report = {"endDate": "2026-01-02", "includedRows": 5, "includedMs": 270}
        payload = reconcile_dashboard.build_dashboard_payload(reconciler, report)
        self.assertEqual(
            [(r["date"], r["artist"], r["genre"], r["milliseconds"]) for r in payload["rows"]],
            [
                ("2026-01-01", "Alpha", "Rock", 30),
                ("2026-01-01", "Zed", None, 70),
                ("2026-01-01", None, "Jazz", 20),
                ("2026-01-02", None, None, 150),
            ],
        )
        self.assertEqual(sum(r["milliseconds"] for r in payload["rows"]), 270)

    def test_cli_sidecar_privacy_and_conservation_summary(self) -> None:
        report_path = self.root / "reconciliation" / "dashboard-report.json"
        buffer = io.StringIO()
        with self.fake.patch(), contextlib.redirect_stdout(buffer):
            code = reconcile.main(
                [
                    "--input", str(self.fixture),
                    "--output", str(self.output),
                    "--dashboard-output", str(self.dashboard_output),
                    "--dashboard-report", str(report_path),
                ]
            )
        self.assertEqual(code, 0)
        printed = buffer.getvalue()
        self.assertIn("reconciled_dashboard:", printed)
        self.assertIn("per_date_preserved=True", printed)
        self.assertTrue(self.dashboard_output.is_file())
        self.assertTrue(report_path.is_file())
        summary = json.loads(report_path.read_text(encoding="utf-8"))
        self.assertEqual(summary["mode"], "reconciled-dashboard")
        self.assertTrue(summary["conservation"]["preserved"])
        self.assertEqual(summary["totals"]["before"]["ms"], 105000)
        self.assertEqual(summary["totals"]["after"]["ms"], 105000)
        self.assertEqual(summary["rowsChanged"], 3)
        self.assertEqual(summary["fills"]["events"], 3)
        self.assertEqual(summary["fills"]["ms"], 60000)
        self.assertEqual(summary["fills"]["artist"], {"events": 2, "ms": 40000})
        self.assertEqual(summary["fills"]["genre"], {"events": 2, "ms": 35000})
        self.assertEqual(summary["unassignedArtist"]["before"], {"events": 4, "ms": 55000})
        self.assertEqual(summary["unassignedArtist"]["after"], {"rows": 2, "ms": 15000})
        self.assertEqual(summary["unassignedGenre"]["before"], {"events": 5, "ms": 75000})
        self.assertEqual(summary["unassignedGenre"]["after"], {"rows": 3, "ms": 40000})
        self.assertEqual(summary["conservation"]["rowsBefore"], 5)
        self.assertEqual(summary["conservation"]["rowsAfter"], 6)
        self.assertEqual(summary["provenance"]["candidateCount"], 4)

        private_values = (
            "Missing Both",
            "Recovered Artist",
            "Remix",
            "Observed Artist",
            "Other Artist",
            "Candidate A",
            "USABC",
            "Known Song",
        )
        for value in private_values:
            self.assertNotIn(value, printed)
            self.assertNotIn(value, report_path.read_text(encoding="utf-8"))

        payload = json.loads(self.dashboard_output.read_text(encoding="utf-8"))
        reconcile_dashboard.validate_dashboard_payload(payload)

    def test_dashboard_report_defaults_next_to_dashboard_output(self) -> None:
        result = self.run_pipeline()
        expected_report = self.dashboard_output.with_name("dashboard-report.json")
        self.assertEqual(result["dashboardReportPath"], expected_report)
        self.assertTrue(expected_report.is_file())

    def test_default_reconciliation_does_not_emit_dashboard(self) -> None:
        with self.fake.patch():
            result = reconcile.run_reconciliation(self.fixture, self.output)
        self.assertNotIn("dashboard", result)
        self.assertFalse(self.dashboard_output.exists())

    def test_dashboard_report_without_dashboard_output_fails(self) -> None:
        with self.fake.patch():
            with self.assertRaises(reconcile.ReconciliationError):
                reconcile.run_reconciliation(
                    self.fixture,
                    self.output,
                    dashboard_report_path=self.root / "report.json",
                )


if __name__ == "__main__":
    unittest.main()
