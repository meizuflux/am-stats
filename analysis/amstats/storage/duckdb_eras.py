"""Typed DuckDB tables for the complete listening-era report contract.
``write_eras(connection, report)`` accepts an open DuckDB connection and the
decoded report mapping produced by ``amstats.reports.eras``.  It replaces only
the ``eras_``-prefixed tables below, preserving report nesting, identities,
order, null/empty states and numeric precision.  The caller owns the connection
and transaction; this module performs no file IO and does not import ``duckdb``.
"""
from __future__ import annotations
from datetime import date, timedelta
from typing import Any, Mapping

from amstats.storage.duckdb_bulk import insert_rows

_SCHEMAS: dict[str, tuple[tuple[str, ...], str]] = {
    'eras_report': ('report_id INTEGER NOT NULL, schema_version BIGINT NOT NULL, module VARCHAR NOT NULL, privacy VARCHAR NOT NULL', 'report_id'),
    'eras_config': ('config_id INTEGER NOT NULL, min_week_plays BIGINT NOT NULL, min_week_duration_ms BIGINT NOT NULL, max_gap_weeks BIGINT NOT NULL, min_era_weeks BIGINT NOT NULL, null_replicates BIGINT NOT NULL, null_block_weeks BIGINT NOT NULL, null_alpha DOUBLE NOT NULL, null_scale_step DOUBLE NOT NULL, null_max_rounds BIGINT NOT NULL, stability_replicates BIGINT NOT NULL, stability_block_weeks BIGINT NOT NULL, driver_replicates BIGINT NOT NULL, driver_block_weeks BIGINT NOT NULL, era_metric_replicates BIGINT NOT NULL, era_metric_block_weeks BIGINT NOT NULL, sensitivity_null_replicates BIGINT NOT NULL, sensitivity_stability_replicates BIGINT NOT NULL, min_driver_plays BIGINT NOT NULL, min_driver_share_delta DOUBLE NOT NULL, top_drivers BIGINT NOT NULL, top_tracks BIGINT NOT NULL, confidence_high_weeks BIGINT NOT NULL, confidence_high_hours DOUBLE NOT NULL, confidence_high_stability DOUBLE NOT NULL, confidence_high_hellinger DOUBLE NOT NULL, seed BIGINT NOT NULL', 'config_id'),
    'eras_validation': ('validation_id INTEGER NOT NULL, expected_segments BIGINT, actual_segments BIGINT NOT NULL, segments_delta BIGINT, expected_recorded_ms BIGINT, actual_recorded_ms BIGINT NOT NULL, recorded_ms_delta BIGINT, matches BOOLEAN NOT NULL, baseline_checked BOOLEAN NOT NULL, mode VARCHAR NOT NULL, conservation_ok BOOLEAN NOT NULL', 'validation_id'),
    'eras_conservation_checks': ('check_index INTEGER NOT NULL, "check" VARCHAR NOT NULL, expected BIGINT NOT NULL, actual BIGINT NOT NULL, delta BIGINT NOT NULL, unit VARCHAR NOT NULL, ok BOOLEAN NOT NULL', 'check_index'),
    'eras_extraction': ('extraction_id INTEGER NOT NULL, input_segments BIGINT NOT NULL, input_recorded_ms BIGINT NOT NULL, reconstructed_plays BIGINT NOT NULL, reconstructed_segments BIGINT NOT NULL, reconstructed_recorded_ms BIGINT NOT NULL, eligible_plays BIGINT NOT NULL, eligible_recorded_ms BIGINT NOT NULL, over_24h_plays BIGINT NOT NULL, over_24h_segments BIGINT NOT NULL, over_24h_ms BIGINT NOT NULL, mixed_artist_plays BIGINT NOT NULL, mixed_genre_plays BIGINT NOT NULL, mixed_track_plays BIGINT NOT NULL, mixed_mode_plays BIGINT NOT NULL, crossfade_plays BIGINT NOT NULL, crossfade_ms BIGINT NOT NULL, unknown_artist_plays BIGINT NOT NULL, unknown_artist_ms BIGINT NOT NULL, unknown_genre_plays BIGINT NOT NULL, unknown_genre_ms BIGINT NOT NULL, mode_consistent_plays BIGINT NOT NULL, distinct_weeks BIGINT NOT NULL, distinct_artists_known BIGINT NOT NULL, distinct_genres_known BIGINT NOT NULL', 'extraction_id'),
    'eras_extraction_mode_counts': ('mode_position INTEGER NOT NULL, mode VARCHAR NOT NULL, plays BIGINT NOT NULL', 'mode_position'),
    'eras_primary': ('primary_id INTEGER NOT NULL, category VARCHAR NOT NULL, weight_mode VARCHAR NOT NULL, exclude_unknown BOOLEAN NOT NULL, era_count BIGINT NOT NULL', 'primary_id'),
    'eras_primary_config': ('config_id INTEGER NOT NULL, min_week_plays BIGINT NOT NULL, min_week_duration_ms BIGINT NOT NULL, min_era_weeks BIGINT NOT NULL, max_gap_weeks BIGINT NOT NULL', 'config_id'),
    'eras_coverage': ('scope VARCHAR NOT NULL, observed_weeks BIGINT NOT NULL, supported_weeks BIGINT NOT NULL, unsupported_weeks BIGINT NOT NULL, analyzed_blocks BIGINT NOT NULL, unsupported_plays BIGINT NOT NULL, unsupported_duration_ms BIGINT NOT NULL', 'scope'),
    'eras_suppressed_blocks': ('scope VARCHAR NOT NULL, suppressed_index INTEGER NOT NULL, start_monday DATE NOT NULL, end_sunday DATE NOT NULL, supported_weeks BIGINT NOT NULL, plays BIGINT NOT NULL, duration_ms BIGINT NOT NULL, reason VARCHAR NOT NULL', 'scope, suppressed_index'),
    'eras_penalty_map': ('penalty_index INTEGER NOT NULL, start_monday DATE NOT NULL, penalty DOUBLE NOT NULL', 'penalty_index'),
    'eras_primary_boundaries': ('boundary_index INTEGER NOT NULL, start_monday DATE NOT NULL, block_start_monday DATE NOT NULL, split_gain DOUBLE NOT NULL, penalty_multiple DOUBLE', 'boundary_index'),
    'eras_primary_compact': ('compact_index INTEGER NOT NULL, block_start_monday DATE NOT NULL, start_monday DATE NOT NULL, end_sunday DATE NOT NULL, supported_weeks BIGINT NOT NULL, plays BIGINT NOT NULL, duration_ms BIGINT NOT NULL, confidence VARCHAR', 'compact_index'),
    'eras_blocks': ('block_index INTEGER NOT NULL, start_monday DATE NOT NULL, end_sunday DATE NOT NULL, supported_weeks BIGINT NOT NULL, plays BIGINT NOT NULL, duration_ms BIGINT NOT NULL, penalty DOUBLE NOT NULL, category VARCHAR, weight_mode VARCHAR, exclude_unknown BOOLEAN, suppressed_reason VARCHAR', 'block_index'),
    'eras_segmentation': ('block_index INTEGER NOT NULL, total_cost DOUBLE NOT NULL, objective DOUBLE NOT NULL, n_eras BIGINT NOT NULL', 'block_index'),
    'eras_segmentation_bounds': ('block_index INTEGER NOT NULL, bound_position INTEGER NOT NULL, start_index BIGINT NOT NULL, end_index BIGINT NOT NULL', 'block_index, bound_position'),
    'eras_calibration': ('block_index INTEGER NOT NULL, calibrated BOOLEAN NOT NULL, penalty DOUBLE NOT NULL, reason VARCHAR, start_penalty DOUBLE, single_split_quantile DOUBLE, replicates BIGINT NOT NULL, null_false_break_rate DOUBLE, target_alpha DOUBLE NOT NULL, block_weeks BIGINT NOT NULL, seed BIGINT', 'block_index'),
    'eras_calibration_rounds': ('block_index INTEGER NOT NULL, "round" BIGINT NOT NULL, penalty DOUBLE NOT NULL, false_break_rate DOUBLE NOT NULL, false_breaks BIGINT NOT NULL', 'block_index, "round"'),
    'eras_stability': ('block_index INTEGER NOT NULL, replicates BIGINT NOT NULL, era_count_mode BIGINT NOT NULL, era_count_mode_frequency DOUBLE NOT NULL, partition_exact_frequency DOUBLE NOT NULL, note VARCHAR', 'block_index'),
    'eras_stability_original_boundaries': ('block_index INTEGER NOT NULL, boundary_position INTEGER NOT NULL, boundary_week_index BIGINT NOT NULL', 'block_index, boundary_position'),
    'eras_stability_recovery': ('block_index INTEGER NOT NULL, boundary_week_index BIGINT NOT NULL, recovery_exact DOUBLE, recovery_near DOUBLE', 'block_index, boundary_week_index'),
    'eras_ranges': ('block_index INTEGER NOT NULL, era_index INTEGER NOT NULL, block_start_monday DATE NOT NULL, start_monday DATE NOT NULL, end_sunday DATE NOT NULL, supported_weeks INTEGER NOT NULL, plays BIGINT NOT NULL, duration_ms BIGINT NOT NULL, duration_hours DOUBLE NOT NULL, exposure_unit VARCHAR NOT NULL, confidence VARCHAR NOT NULL, support_ok BOOLEAN NOT NULL, stability_ok BOOLEAN NOT NULL, separation_ok BOOLEAN NOT NULL', 'block_index, era_index'),
    'eras_gaps': ('gap_index INTEGER NOT NULL, from_block_index INTEGER NOT NULL, from_era_index INTEGER NOT NULL, to_block_index INTEGER NOT NULL, to_era_index INTEGER NOT NULL, gap_start_date DATE NOT NULL, gap_end_date DATE NOT NULL, gap_days INTEGER NOT NULL', 'gap_index'),
    'eras_anchor_artists': ('block_index INTEGER NOT NULL, era_index INTEGER NOT NULL, anchor_rank INTEGER NOT NULL, top_known_artist VARCHAR NOT NULL, top_known_artist_share DOUBLE NOT NULL', 'block_index, era_index, anchor_rank'),
    'eras_artist_concentrations': ('block_index INTEGER NOT NULL, era_index INTEGER NOT NULL, unknown_share DOUBLE, hhi_known DOUBLE, effective_known DOUBLE, top1_known_share DOUBLE, top5_known_share DOUBLE, top_known_artist VARCHAR, top_known_artist_share DOUBLE', 'block_index, era_index'),
    'eras_genre_concentrations': ('block_index INTEGER NOT NULL, era_index INTEGER NOT NULL, unknown_share DOUBLE, hhi_known DOUBLE, effective_known DOUBLE, top1_known_share DOUBLE, top5_known_share DOUBLE, top_known_genre VARCHAR, top_known_genre_share DOUBLE', 'block_index, era_index'),
    'eras_representative_tracks': ('block_index INTEGER NOT NULL, era_index INTEGER NOT NULL, track_position INTEGER NOT NULL, track_ref VARCHAR NOT NULL, linked_artist VARCHAR NOT NULL, plays BIGINT NOT NULL, duration_ms BIGINT NOT NULL, share_of_total DOUBLE NOT NULL', 'block_index, era_index, track_position'),
    'eras_uncertainty': ('block_index INTEGER NOT NULL, era_index INTEGER NOT NULL, replicates BIGINT NOT NULL, block_weeks BIGINT NOT NULL', 'block_index, era_index'),
    'eras_uncertainty_metrics': ('block_index INTEGER NOT NULL, era_index INTEGER NOT NULL, metric_position INTEGER NOT NULL, metric_name VARCHAR NOT NULL, low DOUBLE NOT NULL, high DOUBLE NOT NULL', 'block_index, era_index, metric_name'),
    'eras_confidence_reasons': ('block_index INTEGER NOT NULL, era_index INTEGER NOT NULL, reason_position INTEGER NOT NULL, reason VARCHAR NOT NULL', 'block_index, era_index, reason_position'),
    'eras_evidence': ('block_index INTEGER NOT NULL, era_index INTEGER NOT NULL, note VARCHAR, hellinger_artist_vs_prior DOUBLE, hellinger_genre_vs_prior DOUBLE', 'block_index, era_index'),
    'eras_evidence_boundaries': ('block_index INTEGER NOT NULL, era_index INTEGER NOT NULL, week_index BIGINT NOT NULL, start_monday DATE NOT NULL, split_gain DOUBLE NOT NULL, penalty_multiple DOUBLE, combined_cost DOUBLE NOT NULL, parts_cost DOUBLE NOT NULL, recovery_exact DOUBLE, recovery_near DOUBLE', 'block_index, era_index'),
    'eras_era_driver_links': ('block_index INTEGER NOT NULL, era_index INTEGER NOT NULL, from_era BIGINT NOT NULL, to_era BIGINT NOT NULL', 'block_index, era_index'),
    'eras_comparisons': ('block_index INTEGER NOT NULL, comparison_position INTEGER NOT NULL, from_era BIGINT NOT NULL, to_era BIGINT NOT NULL, hellinger_artist DOUBLE, hellinger_genre DOUBLE', 'block_index, from_era, to_era'),
    'eras_comparison_boundaries': ('block_index INTEGER NOT NULL, from_era BIGINT NOT NULL, to_era BIGINT NOT NULL, week_index BIGINT NOT NULL, start_monday DATE NOT NULL, split_gain DOUBLE NOT NULL, penalty_multiple DOUBLE, combined_cost DOUBLE NOT NULL, parts_cost DOUBLE NOT NULL, recovery_exact DOUBLE, recovery_near DOUBLE', 'block_index, from_era, to_era'),
    'eras_driver_sets': ('block_index INTEGER NOT NULL, from_era BIGINT NOT NULL, to_era BIGINT NOT NULL, category VARCHAR NOT NULL, candidates_tested BIGINT NOT NULL, significant_q_0_1 BIGINT NOT NULL, min_plays BIGINT NOT NULL, min_abs_delta_pp DOUBLE NOT NULL, unknown_share_prev DOUBLE NOT NULL, unknown_share_cur DOUBLE NOT NULL, unknown_share_delta_pp DOUBLE', 'block_index, from_era, to_era, category'),
    'eras_drivers': ('block_index INTEGER NOT NULL, from_era BIGINT NOT NULL, to_era BIGINT NOT NULL, category VARCHAR NOT NULL, direction VARCHAR NOT NULL, driver_position INTEGER NOT NULL, name VARCHAR NOT NULL, prev_share DOUBLE NOT NULL, cur_share DOUBLE NOT NULL, delta DOUBLE NOT NULL, delta_pp DOUBLE, ci_low_pp DOUBLE, ci_high_pp DOUBLE, p_value DOUBLE NOT NULL, q_value DOUBLE NOT NULL, prev_plays BIGINT NOT NULL, cur_plays BIGINT NOT NULL, chronological_sign_consistent BOOLEAN NOT NULL', 'block_index, from_era, to_era, category, direction, driver_position'),
    'eras_driver_tracks': ('block_index INTEGER NOT NULL, from_era BIGINT NOT NULL, to_era BIGINT NOT NULL, category VARCHAR NOT NULL, direction VARCHAR NOT NULL, driver_position INTEGER NOT NULL, track_position INTEGER NOT NULL, track_ref VARCHAR NOT NULL, side VARCHAR NOT NULL, plays BIGINT NOT NULL, duration_ms BIGINT NOT NULL, share_of_total DOUBLE NOT NULL', 'block_index, from_era, to_era, category, direction, driver_position, track_position'),
    'eras_sensitivity': ('sensitivity_position INTEGER NOT NULL, name VARCHAR NOT NULL, description VARCHAR NOT NULL, category VARCHAR NOT NULL, weight_mode VARCHAR NOT NULL, exclude_unknown BOOLEAN NOT NULL, era_count BIGINT NOT NULL, analyzed_blocks BIGINT NOT NULL, supported_weeks BIGINT NOT NULL, suppressed_block_count BIGINT NOT NULL, matched_primary_boundaries_exact BIGINT, matched_primary_boundaries_within_1w BIGINT', 'name'),
    'eras_sensitivity_boundaries': ('sensitivity_name VARCHAR NOT NULL, boundary_position INTEGER NOT NULL, start_monday DATE NOT NULL', 'sensitivity_name, boundary_position'),
    'eras_sensitivity_eras': ('sensitivity_name VARCHAR NOT NULL, era_position INTEGER NOT NULL, block_start_monday DATE NOT NULL, start_monday DATE NOT NULL, end_sunday DATE NOT NULL, supported_weeks BIGINT NOT NULL, plays BIGINT NOT NULL, duration_ms BIGINT NOT NULL, confidence VARCHAR', 'sensitivity_name, era_position'),
    'eras_limitations': ('limitation_position INTEGER NOT NULL, limitation VARCHAR NOT NULL', 'limitation_position'),
}
_TABLE_ORDER = tuple(_SCHEMAS)
_COLUMNS = {
    name: tuple(part.strip() for part in columns.split(","))
    for name, (columns, _) in _SCHEMAS.items()
}
_DDL = {
    name: (
        f"CREATE OR REPLACE TABLE {name} (\n"
        + ",\n".join(f"    {column}" for column in _COLUMNS[name])
        + f",\n    PRIMARY KEY ({_SCHEMAS[name][1]})\n)"
    )
    for name in _TABLE_ORDER
}
_INSERT = {
    name: f"INSERT INTO {name} VALUES ({', '.join('?' for _ in _COLUMNS[name])})"
    for name in _TABLE_ORDER
}
_COL_NAMES = {
    name: tuple(column.split()[0].strip('"') for column in columns)
    for name, columns in _COLUMNS.items()
}
def _d(value: Any) -> date:
    return date.fromisoformat(value)
