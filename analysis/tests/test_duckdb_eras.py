#!/usr/bin/env python3
"""Synthetic parity tests for the complete DuckDB listening-era tables."""
from __future__ import annotations
import copy
import datetime as dt
import sys
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.reports import eras  # noqa: E402
from amstats.storage import duckdb_eras  # noqa: E402
from tests import test_eras  # noqa: E402
try:
    import duckdb
except ImportError:  # pragma: no cover - dependency is declared in pyproject
    duckdb = None
def base_report():
    return eras.run_analysis(
        test_eras.synthetic_export(48, 16, 120_000),
        test_eras.small_config(), include_sensitivity=True,
    )
def edge_report():
    report = base_report()
    primary = report["primary"]
    block = copy.deepcopy(primary["blocks"][0])
    block.update({
        "block_index": 1, "start_monday": "2025-12-22",
        "end_sunday": "2026-01-04", "supported_weeks": 2, "plays": 5,
        "duration_ms": 600_000, "penalty": 0.0,
        "segmentation": {"total_cost": 0.0, "objective": 0.0, "n_eras": 1,
                         "starts": [0], "ends": [2]},
        "calibration": {"calibrated": False,
                        "reason": "fixed penalty transferred from another run",
                        "penalty": 0.0, "replicates": 0,
                        "null_false_break_rate": None, "target_alpha": 0.05,
                        "block_weeks": 4, "rounds": []},
        "stability": {"replicates": 0, "original_era_boundaries": [],
                      "boundary_recovery_exact": {}, "boundary_recovery_near": {},
                      "era_count_mode": 1, "era_count_mode_frequency": 1.0,
                      "partition_exact_frequency": 1.0,
                      "note": "block shorter than two minimum eras; partition fixed by length rule"},
        "comparisons": [],
    })
    era = block["eras"][0]
    era.update({
        "era_index": 0, "start_monday": "2025-12-22",
        "end_sunday": "2026-01-04", "supported_weeks": 2, "plays": 5,
        "duration_ms": 600_000, "duration_hours": 0.167,
        "exposure_unit": "duration",
        "artist_concentration": {
            "unknown_share": 1.0, "hhi_known": None, "effective_known": None,
            "top1_known_share": None, "top5_known_share": None,
            "top_known_artist": None, "top_known_artist_share": None},
        "genre_concentration": {
            "unknown_share": 1.0, "hhi_known": None, "effective_known": None,
            "top1_known_share": None, "top5_known_share": None,
            "top_known_genre": None, "top_known_genre_share": None},
        "representative_tracks": [],
        "uncertainty": {"replicates": 20, "block_weeks": 1, "metrics": {
            "unknown_artist_share": {"low": 1.0, "high": 1.0},
            "unknown_genre_share": {"low": 1.0, "high": 1.0}}},
        "confidence": "low",
        "confidence_reasons": ["support=no", "boundary_stability=no",
                               "adjacent_hellinger=0.0000",
                               "single era in block; no internal boundary"],
        "support_ok": False, "stability_ok": False, "separation_ok": False,
        "evidence": {"prior_boundary": None,
                     "note": "first era in block; block edge is a coverage edge"},
        "drivers_vs_prior": None,
    })
    block["eras"] = [era]
    failure = {
        "block_index": 2, "start_monday": "2026-02-02",
        "end_sunday": "2026-02-15", "supported_weeks": 2,
        "plays": 0, "duration_ms": 0, "penalty": 0.0,
        "calibration": {"calibrated": False, "reason": "calibration disabled",
                        "penalty": 0.0, "replicates": 0,
                        "null_false_break_rate": None, "target_alpha": 0.05,
                        "block_weeks": 4, "rounds": []},
        "stability": None, "eras": [], "comparisons": [],
        "suppressed_reason": "segmentation failed under min_era_weeks rule",
    }
    primary["blocks"].extend([block, failure])
    primary["eras_compact"].append({
        "block_start_monday": "2025-12-22", "start_monday": "2025-12-22",
        "end_sunday": "2026-01-04", "supported_weeks": 2, "plays": 5,
        "duration_ms": 600_000, "confidence": "low"})
    primary["era_count"] = 3
    primary["penalty_map"]["2025-12-22"] = 0.0
    primary["coverage"]["analyzed_blocks"] = 3
    suppressed = {"start_monday": "2026-01-12", "end_sunday": "2026-01-18",
                  "supported_weeks": 1, "plays": 3, "duration_ms": 100,
                  "reason": "fewer than 6 supported weeks"}
    primary["coverage"]["suppressed_blocks"].append(copy.deepcopy(suppressed))
    report["sensitivity"][0]["coverage"]["suppressed_blocks"].append(
        copy.deepcopy(suppressed))
    primary["boundaries"][0]["penalty_multiple"] = None
    block0 = primary["blocks"][0]
    block0["comparisons"][0]["boundary"]["penalty_multiple"] = None
    block0["eras"][1]["evidence"]["prior_boundary"]["penalty_multiple"] = None
    block0["eras"][1]["drivers_vs_prior"]["boundary"]["penalty_multiple"] = None
    return report
