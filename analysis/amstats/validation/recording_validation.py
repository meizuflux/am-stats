#!/usr/bin/env python3
"""Independent, offline validation for recording identity resolution.

The validation harness is deliberately separate from the resolver and source
modules.  It reads a synthetic fixture, sanitizes every query and candidate
set so that labels and fixture-only identifiers cannot leak into resolution,
calls ``recording_identity.Resolver(candidates).resolve(query)``, checks the
shared response contract, and reports aggregate counts only.

This measures behavior on constructed cases.  It is not an estimate of
real-catalog accuracy, and it never reads a production snapshot or calls a
live service.
"""

from __future__ import annotations

import argparse
import copy
import importlib
import json
import re
import sys
from collections import Counter, defaultdict
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path
from typing import Any

FIXTURE_FORMAT = "recording-validation-v1"

CANDIDATE_FIELDS = (
    "title",
    "artist",
    "album",
    "genre",
    "duration_ms",
    "isrc",
    "catalog_id",
    "source",
)
QUERY_FIELDS = CANDIDATE_FIELDS + ("item_type",)
RESPONSE_FIELDS = ("status", "artist", "genre", "recording_key", "reason", "evidence")
STATUSES = ("confirmed", "probable", "ambiguous", "unresolved")
RESOLVED_STATUSES = frozenset(("confirmed", "probable"))
ABSTAIN_STATUSES = frozenset(("ambiguous", "unresolved"))

MAX_CASES = 500
MAX_CANDIDATES = 2000
MAX_INPUT_BYTES = 2_000_000

_ISRC_RE = re.compile(r"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$")


class ValidationError(ValueError):
    """Raised for an invalid fixture or validation configuration."""


# ---------------------------------------------------------------------------
# Interface helpers


def normalize_isrc(value: Any) -> str | None:
    """Return normalized ISRC (12 uppercase alphanumerics) when valid."""
    if not isinstance(value, str):
        return None
    cleaned = re.sub(r"[^A-Za-z0-9]", "", value).upper()
    if len(cleaned) == 12 and _ISRC_RE.fullmatch(cleaned):
        return cleaned
    return None


def is_valid_isrc(value: Any) -> bool:
    return normalize_isrc(value) is not None


def isrcs_in_key(value: Any) -> frozenset[str]:
    """Extract valid ISRCs embedded in a recording key without requiring format."""
    if not isinstance(value, str):
        return frozenset()
    cleaned = re.sub(r"[^A-Za-z0-9]", "", value).upper()
    found = set()
    for start in range(0, max(0, len(cleaned) - 11)):
        candidate = cleaned[start : start + 12]
        if _ISRC_RE.fullmatch(candidate):
            found.add(candidate)
    return frozenset(found)


def keys_equivalent(left: Any, right: Any) -> bool:
    """Compare recording keys by equality or a shared embedded valid ISRC."""
    if not isinstance(left, str) or not isinstance(right, str):
        return False
    if left == right:
        return True
    left_isrcs = isrcs_in_key(left)
    right_isrcs = isrcs_in_key(right)
    return bool(left_isrcs and right_isrcs and left_isrcs & right_isrcs)


def corroborated_isrcs(query: Mapping[str, Any], candidates: Sequence[Mapping[str, Any]]) -> frozenset[str]:
    query_isrc = normalize_isrc(query.get("isrc"))
    if query_isrc is None:
        return frozenset()
    candidate_isrcs = {
        normalized
        for candidate in candidates
        if (normalized := normalize_isrc(candidate.get("isrc"))) is not None
    }
    return frozenset((query_isrc,)) & candidate_isrcs


def _validate_field_type(field: str, value: Any, context: str) -> None:
    if value is None:
        return
    if field == "duration_ms":
        if isinstance(value, bool) or not isinstance(value, int) or value < 0:
            raise ValidationError(f"{context}: duration_ms must be a non-negative integer or null")
        return
    if field == "item_type":
        if not isinstance(value, str):
            raise ValidationError(f"{context}: item_type must be a string or null")
        return
    if not isinstance(value, str):
        raise ValidationError(f"{context}: {field} must be a string or null")


def _validate_mask_fields(fields: Any, allowed: Sequence[str], context: str) -> tuple[str, ...]:
    if fields is None:
        return ()
    if not isinstance(fields, list) or not all(isinstance(field, str) for field in fields):
        raise ValidationError(f"{context}: mask fields must be a list of strings")
    ordered: list[str] = []
    for field in fields:
        if field not in allowed:
            raise ValidationError(f"{context}: unsupported mask field")
        if field not in ordered:
            ordered.append(field)
    return tuple(ordered)