def _f(value: Any) -> float | None:
    return None if value is None else float(value)
def _i(value: Any) -> int | None:
    return None if value is None else int(value)
def _b(value: Any) -> bool | None:
    return None if value is None else bool(value)
def _fields(table: str, source: Mapping[str, Any], **overrides: Any) -> tuple[Any, ...]:
    return tuple(overrides[n] if n in overrides else source[n] for n in _COL_NAMES[table])
def _boundary(boundary: Mapping[str, Any]) -> tuple[Any, ...]:
    return (int(boundary["week_index"]), _d(boundary["start_monday"]),
            float(boundary["split_gain"]), _f(boundary["penalty_multiple"]),
            float(boundary["combined_cost"]), float(boundary["parts_cost"]),
            _f(boundary["recovery_exact"]), _f(boundary["recovery_near"]))
def _coverage(rows: dict[str, list[tuple[Any, ...]]], scope: str,
              coverage: Mapping[str, Any]) -> None:
    rows["eras_coverage"].append((scope, int(coverage["observed_weeks"]),
        int(coverage["supported_weeks"]), int(coverage["unsupported_weeks"]),
        int(coverage["analyzed_blocks"]), int(coverage["unsupported_plays"]),
        int(coverage["unsupported_duration_ms"])))
    for index, block in enumerate(coverage["suppressed_blocks"]):
        rows["eras_suppressed_blocks"].append((scope, index,
            _d(block["start_monday"]), _d(block["end_sunday"]),
            int(block["supported_weeks"]), int(block["plays"]),
            int(block["duration_ms"]), block["reason"]))