def empty_report():
    report = base_report()
    primary = report["primary"]
    primary.update({"blocks": [], "eras_compact": [], "boundaries": [],
                    "penalty_map": {}, "era_count": 0})
    primary["coverage"].update({
        "observed_weeks": 2, "supported_weeks": 1, "unsupported_weeks": 1,
        "analyzed_blocks": 0,
        "suppressed_blocks": [{
            "start_monday": "2025-01-06", "end_sunday": "2025-01-12",
            "supported_weeks": 1, "plays": 5, "duration_ms": 1_800_000,
            "reason": "fewer than 6 supported weeks"}]})
    report["sensitivity"] = []
    report["limitations"] = []
    return report
def rows(con, table, where=None, params=None, order=None):
    sql = f"SELECT * FROM {table}"
    if where:
        sql += " WHERE " + where
    if order:
        sql += " ORDER BY " + order
    cursor = con.execute(sql, params or [])
    names = [column[0] for column in cursor.description]
    result = [dict(zip(names, row)) for row in cursor.fetchall()]
    return [{k: v.isoformat() if isinstance(v, dt.date) else v
             for k, v in row.items()} for row in result]
def one(con, table, where=None, params=None, order=None):
    return rows(con, table, where, params, order)[0]
def pick(row, keys):
    return {key: row[key] for key in keys}
def read_boundary(row):
    return pick(row, ("week_index", "start_monday", "split_gain",
                      "penalty_multiple", "combined_cost", "parts_cost",
                      "recovery_exact", "recovery_near"))
def read_coverage(con, scope):
    cov = one(con, "eras_coverage", "scope = ?", [scope])
    suppressed = [pick(row, ("start_monday", "end_sunday", "supported_weeks",
                              "plays", "duration_ms", "reason"))
                  for row in rows(con, "eras_suppressed_blocks", "scope = ?",
                                  [scope], "suppressed_index")]
    return {**pick(cov, ("observed_weeks", "supported_weeks",
                         "unsupported_weeks", "analyzed_blocks")),
            "suppressed_blocks": suppressed,
            **pick(cov, ("unsupported_plays", "unsupported_duration_ms"))}