def sanitize_candidate(
    candidate: Mapping[str, Any],
    *,
    index: int = 0,
    mask_fields: Sequence[str] = (),
) -> dict[str, Any]:
    """Whitelist shared candidate keys, drop leakage keys, and apply masks.

    Any fixture-only labels, truth values, ids, or recording keys are removed
    because only the shared interface fields are copied.
    """
    if not isinstance(candidate, Mapping):
        raise ValidationError(f"candidate {index}: must be an object")
    context = f"candidate {index}"
    sanitized: dict[str, Any] = {}
    for field in CANDIDATE_FIELDS:
        value = candidate.get(field)
        _validate_field_type(field, value, context)
        sanitized[field] = value
    for field in mask_fields:
        if field not in CANDIDATE_FIELDS:
            raise ValidationError("candidate mask contains unsupported field")
        sanitized[field] = None
    return sanitized


def sanitize_query(
    query: Mapping[str, Any],
    *,
    mask_fields: Sequence[str] = (),
) -> dict[str, Any]:
    """Whitelist shared query keys, drop leakage keys, and apply masks."""
    if not isinstance(query, Mapping):
        raise ValidationError("case query must be an object")
    sanitized: dict[str, Any] = {}
    for field in QUERY_FIELDS:
        value = query.get(field)
        _validate_field_type(field, value, "query")
        sanitized[field] = value
    for field in mask_fields:
        if field not in QUERY_FIELDS:
            raise ValidationError("query mask contains unsupported field")
        sanitized[field] = None
    return sanitized


# ---------------------------------------------------------------------------
# Response contract and scoring


def validate_response(
    response: Any,
    query: Mapping[str, Any],
    candidates: Sequence[Mapping[str, Any]],
) -> tuple[dict[str, Any], list[str]]:
    """Validate a resolver response against the shared contract."""
    violations: list[str] = []
    if not isinstance(response, Mapping):
        return (
            {
                "status": None,
                "artist": None,
                "genre": None,
                "recording_key": None,
                "reason": None,
                "evidence": None,
            },
            ["response_not_mapping"],
        )

    missing = [field for field in RESPONSE_FIELDS if field not in response]
    if missing:
        violations.append("missing_response_fields")

    status = response.get("status")
    if status not in STATUSES:
        violations.append("invalid_status")

    for field in ("artist", "genre", "recording_key"):
        value = response.get(field)
        if value is not None and not isinstance(value, str):
            violations.append(f"invalid_{field}_type")

    reason = response.get("reason")
    if not isinstance(reason, str) or not reason.strip():
        violations.append("invalid_reason")

    evidence = response.get("evidence")
    if not isinstance(evidence, list) or not all(isinstance(item, str) for item in evidence):
        violations.append("invalid_evidence")

    for field in ("artist", "genre"):
        known = query.get(field)
        if isinstance(known, str) and known.strip():
            returned = response.get(field)
            if returned != known:
                violations.append(f"known_{field}_overridden")

    key = response.get("recording_key")
    if isinstance(key, str) and not key.strip():
        violations.append("invalid_recording_key")
    if status != "confirmed" and key is not None:
        violations.append("recording_key_not_confirmed")
    if status == "confirmed":
        if not isinstance(key, str) or not key.strip():
            violations.append("confirmed_key_missing")
        else:
            key_isrcs = isrcs_in_key(key)
            corroborated = corroborated_isrcs(query, candidates)
            if not key_isrcs or not (key_isrcs & corroborated):
                violations.append("confirmed_key_not_corroborated")

    normalized = {
        "status": status if status in STATUSES else None,
        "artist": response.get("artist") if isinstance(response.get("artist"), str) else None,
        "genre": response.get("genre") if isinstance(response.get("genre"), str) else None,
        "recording_key": key if isinstance(key, str) and key.strip() else None,
        "reason": reason if isinstance(reason, str) else None,
        "evidence": evidence,
    }
    return normalized, violations


def _expected_statuses(expected: Mapping[str, Any]) -> tuple[str, ...]:
    if not isinstance(expected, Mapping):
        raise ValidationError("case expected must be an object")
    if "status_in" in expected:
        raw = expected["status_in"]
        if not isinstance(raw, list) or not raw or not all(item in STATUSES for item in raw):
            raise ValidationError("expected.status_in must be a non-empty list of statuses")
        return tuple(dict.fromkeys(raw))
    status = expected.get("status")
    if status not in STATUSES:
        raise ValidationError("expected.status must be a valid status")
    return (status,)


def _expected_key_isrc(expected: Mapping[str, Any]) -> str | None:
    if "recording_key_isrc" not in expected:
        return None
    isrc = normalize_isrc(expected["recording_key_isrc"])
    if isrc is None:
        raise ValidationError("expected.recording_key_isrc must be a valid ISRC")
    return isrc