def _extract(report: Mapping[str, Any]) -> dict[str, list[tuple[Any, ...]]]:
    rows: dict[str, list[tuple[Any, ...]]] = {name: [] for name in _TABLE_ORDER}
    rows["eras_report"].append((
        1, int(report["schema_version"]), report["module"], report["privacy"],
    ))
    rows["eras_config"].append(_fields("eras_config", report["config"], config_id=1))
    validation = report["validation"]
    conservation = validation["conservation"]
    rows["eras_validation"].append(_fields(
        "eras_validation", validation, validation_id=1,
        conservation_ok=bool(conservation["ok"]),
    ))
    for index, check in enumerate(conservation["checks"]):
        rows["eras_conservation_checks"].append(
            _fields("eras_conservation_checks", check, check_index=index)
        )
    extraction = report["extraction"]
    rows["eras_extraction"].append(
        _fields("eras_extraction", extraction, extraction_id=1)
    )
    for index, (mode, plays) in enumerate(extraction["mode_counts"].items()):
        rows["eras_extraction_mode_counts"].append((index, mode, int(plays)))
    primary = report["primary"]
    rows["eras_primary"].append(_fields("eras_primary", primary, primary_id=1))
    rows["eras_primary_config"].append(
        _fields("eras_primary_config", primary["config"], config_id=1)
    )
    _coverage(rows, "primary", primary["coverage"])
    for index, (start, penalty) in enumerate(primary["penalty_map"].items()):
        rows["eras_penalty_map"].append((index, _d(start), float(penalty)))
    for index, boundary in enumerate(primary["boundaries"]):
        rows["eras_primary_boundaries"].append((
            index, _d(boundary["start_monday"]),
            _d(boundary["block_start_monday"]),
            float(boundary["split_gain"]), _f(boundary["penalty_multiple"]),
        ))
    for index, era in enumerate(primary["eras_compact"]):
        rows["eras_primary_compact"].append((
            index, _d(era["block_start_monday"]), _d(era["start_monday"]),
            _d(era["end_sunday"]), int(era["supported_weeks"]),
            int(era["plays"]), int(era["duration_ms"]), era.get("confidence"),
        ))
    for block in primary["blocks"]:
        _extract_block(rows, block)
    for position, sensitivity in enumerate(report["sensitivity"]):
        name = sensitivity["name"]
        summary = sensitivity["summary"]
        rows["eras_sensitivity"].append(_fields(
            "eras_sensitivity", summary, sensitivity_position=position,
            name=name, description=sensitivity["description"],
        ))
        for index, boundary in enumerate(summary["boundaries"]):
            rows["eras_sensitivity_boundaries"].append((name, index, _d(boundary)))
        for index, era in enumerate(summary["eras"]):
            rows["eras_sensitivity_eras"].append((
                name, index, _d(era["block_start_monday"]),
                _d(era["start_monday"]), _d(era["end_sunday"]),
                int(era["supported_weeks"]), int(era["plays"]),
                int(era["duration_ms"]), era.get("confidence"),
            ))
        _coverage(rows, name, sensitivity["coverage"])
    for index, limitation in enumerate(report["limitations"]):
        rows["eras_limitations"].append((index, limitation))
    rows["eras_ranges"].sort(key=lambda row: (row[0], row[1]))
    rows["eras_anchor_artists"].sort(key=lambda row: (row[0], row[1], row[2]))
    rows["eras_gaps"] = _extract_gaps(rows["eras_ranges"])
    return rows