def read_comparison(con, block_index, row):
    from_era, to_era = row["from_era"], row["to_era"]
    key = [block_index, from_era, to_era]
    comparison = {"hellinger_artist": row["hellinger_artist"],
                  "hellinger_genre": row["hellinger_genre"],
                  "from_era": from_era, "to_era": to_era}
    boundaries = rows(con, "eras_comparison_boundaries",
                      "block_index = ? AND from_era = ? AND to_era = ?", key)
    if boundaries:
        comparison["boundary"] = read_boundary(boundaries[0])
    for category in ("artist", "genre"):
        sets = rows(con, "eras_driver_sets",
                    "block_index = ? AND from_era = ? AND to_era = ? AND category = ?",
                    [*key, category])
        if not sets:
            continue
        driver_set = sets[0]
        drivers = rows(con, "eras_drivers",
                       "block_index = ? AND from_era = ? AND to_era = ? AND category = ?",
                       [*key, category],
                       "CASE direction WHEN 'rising' THEN 0 ELSE 1 END, driver_position")
        def build(direction):
            built = []
            for driver in [d for d in drivers if d["direction"] == direction]:
                item = pick(driver, (
                    "name", "prev_share", "cur_share", "delta", "delta_pp",
                    "ci_low_pp", "ci_high_pp", "p_value", "q_value",
                    "prev_plays", "cur_plays", "chronological_sign_consistent"))
                if category == "artist":
                    tracks = rows(
                        con, "eras_driver_tracks",
                        "block_index = ? AND from_era = ? AND to_era = ? "
                        "AND category = ? AND direction = ? AND driver_position = ?",
                        [*key, category, direction, driver["driver_position"]],
                        "track_position")
                    item["representative_tracks"] = [pick(track, (
                        "track_ref", "side", "plays", "duration_ms",
                        "share_of_total")) for track in tracks]
                built.append(item)
            return built
        comparison[f"{category}_drivers"] = {
            **pick(driver_set, ("candidates_tested", "significant_q_0_1",
                                "min_plays", "min_abs_delta_pp")),
            "rising": build("rising"), "falling": build("falling"),
            **pick(driver_set, ("unknown_share_prev", "unknown_share_cur",
                                "unknown_share_delta_pp"))}
    return comparison
def read_era(con, row, comparisons):
    block_index, era_index = row["block_index"], row["era_index"]
    key = [block_index, era_index]
    ac = one(con, "eras_artist_concentrations",
             "block_index = ? AND era_index = ?", key)
    gc = one(con, "eras_genre_concentrations",
             "block_index = ? AND era_index = ?", key)
    tracks = [pick(track, ("track_ref", "linked_artist", "plays",
                           "duration_ms", "share_of_total"))
              for track in rows(con, "eras_representative_tracks",
                                "block_index = ? AND era_index = ?", key,
                                "track_position")]
    unc = one(con, "eras_uncertainty", "block_index = ? AND era_index = ?", key)
    metrics = {metric["metric_name"]: pick(metric, ("low", "high"))
               for metric in rows(con, "eras_uncertainty_metrics",
                                  "block_index = ? AND era_index = ?", key,
                                  "metric_position")}
    reasons = [reason["reason"] for reason in rows(
        con, "eras_confidence_reasons", "block_index = ? AND era_index = ?",
        key, "reason_position")]
    evidence_row = one(con, "eras_evidence",
                       "block_index = ? AND era_index = ?", key)
    if evidence_row["note"] is not None:
        evidence = {"prior_boundary": None, "note": evidence_row["note"]}
    else:
        evidence = {
            "prior_boundary": read_boundary(one(
                con, "eras_evidence_boundaries",
                "block_index = ? AND era_index = ?", key)),
            "hellinger_artist_vs_prior": evidence_row["hellinger_artist_vs_prior"],
            "hellinger_genre_vs_prior": evidence_row["hellinger_genre_vs_prior"]}
    links = rows(con, "eras_era_driver_links",
                 "block_index = ? AND era_index = ?", key)
    era = pick(row, ("era_index", "start_monday", "end_sunday",
                     "supported_weeks", "plays", "duration_ms",
                     "duration_hours", "exposure_unit"))
    era.update({
        "artist_concentration": pick(ac, (
            "unknown_share", "hhi_known", "effective_known",
            "top1_known_share", "top5_known_share",
            "top_known_artist", "top_known_artist_share")),
        "genre_concentration": pick(gc, (
            "unknown_share", "hhi_known", "effective_known",
            "top1_known_share", "top5_known_share",
            "top_known_genre", "top_known_genre_share")),
        "representative_tracks": tracks,
        "uncertainty": {"replicates": unc["replicates"],
                        "block_weeks": unc["block_weeks"], "metrics": metrics},
        "confidence": row["confidence"], "confidence_reasons": reasons,
        "support_ok": row["support_ok"], "stability_ok": row["stability_ok"],
        "separation_ok": row["separation_ok"], "evidence": evidence,
        "drivers_vs_prior": (comparisons[(links[0]["from_era"],
                                          links[0]["to_era"])]
                             if links else None)})
    return era