def _expected_identity_token(expected: Mapping[str, Any]) -> str | None:
    isrc = _expected_key_isrc(expected)
    if isrc is not None:
        return f"isrc:{isrc}"
    if "recording_key" in expected and expected["recording_key"] is not None:
        key = expected["recording_key"]
        if not isinstance(key, str):
            raise ValidationError("expected.recording_key must be a string or null")
        embedded = sorted(isrcs_in_key(key))
        return f"isrc:{embedded[0]}" if embedded else f"key:{key}"
    return None


def _expected_matches(expected: Mapping[str, Any], predicted: Mapping[str, Any]) -> bool:
    if predicted.get("status") not in _expected_statuses(expected):
        return False
    for field in ("artist", "genre"):
        if field in expected and predicted.get(field) != expected[field]:
            return False
    if "recording_key" in expected:
        expected_key = expected["recording_key"]
        predicted_key = predicted.get("recording_key")
        if expected_key is None:
            if predicted_key is not None:
                return False
        elif not keys_equivalent(predicted_key, expected_key):
            return False
    expected_isrc = _expected_key_isrc(expected)
    if expected_isrc is not None:
        predicted_key = predicted.get("recording_key")
        if not isinstance(predicted_key, str) or expected_isrc not in isrcs_in_key(predicted_key):
            return False
    if "recording_key_present" in expected:
        flag = expected["recording_key_present"]
        if not isinstance(flag, bool):
            raise ValidationError("expected.recording_key_present must be boolean")
        has_key = predicted.get("recording_key") is not None
        if has_key != flag:
            return False
    return True


def _forbidden_merge(
    predicted: Mapping[str, Any],
    expected: Mapping[str, Any],
    case: Mapping[str, Any],
) -> list[str]:
    codes: list[str] = []
    key = predicted.get("recording_key")
    status = predicted.get("status")
    expected_statuses = set(_expected_statuses(expected))

    forbidden_isrcs = case.get("forbidden_isrcs", [])
    if not isinstance(forbidden_isrcs, list) or not all(isinstance(item, str) for item in forbidden_isrcs):
        raise ValidationError("forbidden_isrcs must be a list of strings")
    forbidden_keys = case.get("forbidden_recording_keys", [])
    if not isinstance(forbidden_keys, list) or not all(isinstance(item, str) for item in forbidden_keys):
        raise ValidationError("forbidden_recording_keys must be a list of strings")

    if isinstance(key, str) and key.strip():
        key_isrcs = isrcs_in_key(key)
        for raw_isrc in forbidden_isrcs:
            normalized = normalize_isrc(raw_isrc)
            if normalized is None:
                raise ValidationError("forbidden_isrcs contains an invalid ISRC")
            if normalized in key_isrcs:
                codes.append("forbidden_key")
                break
        if "forbidden_key" not in codes:
            if any(keys_equivalent(key, forbidden) for forbidden in forbidden_keys):
                codes.append("forbidden_key")

    force = case.get("false_merge_if_resolved", False)
    if not isinstance(force, bool):
        raise ValidationError("false_merge_if_resolved must be boolean")
    if force and status in RESOLVED_STATUSES:
        codes.append("control_resolved_as_identity")

    if isinstance(key, str) and key.strip():
        if expected.get("recording_key", "missing") is None:
            codes.append("ungrounded_key")
        elif expected.get("recording_key_present") is False:
            codes.append("ungrounded_key")
        if expected_statuses <= ABSTAIN_STATUSES:
            codes.append("key_on_abstention")

    return list(dict.fromkeys(codes))


def _canonical_predicted_key(key: Any) -> str | None:
    if not isinstance(key, str) or not key.strip():
        return None
    embedded = sorted(isrcs_in_key(key))
    if embedded:
        return "isrc:" + ",".join(embedded)
    return "key:" + key


def _load_resolver_class(module_name: str) -> type[Any]:
    analysis_dir = str(Path(__file__).resolve().parents[2])
    if analysis_dir not in sys.path:
        sys.path.insert(0, analysis_dir)
    if module_name == "recording_identity":
        module_name = "amstats.identity.recording_identity"
    try:
        module = importlib.import_module(module_name)
    except Exception as exc:  # pragma: no cover - defensive import boundary
        raise ValidationError(f"cannot import resolver module {module_name}") from exc
    resolver_cls = getattr(module, "Resolver", None)
    if resolver_cls is None:
        raise ValidationError(f"resolver module {module_name} has no Resolver")
    return resolver_cls


def _rate(numerator: int, denominator: int) -> float | None:
    if denominator == 0:
        return None
    return round(numerator / denominator, 6)


