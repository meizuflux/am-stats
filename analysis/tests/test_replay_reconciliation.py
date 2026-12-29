#!/usr/bin/env python3
from __future__ import annotations
import csv, json, os, stat, subprocess, sys, tempfile, unittest
from pathlib import Path
THIS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(THIS_DIR))
from amstats.validation import replay_reconciliation as rr  # noqa: E402
DAILY_FIELDS = ["Track Identifier", "Media type", "Date Played", "Play Duration Milliseconds", "Track Description"]
PLAY_FIELDS = ["Event Type", "Media Type", "Item Type", "Event Start Timestamp", "UTC Offset In Seconds", "Play Duration Milliseconds", "Song Name", "Album Name"]
def daily(**overrides: str) -> dict[str, str]:
    row = {"Track Identifier": "id-1", "Media type": "AUDIO", "Date Played": "2024-01-01", "Play Duration Milliseconds": "1000", "Track Description": "Artist - Song"}
    row.update(overrides)
    return row
def play(**overrides: str) -> dict[str, str]:
    row = {"Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT", "Event Start Timestamp": "2024-01-01T12:00:00Z", "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "1000", "Song Name": "Song", "Album Name": "Album"}
    row.update(overrides)
    return row
def write_export(root: Path, daily_rows: list[dict[str, str]], play_rows: list[dict[str, str]], *, daily_fields=None, play_fields=None) -> Path:
    activity = root / "Apple Music Activity"
    activity.mkdir(parents=True, exist_ok=True)
    for name, fields, rows in ((rr.DAILY_CSV, daily_fields or DAILY_FIELDS, daily_rows), (rr.PLAY_CSV, play_fields or PLAY_FIELDS, play_rows)):
        with open(activity / name, "w", encoding="utf-8", newline="") as handle:
            writer = csv.DictWriter(handle, fieldnames=fields)
            writer.writeheader()
            for row in rows:
                writer.writerow({field: row.get(field, "") for field in fields})
    return root
class ReplayReconciliationTests(unittest.TestCase):
    def test_uses_shared_timestamp_helpers_and_documents_utc_start_rule(self) -> None:
        from amstats.ingestion import timestamps

        self.assertIs(rr.LOCAL_REASONS, timestamps.LOCAL_TIME_EXCLUSION_REASONS)
        self.assertFalse(hasattr(rr, "dashboard"))
        report = rr.reconcile(
            write_export(
                Path(self.tmp.name) / "timestamps",
                [daily(**{"Date Played": "2024-01-01"})],
                [play(**{"Event Start Timestamp": "2024-01-01T12:00:00Z"})],
            )
        )
        self.assertIn("UTC start", report["definitions"]["playActivityMs"])
        self.assertTrue(
            any("UTC start date, not UTC end" in item for item in report["limitations"])
        )

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
    def tearDown(self) -> None:
        self.tmp.cleanup()
    def report(self, daily_rows, play_rows, **kwargs):
        return rr.reconcile(write_export(self.root / "export", daily_rows, play_rows, **kwargs))
    def test_exact_conservation_and_decomposition(self) -> None:
        daily_rows = [daily(**{"Date Played": "2024-01-01", "Play Duration Milliseconds": "1000"}), daily(**{"Date Played": "2024-01-03", "Play Duration Milliseconds": "0"}), daily(**{"Date Played": "2024-01-04", "Play Duration Milliseconds": "500"}), daily(**{"Date Played": "2024-01-05", "Play Duration Milliseconds": "800"})]
        play_rows = [play(**{"Date Played": "2024-01-01", "Item Type": "AGGREGATE_NON_CATALOG_PLAY_TIME", "Play Duration Milliseconds": "100"}), play(**{"Item Type": "TIMED_METADATA_PING", "Play Duration Milliseconds": "50"}), play(**{"Item Type": "STREAM", "Play Duration Milliseconds": "25"}), play(**{"Item Type": "ITUNES_STORE_CONTENT", "Play Duration Milliseconds": "500"}), play(**{"Item Type": "CATALOG_TRACK", "Play Duration Milliseconds": "10"}), play(**{"Event Start Timestamp": "2024-01-02T12:00:00Z", "Play Duration Milliseconds": "400"}), play(**{"Event Start Timestamp": "2024-01-03T12:00:00Z", "Play Duration Milliseconds": "250"}), play(**{"Event Start Timestamp": "2024-01-05T12:00:00Z", "Play Duration Milliseconds": "20"})]
        report = self.report(daily_rows, play_rows)
        overall = report["overall"]
        self.assertEqual((overall["playActivityMs"], overall["dailyMs"], overall["deltaMs"]), (1355, 2300, -945))
        decomposition = overall["decomposition"]
        self.assertEqual((decomposition["noncatalogMs"], decomposition["pingMs"], decomposition["streamMs"], decomposition["otherMs"]), (100, 50, 25, 10))
        catalog = decomposition["catalogMinusDaily"]
        self.assertEqual((catalog["absentDailyMs"], catalog["zeroDailyMs"], catalog["dailyOnlyNegativeMs"], catalog["bothPositiveResidualMs"]), (400, 250, -500, -1280))
        self.assertEqual(catalog["totalMs"], -1130)
        self.assertTrue(overall["conservation"]["exact"])
        series = report["dailySeries"]
        self.assertEqual(len(series), 5)
        self.assertEqual(sum(day["deltaMs"] for day in series), overall["deltaMs"])
        self.assertEqual(sum(day["dailyMs"] for day in series), overall["dailyMs"])
        self.assertEqual(sum(day["playActivityMs"] for day in series), overall["playActivityMs"])
        self.assertEqual(report["yearly"]["2024"], overall)
        self.assertTrue(report["exclusions"]["dailyTracks"]["rowsConserved"])
        self.assertTrue(report["exclusions"]["playActivity"]["rowsConserved"])
    def test_gaps_leap_and_disjoint_windows(self) -> None:
        report = self.report([daily(**{"Date Played": "2024-02-28", "Play Duration Milliseconds": "100"}), daily(**{"Date Played": "2024-03-01", "Play Duration Milliseconds": "200"})], [play(**{"Event Start Timestamp": "2024-02-28T12:00:00Z", "Play Duration Milliseconds": "100"}), play(**{"Event Start Timestamp": "2024-03-01T12:00:00Z", "Play Duration Milliseconds": "200"})])
        self.assertEqual(report["commonRange"], {"startDate": "2024-02-28", "endDate": "2024-03-01", "dayCount": 3})
        self.assertEqual([day["date"] for day in report["dailySeries"]], ["2024-02-28", "2024-02-29", "2024-03-01"])
        self.assertEqual((report["dailySeries"][1]["dailyMs"], report["dailySeries"][1]["deltaMs"]), (0, 0))
        disjoint = self.report([daily(**{"Date Played": "2024-01-01"})], [play(**{"Event Start Timestamp": "2024-02-01T12:00:00Z"})])
        self.assertIsNone(disjoint["commonRange"])
        self.assertEqual(disjoint["dailySeries"], [])
        self.assertEqual((disjoint["overall"]["playActivityMs"], disjoint["overall"]["dailyMs"], disjoint["overall"]["deltaMs"]), (0, 0, 0))
        self.assertEqual(disjoint["exclusions"]["dailyTracks"]["outOfRange"]["noCommonRangeRows"], 1)
        self.assertEqual(disjoint["exclusions"]["playActivity"]["outOfRange"]["noCommonRangeRows"], 1)
        self.assertEqual(disjoint["trailingLag"]["latestDateDeltaDays"], 31)
        self.assertEqual(disjoint["trailingLag"]["dailyLagsPlayActivityAtLatestDays"], 31)
    def test_offset_crossing_local_date_sensitivity(self) -> None:
        report = self.report([daily(**{"Date Played": "2023-12-31", "Play Duration Milliseconds": "100"}), daily(**{"Date Played": "2024-01-01", "Play Duration Milliseconds": "100"})], [play(**{"Event Start Timestamp": "2023-12-31T23:30:00Z", "UTC Offset In Seconds": "3600", "Play Duration Milliseconds": "100"}), play(**{"Event Start Timestamp": "2024-01-01T12:00:00Z", "Play Duration Milliseconds": "20"})])
        sensitivity = report["localDateSensitivity"]
        self.assertEqual((sensitivity["overall"]["shiftedDateRows"], sensitivity["overall"]["shiftedDateMs"]), (1, 100))
        self.assertEqual(sensitivity["overall"]["deltaShiftMs"], 0)
        y2023, y2024 = sensitivity["byYear"]["2023"], sensitivity["byYear"]["2024"]
        self.assertEqual((y2023["playActivityUtcMs"], y2023["playActivityLocalMs"], y2023["deltaShiftMs"]), (100, 0, -100))
        self.assertEqual((y2024["playActivityUtcMs"], y2024["playActivityLocalMs"], y2024["deltaShiftMs"]), (20, 120, 100))
        self.assertEqual(y2023["utcDeltaMs"], 0)
        self.assertEqual(y2023["localDeltaMs"], -100)
    def test_local_date_sensitivity_scopes_shifts_and_exclusions_to_common_utc_range(self) -> None:
        daily_rows = [daily(**{"Date Played": "2023-12-31", "Play Duration Milliseconds": "100"}), daily(**{"Date Played": "2024-01-01", "Play Duration Milliseconds": "100"})]
        play_rows = [play(**{"Event Start Timestamp": "2023-12-30T23:30:00Z", "UTC Offset In Seconds": "3600", "Play Duration Milliseconds": "10"}), play(**{"Event Start Timestamp": "2024-01-02T00:30:00Z", "UTC Offset In Seconds": "-3600", "Play Duration Milliseconds": "20"}), play(**{"Event Start Timestamp": "2023-12-31T23:30:00Z", "UTC Offset In Seconds": "3600", "Play Duration Milliseconds": "30"}), play(**{"Event Start Timestamp": "2024-01-01T12:00:00Z", "UTC Offset In Seconds": "", "Play Duration Milliseconds": "40"}), play(**{"Event Start Timestamp": "2024-01-01T13:00:00Z", "Play Duration Milliseconds": "50"}), play(**{"Event Start Timestamp": "2023-12-30T12:00:00Z", "UTC Offset In Seconds": "", "Play Duration Milliseconds": "15"}), play(**{"Event Start Timestamp": "2024-01-02T12:00:00Z", "UTC Offset In Seconds": "999999", "Play Duration Milliseconds": "25"})]
        report = self.report(daily_rows, play_rows)
        sensitivity, overall = report["localDateSensitivity"], report["localDateSensitivity"]["overall"]
        self.assertEqual(report["commonRange"], {"startDate": "2023-12-31", "endDate": "2024-01-01", "dayCount": 2})
        self.assertEqual((overall["playActivityUtcMs"], overall["playActivityLocalMs"], overall["dailyMs"]), (120, 110, 200))
        self.assertEqual((overall["utcDeltaMs"], overall["localDeltaMs"], overall["deltaShiftMs"]), (-80, -90, -10))
        self.assertEqual((overall["shiftedDateRows"], overall["shiftedDateMs"]), (1, 30))
        self.assertEqual((overall["localDateExcludedRows"], overall["localDateExcludedMs"]), (1, 40))
        self.assertEqual(overall["localDateExcludedByReason"]["missing_offset"], {"rows": 1, "ms": 40})
        self.assertEqual(overall["localDateExcludedByReason"]["out_of_range_offset"], {"rows": 0, "ms": 0})
        self.assertEqual(report["exclusions"]["localDateSensitivity"]["byReason"], overall["localDateExcludedByReason"])
        y2023, y2024 = sensitivity["byYear"]["2023"], sensitivity["byYear"]["2024"]
        self.assertEqual((y2023["shiftedDateRows"], y2023["shiftedDateMs"], y2023["localDateExcludedRows"], y2023["localDateExcludedMs"]), (1, 30, 0, 0))
        self.assertEqual((y2024["shiftedDateRows"], y2024["shiftedDateMs"], y2024["localDateExcludedRows"], y2024["localDateExcludedMs"]), (0, 0, 1, 40))
        self.assertEqual((y2023["utcDeltaMs"], y2023["localDeltaMs"], y2023["deltaShiftMs"]), (-70, -90, -20))
        self.assertEqual((y2024["utcDeltaMs"], y2024["localDeltaMs"], y2024["deltaShiftMs"]), (-10, 0, 10))
        for key in ("shiftedDateRows", "shiftedDateMs", "localDateExcludedRows", "localDateExcludedMs", "utcDeltaMs", "localDeltaMs", "deltaShiftMs"):
            self.assertEqual(sum(year[key] for year in sensitivity["byYear"].values()), overall[key])
    def test_exclusions_radio_out_of_range_invalids_and_privacy(self) -> None:
        marker = "PRIV_SECRET_TOKEN_987"
        daily_rows = [daily(**{"Date Played": "2023-12-31", "Play Duration Milliseconds": "700", "Track Identifier": marker, "Track Description": f"{marker} - {marker}"}), daily(**{"Date Played": "2024-01-01", "Play Duration Milliseconds": "1000"}), daily(**{"Date Played": "2024-01-02", "Play Duration Milliseconds": "0"}), daily(**{"Date Played": "2024-01-03", "Play Duration Milliseconds": "500"}), daily(**{"Track Description": "Beats 1", "Play Duration Milliseconds": "1234"}), daily(**{"Media type": "VIDEO"}), daily(**{"Date Played": "20240230"}), daily(**{"Play Duration Milliseconds": "-5"}), daily(**{"Play Duration Milliseconds": "1.5"})]
        play_rows = [play(**{"Event Start Timestamp": "2024-01-01T12:00:00Z", "UTC Offset In Seconds": "", "Play Duration Milliseconds": "1000", "Song Name": marker, "Album Name": marker}), play(**{"Event Start Timestamp": "2024-01-01T13:00:00Z", "UTC Offset In Seconds": "999999", "Play Duration Milliseconds": "500"}), play(**{"Event Start Timestamp": "2024-01-05T12:00:00Z", "Play Duration Milliseconds": "300"}), play(**{"Event Type": "PLAY_START"}), play(**{"Media Type": "VIDEO"}), play(**{"Play Duration Milliseconds": "0"}), play(**{"Play Duration Milliseconds": "-3"}), play(**{"Play Duration Milliseconds": "1.5"}), play(**{"Play Duration Milliseconds": "abc"}), play(**{"Play Duration Milliseconds": ""}), play(**{"Event Start Timestamp": "not-a-time"}), play(**{"Event Start Timestamp": ""})]
        report = self.report(daily_rows, play_rows)
        exclusions = report["exclusions"]
        d_ex = exclusions["dailyTracks"]
        self.assertEqual(d_ex["byReason"], {"nonAudio": 1, "radio": 1, "invalidDate": 1, "invalidDuration": 2})
        self.assertEqual((d_ex["radioExcludedMs"], d_ex["zeroDurationRetainedRows"]), (1234, 1))
        self.assertEqual((d_ex["invalidDurationByCategory"]["negative"], d_ex["invalidDurationByCategory"]["non_integer"]), (1, 1))
        self.assertEqual((d_ex["outOfRange"]["leadingRows"], d_ex["outOfRange"]["leadingMs"], d_ex["outOfRange"]["trailingRows"]), (1, 700, 0))
        self.assertTrue(d_ex["rowsConserved"])
        p_ex = exclusions["playActivity"]
        self.assertEqual((p_ex["rowsScanned"], p_ex["audioPlayEndRows"], p_ex["otherEventRows"], p_ex["nonAudioPlayEndRows"]), (12, 10, 1, 1))
        self.assertEqual((p_ex["retainedRows"], p_ex["invalidDurationRows"], p_ex["missingTimestampRows"], p_ex["invalidTimestampRows"]), (3, 5, 1, 1))
        self.assertEqual(p_ex["invalidDurationByCategory"], {"blank": 1, "zero": 1, "negative": 1, "non_integer": 1, "non_numeric": 1, "non_finite": 0})
        self.assertEqual((p_ex["outOfRange"]["trailingRows"], p_ex["outOfRange"]["trailingMs"], p_ex["inRangeMs"]), (1, 300, 1500))
        self.assertTrue(p_ex["rowsConserved"])
        local = report["localDateSensitivity"]
        self.assertEqual((local["overall"]["localDateExcludedRows"], local["overall"]["localDateExcludedMs"]), (2, 1500))
        self.assertEqual(local["overall"]["localDateExcludedByReason"]["missing_offset"], {"rows": 1, "ms": 1000})
        self.assertEqual(local["overall"]["localDateExcludedByReason"]["out_of_range_offset"], {"rows": 1, "ms": 500})
        self.assertEqual((local["overall"]["outOfRange"]["trailingRows"], local["overall"]["outOfRange"]["trailingMs"]), (1, 300))
        self.assertEqual(report["trailingLag"]["dailyLagsPlayActivityAtLatestDays"], 2)
        self.assertEqual(report["trailingLag"]["playActivityLagsDailyAtLatestDays"], 0)
        self.assertEqual(report["trailingLag"]["trailingExcluded"]["playActivity"], {"rows": 1, "ms": 300})
        self.assertNotIn(marker, json.dumps(report))
        self.assertTrue(any("not causal claims" in item for item in report["limitations"]))
    def test_cli_atomic_private_mode_defaults_and_error_privacy(self) -> None:
        self.assertEqual((rr.DEFAULT_INPUT, rr.DEFAULT_OUTPUT), ("temp", "analysis/local/replay-reconciliation.json"))
        marker = "CLI_PRIVATE_MARKER_123"
        export = write_export(self.root / "export", [daily(**{"Track Description": f"{marker} - {marker}"})], [play(**{"Song Name": marker, "Album Name": marker})])
        output = self.root / "out" / "nested" / "report.json"
        env = os.environ.copy()
        env["PYTHONPATH"] = str(THIS_DIR) + (os.pathsep + env["PYTHONPATH"] if env.get("PYTHONPATH") else "")
        result = subprocess.run([sys.executable, "-m", "amstats.validation.replay_reconciliation", "--input", str(export), "--output", str(output)], env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(stat.S_IMODE(output.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(output.parent.stat().st_mode), 0o700)
        self.assertEqual([path.name for path in output.parent.iterdir()], ["report.json"])
        text = output.read_text(encoding="utf-8")
        self.assertEqual(json.loads(text)["schemaVersion"], 1)
        for blob in (text, result.stdout, result.stderr):
            self.assertNotIn(marker, blob)
        bad_root = self.root / marker / "bad"
        write_export(bad_root, [daily()], [play()], daily_fields=["Media type", "Date Played"])
        bad_output = self.root / "bad-out" / "report.json"
        error = subprocess.run([sys.executable, "-m", "amstats.validation.replay_reconciliation", "--input", str(bad_root), "--output", str(bad_output)], env=env, capture_output=True, text=True)
        self.assertNotEqual(error.returncode, 0)
        self.assertNotIn("Traceback", error.stderr)
        self.assertNotIn(marker, error.stderr)
        self.assertFalse(bad_output.exists())
if __name__ == "__main__":
    unittest.main()