def _extract_block(
    rows: dict[str, list[tuple[Any, ...]]], block: Mapping[str, Any]
) -> None:
    block_index = int(block["block_index"])
    block_start = _d(block["start_monday"])
    rows["eras_blocks"].append((
        block_index, block_start, _d(block["end_sunday"]),
        int(block["supported_weeks"]), int(block["plays"]),
        int(block["duration_ms"]), float(block["penalty"]),
        block.get("category"), block.get("weight_mode"),
        _b(block.get("exclude_unknown")), block.get("suppressed_reason"),
    ))
    seg = block.get("segmentation")
    if seg is not None:
        rows["eras_segmentation"].append((
            block_index, float(seg["total_cost"]), float(seg["objective"]),
            int(seg["n_eras"]),
        ))
        for pos, (start, end) in enumerate(zip(seg["starts"], seg["ends"])):
            rows["eras_segmentation_bounds"].append((
                block_index, pos, int(start), int(end),
            ))
    cal = block["calibration"]
    rows["eras_calibration"].append((
        block_index, bool(cal["calibrated"]), float(cal["penalty"]),
        cal.get("reason"), _f(cal.get("start_penalty")),
        _f(cal.get("single_split_quantile")), int(cal["replicates"]),
        _f(cal.get("null_false_break_rate")), float(cal["target_alpha"]),
        int(cal["block_weeks"]), _i(cal.get("seed")),
    ))
    for rnd in cal["rounds"]:
        rows["eras_calibration_rounds"].append((
            block_index, int(rnd["round"]), float(rnd["penalty"]),
            float(rnd["false_break_rate"]), int(rnd["false_breaks"]),
        ))
    stab = block.get("stability")
    if stab is not None:
        rows["eras_stability"].append((
            block_index, int(stab["replicates"]), int(stab["era_count_mode"]),
            float(stab["era_count_mode_frequency"]),
            float(stab["partition_exact_frequency"]), stab.get("note"),
        ))
        for pos, boundary in enumerate(stab["original_era_boundaries"]):
            rows["eras_stability_original_boundaries"].append((
                block_index, pos, int(boundary),
            ))
        exact = stab["boundary_recovery_exact"]
        near = stab["boundary_recovery_near"]
        for boundary in sorted({int(k) for k in exact} | {int(k) for k in near}):
            rows["eras_stability_recovery"].append((
                block_index, boundary, _f(exact.get(str(boundary))),
                _f(near.get(str(boundary))),
            ))
    for era in block["eras"]:
        _extract_era(rows, block_index, block_start, era)
    for pos, comparison in enumerate(block["comparisons"]):
        _extract_comparison(rows, block_index, pos, comparison)