def _summarize(rows: Sequence[Mapping[str, Any]]) -> dict[str, Any]:
    cases = len(rows)
    predicted_counts = {status: 0 for status in STATUSES}
    predicted_counts["invalid"] = 0
    for row in rows:
        status = row["predicted_status"]
        if status in STATUSES:
            predicted_counts[status] += 1
        else:
            predicted_counts["invalid"] += 1
    correct = sum(1 for row in rows if row["correct"])
    resolved_returned = sum(1 for row in rows if row["resolved"])
    correct_resolved = sum(1 for row in rows if row["resolved"] and row["correct"])
    resolvable_cases = sum(1 for row in rows if row["expected_resolvable"])
    resolvable_resolved = sum(
        1 for row in rows if row["expected_resolvable"] and row["resolved"]
    )
    resolvable_correct = sum(
        1 for row in rows if row["expected_resolvable"] and row["resolved"] and row["correct"]
    )
    abstention_cases = sum(1 for row in rows if row["expected_abstain"])
    correct_abstentions = sum(
        1
        for row in rows
        if row["expected_abstain"]
        and row["predicted_status"] in ABSTAIN_STATUSES
        and row["correct"]
    )
    false_merges = sum(1 for row in rows if row["false_merge_codes"])
    contract_violation_events = sum(len(row["violations"]) for row in rows)
    contract_violation_cases = sum(1 for row in rows if row["violations"])
    key_mismatches = sum(1 for row in rows if row["key_mismatch"])
    return {
        "cases": cases,
        "predicted_status_counts": predicted_counts,
        "correct": correct,
        "accuracy": _rate(correct, cases),
        "resolved_returned": resolved_returned,
        "correct_resolved": correct_resolved,
        "resolution_precision": _rate(correct_resolved, resolved_returned),
        "resolvable_cases": resolvable_cases,
        "resolvable_resolved": resolvable_resolved,
        "resolvable_correct": resolvable_correct,
        "coverage": _rate(resolvable_resolved, resolvable_cases),
        "resolvable_accuracy": _rate(resolvable_correct, resolvable_cases),
        "abstention_cases": abstention_cases,
        "correct_abstentions": correct_abstentions,
        "abstention_accuracy": _rate(correct_abstentions, abstention_cases),
        "false_resolution_rate_on_controls": _rate(resolved_returned, cases)
        if abstention_cases == cases and cases
        else None,
        "false_merges": false_merges,
        "key_mismatches": key_mismatches,
        "contract_violation_events": contract_violation_events,
        "contract_violation_cases": contract_violation_cases,
    }