def read_report(con):
    meta = one(con, "eras_report")
    validation = one(con, "eras_validation")
    extraction = one(con, "eras_extraction")
    primary_row = one(con, "eras_primary")
    primary_config = one(con, "eras_primary_config")
    report = {
        "schema_version": meta["schema_version"], "module": meta["module"],
        "privacy": meta["privacy"],
        "config": {k: v for k, v in one(con, "eras_config").items()
                   if k != "config_id"},
        "validation": {
            **pick(validation, (
                "expected_segments", "actual_segments", "segments_delta",
                "expected_recorded_ms", "actual_recorded_ms",
                "recorded_ms_delta", "matches", "baseline_checked", "mode")),
            "conservation": {
                "ok": validation["conservation_ok"],
                "checks": [pick(check, ("check", "expected", "actual",
                                        "delta", "unit", "ok"))
                           for check in rows(con, "eras_conservation_checks",
                                             order="check_index")]}},
        "primary": {
            "category": primary_row["category"],
            "weight_mode": primary_row["weight_mode"],
            "exclude_unknown": primary_row["exclude_unknown"],
            "config": {k: v for k, v in primary_config.items()
                       if k != "config_id"},
            "coverage": read_coverage(con, "primary"),
            "penalty_map": {row["start_monday"]: row["penalty"]
                            for row in rows(con, "eras_penalty_map",
                                            order="penalty_index")},
            "blocks": [], "era_count": primary_row["era_count"],
            "eras_compact": [pick(row, (
                "block_start_monday", "start_monday", "end_sunday",
                "supported_weeks", "plays", "duration_ms", "confidence"))
                for row in rows(con, "eras_primary_compact", order="compact_index")],
            "boundaries": [pick(row, (
                "start_monday", "block_start_monday", "split_gain",
                "penalty_multiple"))
                for row in rows(con, "eras_primary_boundaries",
                                order="boundary_index")]},
        "sensitivity": [],
        "limitations": [row["limitation"] for row in rows(
            con, "eras_limitations", order="limitation_position")],
    }
    extraction.pop("extraction_id")
    extraction["mode_counts"] = {row["mode"]: row["plays"] for row in rows(
        con, "eras_extraction_mode_counts", order="mode_position")}
    report["extraction"] = extraction
    for block_row in rows(con, "eras_blocks", order="block_index"):
        block_index = block_row["block_index"]
        block = pick(block_row, ("block_index", "start_monday", "end_sunday",
                                 "supported_weeks", "plays", "duration_ms",
                                 "penalty"))
        if block_row["category"] is not None:
            block.update(pick(block_row, ("category", "weight_mode",
                                          "exclude_unknown")))
        if block_row["suppressed_reason"] is not None:
            block["suppressed_reason"] = block_row["suppressed_reason"]
        segmentations = rows(con, "eras_segmentation",
                             "block_index = ?", [block_index])
        if segmentations:
            bounds = rows(con, "eras_segmentation_bounds",
                          "block_index = ?", [block_index], "bound_position")
            block["segmentation"] = {
                **pick(segmentations[0], ("total_cost", "objective", "n_eras")),
                "starts": [bound["start_index"] for bound in bounds],
                "ends": [bound["end_index"] for bound in bounds]}
        cal = one(con, "eras_calibration", "block_index = ?", [block_index])
        calibration = {
            **pick(cal, ("calibrated", "penalty", "replicates",
                         "null_false_break_rate", "target_alpha", "block_weeks")),
            "rounds": [pick(row, ("round", "penalty", "false_break_rate",
                                  "false_breaks"))
                       for row in rows(con, "eras_calibration_rounds",
                                       "block_index = ?", [block_index], '"round"')]}
        for optional in ("reason", "start_penalty", "single_split_quantile", "seed"):
            if cal[optional] is not None:
                calibration[optional] = cal[optional]
        block["calibration"] = calibration
        stabilities = rows(con, "eras_stability",
                           "block_index = ?", [block_index])
        if stabilities:
            stab = stabilities[0]
            recovery = rows(con, "eras_stability_recovery",
                            "block_index = ?", [block_index],
                            "boundary_week_index")
            stability = {
                **pick(stab, ("replicates", "era_count_mode",
                              "era_count_mode_frequency",
                              "partition_exact_frequency")),
                "original_era_boundaries": [row["boundary_week_index"] for row in rows(
                    con, "eras_stability_original_boundaries",
                    "block_index = ?", [block_index], "boundary_position")],
                "boundary_recovery_exact": {
                    str(row["boundary_week_index"]): row["recovery_exact"]
                    for row in recovery},
                "boundary_recovery_near": {
                    str(row["boundary_week_index"]): row["recovery_near"]
                    for row in recovery}}
            if stab["note"] is not None:
                stability["note"] = stab["note"]
            block["stability"] = stability
        else:
            block["stability"] = None
        comparisons, comparison_list = {}, []
        for row in rows(con, "eras_comparisons",
                        "block_index = ?", [block_index], "comparison_position"):
            comparison = read_comparison(con, block_index, row)
            comparisons[(comparison["from_era"], comparison["to_era"])] = comparison
            comparison_list.append(comparison)
        block["eras"] = [read_era(con, row, comparisons) for row in rows(
            con, "eras_ranges", "block_index = ?", [block_index], "era_index")]
        block["comparisons"] = comparison_list
        report["primary"]["blocks"].append(block)
    for sens in rows(con, "eras_sensitivity", order="sensitivity_position"):
        name = sens["name"]
        summary = {
            **pick(sens, ("category", "weight_mode", "exclude_unknown",
                          "era_count", "analyzed_blocks", "supported_weeks",
                          "suppressed_block_count",
                          "matched_primary_boundaries_exact",
                          "matched_primary_boundaries_within_1w")),
            "boundaries": [row["start_monday"] for row in rows(
                con, "eras_sensitivity_boundaries",
                "sensitivity_name = ?", [name], "boundary_position")],
            "eras": [pick(row, ("block_start_monday", "start_monday",
                                "end_sunday", "supported_weeks", "plays",
                                "duration_ms", "confidence"))
                     for row in rows(con, "eras_sensitivity_eras",
                                     "sensitivity_name = ?", [name], "era_position")]}
        report["sensitivity"].append({
            "name": name, "description": sens["description"],
            "summary": summary, "coverage": read_coverage(con, name)})
    return report