def _extract_era(
    rows: dict[str, list[tuple[Any, ...]]], block_index: int,
    block_start: date, era: Mapping[str, Any],
) -> None:
    era_index = int(era["era_index"])
    start, end = _d(era["start_monday"]), _d(era["end_sunday"])
    if end < start:
        raise ValueError("era end precedes start")
    rows["eras_ranges"].append((
        block_index, era_index, block_start, start, end,
        int(era["supported_weeks"]), int(era["plays"]),
        int(era["duration_ms"]), float(era["duration_hours"]),
        era["exposure_unit"], era["confidence"], bool(era["support_ok"]),
        bool(era["stability_ok"]), bool(era["separation_ok"]),
    ))
    artist = era["artist_concentration"]
    rows["eras_artist_concentrations"].append((
        block_index, era_index, _f(artist["unknown_share"]),
        _f(artist["hhi_known"]), _f(artist["effective_known"]),
        _f(artist["top1_known_share"]), _f(artist["top5_known_share"]),
        artist["top_known_artist"], _f(artist["top_known_artist_share"]),
    ))
    if artist["top_known_artist"] is not None:
        if artist["top_known_artist_share"] is None:
            raise ValueError("anchor artist is missing its share")
        rows["eras_anchor_artists"].append((
            block_index, era_index, 1, artist["top_known_artist"],
            float(artist["top_known_artist_share"]),
        ))
    genre = era["genre_concentration"]
    rows["eras_genre_concentrations"].append((
        block_index, era_index, _f(genre["unknown_share"]),
        _f(genre["hhi_known"]), _f(genre["effective_known"]),
        _f(genre["top1_known_share"]), _f(genre["top5_known_share"]),
        genre["top_known_genre"], _f(genre["top_known_genre_share"]),
    ))
    for pos, track in enumerate(era["representative_tracks"]):
        rows["eras_representative_tracks"].append((
            block_index, era_index, pos, track["track_ref"],
            track["linked_artist"], int(track["plays"]),
            int(track["duration_ms"]), float(track["share_of_total"]),
        ))
    unc = era["uncertainty"]
    rows["eras_uncertainty"].append((
        block_index, era_index, int(unc["replicates"]), int(unc["block_weeks"]),
    ))
    for pos, (metric, interval) in enumerate(unc["metrics"].items()):
        rows["eras_uncertainty_metrics"].append((
            block_index, era_index, pos, metric,
            float(interval["low"]), float(interval["high"]),
        ))
    for pos, reason in enumerate(era["confidence_reasons"]):
        rows["eras_confidence_reasons"].append((
            block_index, era_index, pos, reason,
        ))
    evidence = era["evidence"]
    rows["eras_evidence"].append((
        block_index, era_index, evidence.get("note"),
        _f(evidence.get("hellinger_artist_vs_prior")),
        _f(evidence.get("hellinger_genre_vs_prior")),
    ))
    if evidence.get("prior_boundary") is not None:
        rows["eras_evidence_boundaries"].append((
            block_index, era_index, *_boundary(evidence["prior_boundary"]),
        ))
    drivers_prior = era.get("drivers_vs_prior")
    if drivers_prior is not None:
        rows["eras_era_driver_links"].append((
            block_index, era_index, int(drivers_prior["from_era"]),
            int(drivers_prior["to_era"]),
        ))