def validate_fixture(
    fixture: Mapping[str, Any],
    *,
    resolver_factory: Callable[[list[dict[str, Any]]], Any] | None = None,
    resolver_module: str = "amstats.identity.recording_identity",
) -> dict[str, Any]:
    """Run all fixture cases and return an aggregate-only report."""
    if not isinstance(fixture, Mapping):
        raise ValidationError("fixture must be an object")
    raw_candidates = fixture.get("candidates")
    if not isinstance(raw_candidates, list):
        raise ValidationError("fixture.candidates must be a list")
    if len(raw_candidates) > MAX_CANDIDATES:
        raise ValidationError("fixture exceeds candidate bound")
    raw_cases = fixture.get("cases")
    if not isinstance(raw_cases, list):
        raise ValidationError("fixture.cases must be a list")
    if not raw_cases:
        raise ValidationError("fixture.cases must not be empty")
    if len(raw_cases) > MAX_CASES:
        raise ValidationError("fixture exceeds case bound")

    global_query_mask = _validate_mask_fields(
        fixture.get("mask_fields"), QUERY_FIELDS, "fixture"
    )
    global_candidate_mask = _validate_mask_fields(
        fixture.get("mask_candidate_fields"), CANDIDATE_FIELDS, "fixture"
    )

    candidate_ids: list[str | None] = []
    sanitized_candidates: list[dict[str, Any]] = []
    seen_ids: set[str] = set()
    for index, raw_candidate in enumerate(raw_candidates):
        if not isinstance(raw_candidate, Mapping):
            raise ValidationError(f"candidate {index}: must be an object")
        fixture_id = raw_candidate.get("fixture_id")
        if fixture_id is not None:
            if not isinstance(fixture_id, str) or not fixture_id:
                raise ValidationError(f"candidate {index}: fixture_id must be a non-empty string")
            if fixture_id in seen_ids:
                raise ValidationError(f"candidate {index}: duplicate fixture_id")
            seen_ids.add(fixture_id)
        candidate_ids.append(fixture_id)
        sanitized_candidates.append(
            sanitize_candidate(raw_candidate, index=index, mask_fields=global_candidate_mask)
        )

    if resolver_factory is None:
        resolver_cls = _load_resolver_class(resolver_module)

        def resolver_factory(
            candidates: list[dict[str, Any]],
            _cls: type[Any] = resolver_cls,
        ) -> Any:
            return _cls(candidates)

    rows: list[dict[str, Any]] = []
    for case_index, raw_case in enumerate(raw_cases):
        if not isinstance(raw_case, Mapping):
            raise ValidationError(f"case {case_index}: must be an object")
        expected = raw_case.get("expected")
        if not isinstance(expected, Mapping):
            raise ValidationError(f"case {case_index}: expected must be an object")
        expected_statuses = _expected_statuses(expected)
        _expected_identity_token(expected)  # validates key fields early

        case_type = raw_case.get("case_type", "unspecified")
        tier = raw_case.get("tier", case_type)
        if not isinstance(case_type, str) or not case_type:
            raise ValidationError(f"case {case_index}: case_type must be a string")
        if not isinstance(tier, str) or not tier:
            raise ValidationError(f"case {case_index}: tier must be a string")

        case_query_mask = _validate_mask_fields(
            raw_case.get("mask_fields"), QUERY_FIELDS, f"case {case_index}"
        )
        query_mask = tuple(dict.fromkeys((*global_query_mask, *case_query_mask)))
        case_candidate_mask = _validate_mask_fields(
            raw_case.get("mask_candidate_fields"), CANDIDATE_FIELDS, f"case {case_index}"
        )
        candidate_mask = tuple(dict.fromkeys((*global_candidate_mask, *case_candidate_mask)))

        query = sanitize_query(raw_case.get("query"), mask_fields=query_mask)

        selected_ids = raw_case.get("candidate_ids")
        if selected_ids is None:
            selected_indexes = list(range(len(sanitized_candidates)))
        else:
            if not isinstance(selected_ids, list) or not all(
                isinstance(item, str) for item in selected_ids
            ):
                raise ValidationError(f"case {case_index}: candidate_ids must be a list of strings")
            index_by_id = {
                fixture_id: idx
                for idx, fixture_id in enumerate(candidate_ids)
                if fixture_id is not None
            }
            selected_indexes = []
            for selected_id in selected_ids:
                if selected_id not in index_by_id:
                    raise ValidationError(f"case {case_index}: unknown candidate id")
                if index_by_id[selected_id] not in selected_indexes:
                    selected_indexes.append(index_by_id[selected_id])
        case_candidates = [
            sanitize_candidate(
                raw_candidates[idx],
                index=idx,
                mask_fields=candidate_mask,
            )
            for idx in selected_indexes
        ]

        resolver_violation: str | None = None
        try:
            resolver = resolver_factory([copy.deepcopy(item) for item in case_candidates])
            response = resolver.resolve(dict(query))
        except Exception:
            response = None
            resolver_violation = "resolver_exception"
        predicted, violations = validate_response(response, query, case_candidates)
        if resolver_violation is not None:
            violations.append(resolver_violation)
        predicted_status = predicted.get("status")
        resolved = predicted_status in RESOLVED_STATUSES
        correct = _expected_matches(expected, predicted) and not violations
        expected_resolvable = bool(expected_statuses) and all(
            status in RESOLVED_STATUSES for status in expected_statuses
        )
        expected_abstain = bool(expected_statuses) and all(
            status in ABSTAIN_STATUSES for status in expected_statuses
        )
        merge_codes = _forbidden_merge(predicted, expected, raw_case)

        key_mismatch = False
        expected_isrc = _expected_key_isrc(expected)
        predicted_key = predicted.get("recording_key")
        if expected_isrc is not None:
            if not isinstance(predicted_key, str) or expected_isrc not in isrcs_in_key(
                predicted_key
            ):
                key_mismatch = True
        elif isinstance(expected.get("recording_key"), str):
            if not keys_equivalent(predicted_key, expected["recording_key"]):
                key_mismatch = True

        rows.append(
            {
                "case_type": case_type,
                "tier": tier,
                "predicted_status": predicted_status if predicted_status in STATUSES else "invalid",
                "resolved": resolved,
                "correct": correct,
                "expected_resolvable": expected_resolvable,
                "expected_abstain": expected_abstain,
                "violations": violations,
                "false_merge_codes": merge_codes,
                "key_mismatch": key_mismatch,
                "_predicted_key": _canonical_predicted_key(predicted_key),
                "_expected_token": _expected_identity_token(expected),
            }
        )

    # Cross-case collision check: one predicted recording key cannot stand for
    # two different expected identities.
    groups: dict[str, list[int]] = defaultdict(list)
    for index, row in enumerate(rows):
        canonical = row["_predicted_key"]
        if canonical is not None:
            groups[canonical].append(index)
    for indexes in groups.values():
        tokens = {
            rows[index]["_expected_token"]
            for index in indexes
            if rows[index]["_expected_token"] is not None
        }
        if len(tokens) > 1:
            for index in indexes:
                if "cross_case_key_collision" not in rows[index]["false_merge_codes"]:
                    rows[index]["false_merge_codes"].append("cross_case_key_collision")

    for row in rows:
        row.pop("_predicted_key", None)
        row.pop("_expected_token", None)

    by_tier: dict[str, dict[str, Any]] = {}
    tier_names = sorted({row["tier"] for row in rows})
    for tier in tier_names:
        by_tier[tier] = _summarize([row for row in rows if row["tier"] == tier])

    by_case_type: dict[str, dict[str, Any]] = {}
    for case_type in sorted({row["case_type"] for row in rows}):
        by_case_type[case_type] = _summarize(
            [row for row in rows if row["case_type"] == case_type]
        )

    by_status: dict[str, dict[str, Any]] = {}
    for status in (*STATUSES, "invalid"):
        matching = [row for row in rows if row["predicted_status"] == status]
        if not matching:
            continue
        correct = sum(1 for row in matching if row["correct"])
        by_status[status] = {
            "cases": len(matching),
            "correct": correct,
            "precision": _rate(correct, len(matching)),
            "contract_violation_cases": sum(1 for row in matching if row["violations"]),
        }

    violation_counts = Counter(
        code for row in rows for code in row["violations"]
    )
    merge_counts = Counter(
        code for row in rows for code in row["false_merge_codes"]
    )

    report: dict[str, Any] = {
        "schema_version": 1,
        "fixture_format": FIXTURE_FORMAT,
        "total_cases": len(rows),
        "overall": _summarize(rows),
        "by_tier": by_tier,
        "by_case_type": by_case_type,
        "by_predicted_status": by_status,
        "contract_violation_counts": dict(sorted(violation_counts.items())),
        "false_merge_counts": dict(sorted(merge_counts.items())),
        "limits": [
            "Synthetic offline fixtures only; metrics describe constructed cases and are not real-catalog accuracy.",
            "Ground truth is synthetic; no production snapshot, personal records, live API, or ML fit is used.",
            "Known metadata fields are masked where specified per case; remaining shared vocabulary can still make matching easier than real queries.",
            "Recording keys are compared by exact equality or a shared valid embedded ISRC; opaque non-ISRC keys may appear as mismatches.",
            "Unresolved means identity was not corroborated from the candidate set and is never evidence of dislike or absence.",
            "Aggregate counts only; fixture titles, artists, IDs, and per-case rows are not emitted.",
            f"Work is bounded to at most {MAX_CASES} cases, {MAX_CANDIDATES} candidates, and {MAX_INPUT_BYTES} input bytes.",
        ],
    }
    return report