@unittest.skipIf(duckdb is None, "duckdb dependency missing")
class DuckDbErasTests(unittest.TestCase):
    def setUp(self):
        self.con = duckdb.connect()
        self.addCleanup(self.con.close)
    def test_complete_roundtrip_parity_nested_and_edge_states(self):
        self.con.execute("CREATE TABLE keep_me (id INTEGER)")
        self.con.execute("INSERT INTO keep_me VALUES (7)")
        for report in (base_report(), edge_report()):
            duckdb_eras.write_eras(self.con, report)
            self.assertEqual(read_report(self.con), report)
        tables = [row[0] for row in self.con.execute(
            "SELECT table_name FROM information_schema.tables "
            "WHERE table_schema = 'main'").fetchall()]
        self.assertTrue(all(name.startswith("eras_") or name == "keep_me"
                            for name in tables))
        types = {row[0] for row in self.con.execute(
            "SELECT DISTINCT data_type FROM information_schema.columns "
            "WHERE table_name LIKE 'eras_%'").fetchall()}
        self.assertTrue(types.isdisjoint({"JSON", "BLOB"}))
        gaps = self.con.execute(
            "SELECT * FROM eras_gaps ORDER BY gap_index").fetchall()
        self.assertEqual(gaps, [(0, 0, 1, 1, 0, dt.date(2025, 12, 8),
                                dt.date(2025, 12, 21), 14)])
        ranges = self.con.execute(
            "SELECT * FROM eras_ranges ORDER BY block_index, era_index").fetchall()
        self.assertEqual(
            [(row[0], row[1], row[3], row[4]) for row in ranges[:3]],
            [(0, 0, dt.date(2025, 1, 6), dt.date(2025, 6, 22)),
             (0, 1, dt.date(2025, 6, 23), dt.date(2025, 12, 7)),
             (1, 0, dt.date(2025, 12, 22), dt.date(2026, 1, 4))])
        self.assertEqual(
            self.con.execute("SELECT id FROM keep_me").fetchall(), [(7,)])
    def test_empty_and_repeated_writes_replace_only_era_tables(self):
        self.con.execute("CREATE TABLE keep_me (id INTEGER)")
        self.con.execute("INSERT INTO keep_me VALUES (9)")
        report = edge_report()
        duckdb_eras.write_eras(self.con, report)
        duckdb_eras.write_eras(self.con, report)
        self.assertEqual(read_report(self.con), report)
        for table, count in {
            "eras_ranges": 3, "eras_gaps": 1, "eras_anchor_artists": 2,
            "eras_blocks": 3, "eras_sensitivity": 12, "eras_limitations": 12,
        }.items():
            self.assertEqual(self.con.execute(
                f"SELECT COUNT(*) FROM {table}").fetchone()[0], count)
        empty = empty_report()
        duckdb_eras.write_eras(self.con, empty)
        self.assertEqual(read_report(self.con), empty)
        for table in ("eras_ranges", "eras_gaps", "eras_anchor_artists",
                      "eras_blocks", "eras_comparisons", "eras_drivers",
                      "eras_sensitivity", "eras_limitations"):
            self.assertEqual(self.con.execute(
                f"SELECT COUNT(*) FROM {table}").fetchone()[0], 0)
        self.assertEqual(self.con.execute(
            "SELECT COUNT(*) FROM eras_extraction_mode_counts").fetchone()[0], 1)
        self.assertEqual(
            self.con.execute("SELECT id FROM keep_me").fetchall(), [(9,)])
        duckdb_eras.write_eras(self.con, report)
        self.assertEqual(read_report(self.con), report)
    def test_caller_owns_transaction(self):
        self.con.execute("CREATE TABLE keep_me (id INTEGER)")
        self.con.execute("INSERT INTO keep_me VALUES (11)")
        self.con.execute("BEGIN TRANSACTION")
        duckdb_eras.write_eras(self.con, base_report())
        self.con.execute("ROLLBACK")
        self.assertEqual(self.con.execute(
            "SELECT COUNT(*) FROM information_schema.tables "
            "WHERE table_name LIKE 'eras_%'").fetchone()[0], 0)
        self.assertEqual(
            self.con.execute("SELECT id FROM keep_me").fetchall(), [(11,)])
        self.con.execute("BEGIN TRANSACTION")
        duckdb_eras.write_eras(self.con, base_report())
        self.con.execute("COMMIT")
        self.assertEqual(self.con.execute(
            "SELECT COUNT(*) FROM eras_ranges").fetchone()[0], 2)
if __name__ == "__main__":
    unittest.main()