def _extract_comparison(
    rows: dict[str, list[tuple[Any, ...]]], block_index: int,
    position: int, comparison: Mapping[str, Any],
) -> None:
    from_era, to_era = int(comparison["from_era"]), int(comparison["to_era"])
    rows["eras_comparisons"].append((
        block_index, position, from_era, to_era,
        _f(comparison["hellinger_artist"]), _f(comparison["hellinger_genre"]),
    ))
    if comparison.get("boundary") is not None:
        rows["eras_comparison_boundaries"].append((
            block_index, from_era, to_era, *_boundary(comparison["boundary"]),
        ))
    for category in ("artist", "genre"):
        drivers = comparison.get(f"{category}_drivers")
        if drivers is None:
            continue
        rows["eras_driver_sets"].append((
            block_index, from_era, to_era, category,
            int(drivers["candidates_tested"]),
            int(drivers["significant_q_0_1"]), int(drivers["min_plays"]),
            float(drivers["min_abs_delta_pp"]),
            float(drivers["unknown_share_prev"]),
            float(drivers["unknown_share_cur"]),
            _f(drivers["unknown_share_delta_pp"]),
        ))
        for direction in ("rising", "falling"):
            for dpos, driver in enumerate(drivers[direction]):
                rows["eras_drivers"].append((
                    block_index, from_era, to_era, category, direction,
                    dpos, driver["name"], float(driver["prev_share"]),
                    float(driver["cur_share"]), float(driver["delta"]),
                    _f(driver["delta_pp"]), _f(driver["ci_low_pp"]),
                    _f(driver["ci_high_pp"]), float(driver["p_value"]),
                    float(driver["q_value"]), int(driver["prev_plays"]),
                    int(driver["cur_plays"]),
                    bool(driver["chronological_sign_consistent"]),
                ))
                tracks = driver.get("representative_tracks", [])
                for tpos, track in enumerate(tracks):
                    rows["eras_driver_tracks"].append((
                        block_index, from_era, to_era, category, direction,
                        dpos, tpos, track["track_ref"], track["side"],
                        int(track["plays"]), int(track["duration_ms"]),
                        float(track["share_of_total"]),
                    ))
def _extract_gaps(ranges: list[tuple[Any, ...]]) -> list[tuple[Any, ...]]:
    ordered = sorted(ranges, key=lambda row: (row[3], row[0], row[1]))
    gaps: list[tuple[Any, ...]] = []
    for previous, current in zip(ordered, ordered[1:]):
        previous_end = previous[4]
        current_start = current[3]
        if current_start <= previous_end:
            raise ValueError("overlapping listening eras")
        if current_start > previous_end + timedelta(days=1):
            gap_start = previous_end + timedelta(days=1)
            gap_end = current_start - timedelta(days=1)
            gaps.append((
                len(gaps),
                previous[0],
                previous[1],
                current[0],
                current[1],
                gap_start,
                gap_end,
                (gap_end - gap_start).days + 1,
            ))
    return gaps
def write_eras(connection: Any, report: Mapping[str, Any]) -> None:
    """Replace the complete era tables on ``connection`` from a report mapping."""
    rows = _extract(report)
    for table in _TABLE_ORDER:
        connection.execute(_DDL[table])
    for table in _TABLE_ORDER:
        data = rows[table]
        if data:
            insert_rows(connection, table, data)