# ---------------------------------------------------------------------------
# Synthetic fixture builder (for tests and offline demonstration)


def build_synthetic_fixture() -> dict[str, Any]:
    """Return a deterministic synthetic fixture covering identity cases."""
    candidates = [
        {
            "fixture_id": "C1",
            "title": "Aurora Lines",
            "artist": "Nova Reed",
            "album": "Northern Signals",
            "genre": "Ambient Pop",
            "duration_ms": 214000,
            "isrc": "USAAA2600001",
            "catalog_id": "cat-001",
            "source": "library",
        },
        {
            "fixture_id": "C2",
            "title": "Aurora Lines",
            "artist": "Nova Reed",
            "album": "Northern Signals (Deluxe)",
            "genre": "Ambient Pop",
            "duration_ms": 214500,
            "isrc": "USAAA2600002",
            "catalog_id": "cat-002",
            "source": "library",
        },
        {
            "fixture_id": "C3",
            "title": "Aurora Lines",
            "artist": "Other Artist",
            "album": "Different Record",
            "genre": "Rock",
            "duration_ms": 198000,
            "isrc": "USBBB2600003",
            "catalog_id": "cat-003",
            "source": "library",
        },
        {
            "fixture_id": "C4",
            "title": "Midnight Static",
            "artist": "Echo Vale",
            "album": "Static Hour",
            "genre": "Synthwave",
            "duration_ms": 241000,
            "isrc": "USCCC2600004",
            "catalog_id": "cat-004",
            "source": "library",
        },
        {
            "fixture_id": "C5",
            "title": "Midnight Static (Club Remix)",
            "artist": "Echo Vale",
            "album": "Static Hour (Remixes)",
            "genre": "Synthwave",
            "duration_ms": 318000,
            "isrc": "USCCC2600005",
            "catalog_id": "cat-005",
            "source": "catalog",
        },
        {
            "fixture_id": "C6",
            "title": "Harbor Lights",
            "artist": "Sable Choir",
            "album": "Tidebook",
            "genre": "Indie Folk",
            "duration_ms": 187000,
            "isrc": "USDDD2600006",
            "catalog_id": "cat-006",
            "source": "library",
        },
        {
            "fixture_id": "C7",
            "title": "Glass Garden",
            "artist": "Mira Sol",
            "album": "Greenhouse",
            "genre": "Dream Pop",
            "duration_ms": 203000,
            "isrc": "USEEE2600007",
            "catalog_id": "cat-007",
            "source": "library",
        },
        {
            "fixture_id": "C8",
            "title": "Twin Tide",
            "artist": "North Pier",
            "album": "East",
            "genre": "Post Rock",
            "duration_ms": 262000,
            "isrc": "USFFF2600008",
            "catalog_id": "cat-008",
            "source": "library",
        },
        {
            "fixture_id": "C9",
            "title": "Twin Tide",
            "artist": "North Pier",
            "album": "West",
            "genre": "Post Rock",
            "duration_ms": 267000,
            "isrc": "USFFF2600009",
            "catalog_id": "cat-009",
            "source": "library",
        },
    ]
    base_query = {
        "title": None,
        "artist": None,
        "album": None,
        "genre": None,
        "duration_ms": None,
        "isrc": None,
        "catalog_id": None,
        "source": None,
        "item_type": "ITUNES_STORE_CONTENT",
    }

    def case(
        case_type: str,
        tier: str,
        query: dict[str, Any],
        expected: dict[str, Any],
        *,
        mask_fields: Sequence[str] = (),
        **extra: Any,
    ) -> dict[str, Any]:
        full_query = dict(base_query)
        full_query.update(query)
        payload = {
            "case_type": case_type,
            "tier": tier,
            "query": full_query,
            "mask_fields": list(mask_fields),
            "expected": expected,
            # Fixture-only leakage keys are deliberately present here and must
            # be removed by sanitization before the resolver sees them.
            "fixture_truth_id": f"truth-{len(cases):02d}",
            "expected_recording_key_dry_run": None,
        }
        payload["query"]["expected_status"] = expected.get("status")
        payload.update(extra)
        cases.append(payload)
        return payload

    cases: list[dict[str, Any]] = []
    case(
        "exact_isrc",
        "isrc_confirmed",
        {
            "title": "Aurora Lines",
            "artist": "Nova Reed",
            "album": "Northern Signals",
            "genre": "Ambient Pop",
            "duration_ms": 214000,
            "isrc": "USAAA-2600001",
            "catalog_id": "cat-001",
            "source": "library",
        },
        {
            "status": "confirmed",
            "artist": "Nova Reed",
            "genre": "Ambient Pop",
            "recording_key_isrc": "USAAA2600001",
        },
        mask_fields=["catalog_id", "source"],
    )
    case(
        "probable_metadata",
        "metadata_probable",
        {
            "title": "Harbor Lights",
            "artist": "Sable Choir",
            "album": "Tidebook",
            "duration_ms": 187000,
        },
        {
            "status": "probable",
            "artist": "Sable Choir",
            "genre": "Indie Folk",
            "recording_key": None,
        },
        mask_fields=["isrc", "catalog_id", "source", "genre"],
    )
    case(
        "probable_metadata",
        "metadata_probable",
        {
            "title": "Harbor Lights",
            "artist": "Sable Choir",
            "album": "Tidebook",
            "duration_ms": 187000,
            "isrc": "NOT-AN-ISRC",
        },
        {
            "status": "unresolved",
            "artist": "Sable Choir",
            "genre": None,
            "recording_key": None,
        },
        mask_fields=["catalog_id", "source"],
    )
    case(
        "known_fields",
        "known_fields",
        {
            "title": "Glass Garden",
            "artist": "Mira Sol",
            "genre": "Dream Pop",
            "album": "Greenhouse",
            "duration_ms": 203000,
            "isrc": "USEEE2600007",
        },
        {
            "status": "confirmed",
            "artist": "Mira Sol",
            "genre": "Dream Pop",
            "recording_key_isrc": "USEEE2600007",
        },
        mask_fields=["catalog_id", "source"],
    )
    case(
        "alternative_edition",
        "alternative_edition",
        {
            "title": "Midnight Static (Club Remix)",
            "artist": "Echo Vale",
            "album": "Static Hour (Remixes)",
            "duration_ms": 318000,
        },
        {
            "status": "probable",
            "artist": "Echo Vale",
            "genre": "Synthwave",
            "recording_key": None,
        },
        mask_fields=["isrc", "catalog_id", "source", "genre"],
        forbidden_isrcs=["USCCC2600004"],
    )
    case(
        "alternative_edition_missing",
        "alternative_edition",
        {
            "title": "Harbor Lights (Acoustic)",
            "artist": "Sable Choir",
            "album": "Tidebook",
        },
        {
            "status_in": ["ambiguous", "unresolved"],
            "artist": "Sable Choir",
            "genre": None,
            "recording_key": None,
        },
        mask_fields=["isrc", "catalog_id", "source"],
        forbidden_isrcs=["USDDD2600006"],
        false_merge_if_resolved=True,
    )
    case(
        "release_preserved",
        "alternative_edition",
        {
            "title": "Twin Tide",
            "artist": "North Pier",
            "album": "East",
            "duration_ms": 262000,
        },
        {
            "status": "probable",
            "artist": "North Pier",
            "genre": "Post Rock",
            "recording_key": None,
        },
        mask_fields=["isrc", "catalog_id", "source", "genre"],
        forbidden_isrcs=["USFFF2600009"],
    )
    case(
        "release_collision",
        "alternative_edition",
        {
            "title": "Twin Tide",
            "artist": "North Pier",
        },
        {
            "status_in": ["ambiguous", "unresolved"],
            "artist": "North Pier",
            "genre": None,
            "recording_key": None,
        },
        mask_fields=["album", "duration_ms", "isrc", "catalog_id", "source", "genre"],
        forbidden_isrcs=["USFFF2600008", "USFFF2600009"],
        false_merge_if_resolved=True,
    )
    case(
        "collision_control",
        "collision_control",
        {
            "title": "Aurora Lines",
        },
        {
            "status_in": ["ambiguous", "unresolved"],
            "artist": None,
            "genre": None,
            "recording_key": None,
        },
        mask_fields=["artist", "album", "duration_ms", "isrc", "catalog_id", "source", "genre"],
        forbidden_isrcs=["USAAA2600001", "USAAA2600002", "USBBB2600003"],
        false_merge_if_resolved=True,
    )
    case(
        "isrc_conflict_control",
        "collision_control",
        {
            "title": "Harbor Lights",
            "artist": "Sable Choir",
            "album": "Tidebook",
            "duration_ms": 187000,
            "isrc": "USAAA2600001",
        },
        {
            "status_in": ["ambiguous", "unresolved"],
            "artist": "Sable Choir",
            "genre": None,
            "recording_key": None,
        },
        mask_fields=["catalog_id", "source"],
        forbidden_isrcs=["USAAA2600001", "USDDD2600006"],
        false_merge_if_resolved=True,
    )
    case(
        "negative_control",
        "negative_control",
        {
            "title": "Nothing Here",
            "artist": "No Such Act",
            "album": "Absent Record",
            "duration_ms": 123000,
        },
        {
            "status": "unresolved",
            "artist": "No Such Act",
            "genre": None,
            "recording_key": None,
        },
        mask_fields=["isrc", "catalog_id", "source"],
        false_merge_if_resolved=True,
    )
    case(
        "negative_control",
        "negative_control",
        {
            "title": "Unlisted Signal",
            "artist": "Unknown Act",
            "item_type": "library",
        },
        {
            "status": "unresolved",
            "artist": "Unknown Act",
            "genre": None,
            "recording_key": None,
        },
        mask_fields=["album", "duration_ms", "isrc", "catalog_id", "source", "genre"],
        false_merge_if_resolved=True,
    )

    return {
        "fixture_format": FIXTURE_FORMAT,
        "candidates": candidates,
        "mask_fields": [],
        "cases": cases,
    }


# ---------------------------------------------------------------------------
# CLI


def load_fixture(path: str | Path) -> dict[str, Any]:
    fixture_path = Path(path)
    try:
        size = fixture_path.stat().st_size
    except OSError as exc:
        raise ValidationError("input file is not readable") from exc
    if size > MAX_INPUT_BYTES:
        raise ValidationError("input exceeds size bound")
    try:
        data = json.loads(fixture_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ValidationError("input is not valid JSON") from exc
    if not isinstance(data, dict):
        raise ValidationError("fixture must be a JSON object")
    return data


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Offline aggregate validation for recording identity resolution."
    )
    parser.add_argument("--input", required=True, help="path to a synthetic fixture JSON file")
    parser.add_argument(
        "--resolver-module",
        default="amstats.identity.recording_identity",
        help="module providing Resolver(candidates).resolve(query)",
    )
    parser.add_argument(
        "--strict",
        action="store_true",
        help="exit 2 when contract violations or false merges are observed",
    )
    args = parser.parse_args(argv)
    try:
        fixture = load_fixture(args.input)
        report = validate_fixture(fixture, resolver_module=args.resolver_module)
    except ValidationError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    print(json.dumps(report, sort_keys=True, indent=2))
    if args.strict:
        overall = report["overall"]
        if overall["contract_violation_cases"] or overall["false_merges"]:
            return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
