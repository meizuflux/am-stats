#!/usr/bin/env python3
"""Repository privacy regression check (aggregate findings only).

Checks:
1. ``git ls-files`` has no private exports, local outputs/caches, logs,
   databases, large binaries, or unexpected fixture-like data files.
2. No tracked text file contains an absolute home directory path or a common
   API-key/private-key/JWT secret pattern.
3. Default generated report/JSON/cache destinations resolve under the ignored
   ``analysis/local/`` tree.
4. Representative private writers produce ``0600`` files (and ``0700`` newly
   created parent directories) without tightening unrelated existing dirs.

Output prints only aggregate counts, rule names, and pass/fail; matched values
and private paths are never echoed.
"""

from __future__ import annotations

import ast
import importlib
import os
import re
import stat
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

_THIS_DIR = Path(__file__).resolve().parents[2]
_REPO_ROOT = _THIS_DIR.parent

_FORBIDDEN_PATH_PARTS = (
    "analysis/local/",
    "temp/",
    ".archive/",
    "analysis/.venv/",
    "macos/.build/",
    "macos/.swiftpm/",
    "DerivedData/",
    "__pycache__/",
    ".pytest_cache/",
    ".mypy_cache/",
    ".ruff_cache/",
)
_FORBIDDEN_BASENAMES = {".DS_Store", ".env"}
_FORBIDDEN_SUFFIXES = (
    ".log",
    ".db",
    ".duckdb",
    ".sqlite",
    ".sqlite3",
    ".csv",
    ".zip",
    ".gz",
    ".local",
    ".local.json",
    ".pem",
    ".key",
    ".p12",
)
_PRIVATE_OUTPUT_NAMES = {
    "Apple Music Play Activity.csv",
    "Apple Music Library Tracks.json.zip",
    "Apple Music - Play History Daily Tracks.csv",
    "history.json",
    "history.md",
    "library.json",
    "library.md",
    "dashboard.json",
    "dashboard-report.json",
    "days.json",
    "listening.duckdb",
    "discovery.json",
    "insights.json",
    "replay.json",
    "songs.json",
    "song_behavior.json",
    "statistics.json",
    "eras.json",
    "events.json.gz",
    "reconciliation.json",
    "overlay.json",
    "coverage.json",
    "cache.json",
    "identity-audit.json",
    "facts-audit.json",
    "resolution-audit.json",
    "song-audit.json",
    "replay-reconciliation.json",
    "private_drilldown.json",
}
_ALLOWED_JSON_PATHS = frozenset({
    "macos/Tests/ListeningHistoryTests/Fixtures/synthetic_snapshot.json",
    "macos/Package.resolved",
})
_LARGE_FILE_BYTES = 512 * 1024
_ALLOWED_LARGE_PATHS = frozenset({
    "macos/Resources/AppIcon.icns",
    "macos/Resources/AppIcon-512.png",
})

_HOME_PATTERN = re.compile(r"/(?:Users|home)/[A-Za-z0-9._-]+/")
_SECRET_PATTERNS = (
    re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----"),
    re.compile(r"\bsk-[A-Za-z0-9_-]{20,}"),
    re.compile(r"\bgh[pousr]_[A-Za-z0-9]{20,}"),
    re.compile(r"github_pat_[A-Za-z0-9_]{20,}"),
    re.compile(r"\bAKIA[0-9A-Z]{16}\b"),
    re.compile(r"\bAIza[0-9A-Za-z_-]{30,}\b"),
    re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}\b"),
    re.compile(r"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"),
    re.compile(
        r"(?i)\b(?:api[_-]?key|secret|password|access[_-]?token|auth[_-]?token)\b"
        r"\s*[:=]\s*[\"'][^\"'\s]{20,}[\"']"
    ),
)
_SAMPLE_DESTINATIONS = (
    "analysis/local/dashboard.json",
    "analysis/local/history.json",
    "analysis/local/events.json.gz",
    "analysis/local/reconciliation/dashboard.json",
    "analysis/local/identity-audit.json",
    "analysis/local/facts-audit.json",
    "analysis/local/resolution-audit.json",
    "analysis/local/song-audit.json",
    "analysis/local/replay-reconciliation.json",
    "analysis/local/noncatalog-audit/summary.json",
    "analysis/local/era_check.json",
)
_DEFAULT_OUTPUT_NAME = re.compile(
    r"^DEFAULT_.*(?:OUTPUT|CACHE|REPORT|DIR|PREFIX|PATH)$"
)


def tracked_files(root: Path) -> list[str]:
    raw = subprocess.check_output(
        ["git", "-C", str(root), "ls-files", "-z"]
    )
    return [item.decode("utf-8") for item in raw.split(b"\x00") if item]


def scan_text(text: str) -> dict[str, int]:
    """Count privacy-pattern matches in text (helper for tests)."""
    counts: dict[str, int] = {}
    home = sum(1 for _ in _HOME_PATTERN.finditer(text))
    if home:
        counts["home_path"] = home
    secrets = sum(
        1 for pattern in _SECRET_PATTERNS for _ in pattern.finditer(text)
    )
    if secrets:
        counts["secret_pattern"] = secrets
    return counts


def check_tracked_paths(root: Path, files: list[str]) -> dict[str, int]:
    findings: dict[str, int] = {}

    def add(rule: str) -> None:
        findings[rule] = findings.get(rule, 0) + 1

    for rel in files:
        path = Path(rel)
        if any(part in rel for part in _FORBIDDEN_PATH_PARTS):
            add("private_path")
            continue
        if path.name in _FORBIDDEN_BASENAMES or path.name.startswith(".env."):
            add("private_filename")
            continue
        if path.name in _PRIVATE_OUTPUT_NAMES:
            add("private_output_name")
            continue
        if any(path.name.endswith(suffix) for suffix in _FORBIDDEN_SUFFIXES):
            add("forbidden_suffix")
            continue
        if path.suffix == ".json" and rel not in _ALLOWED_JSON_PATHS:
            add("fixture_like_json")
            continue
        try:
            size = (root / rel).stat().st_size
        except OSError:
            continue
        if size > _LARGE_FILE_BYTES and rel not in _ALLOWED_LARGE_PATHS:
            add("large_file")
    return findings


def _is_binary(data: bytes) -> bool:
    return b"\x00" in data[:8192]


def check_tracked_text(root: Path, files: list[str]) -> dict[str, int]:
    findings: dict[str, int] = {}
    for rel in files:
        try:
            data = (root / rel).read_bytes()
        except OSError:
            continue
        if _is_binary(data):
            continue
        text = data.decode("utf-8", errors="ignore")
        for rule, count in scan_text(text).items():
            findings[rule] = findings.get(rule, 0) + count
    return findings


def check_default_destinations(root: Path) -> tuple[dict[str, int], int]:
    findings: dict[str, int] = {}
    destination_count = 0
    samples = set(_SAMPLE_DESTINATIONS)
    analysis_root = root / "analysis"
    candidates: list[Path] = []
    for base in (analysis_root, analysis_root / "amstats", analysis_root / "experiments"):
        if not base.is_dir():
            continue
        pattern = "*.py" if base == analysis_root else "**/*.py"
        for path in sorted(base.glob(pattern)):
            if path.name.startswith("test_") or path.name == "private_io.py":
                continue
            if any(part in {"tests", "local", ".venv", "__pycache__"} for part in path.parts):
                continue
            candidates.append(path)
    for path in candidates:
        source = path.read_text(encoding="utf-8")
        tree = ast.parse(source, filename=str(path))
        for node in tree.body:
            if not isinstance(node, (ast.Assign, ast.AnnAssign)):
                continue
            targets = node.targets if isinstance(node, ast.Assign) else [node.target]
            value = node.value
            if value is None:
                continue
            for target in targets:
                if not isinstance(target, ast.Name):
                    continue
                if not _DEFAULT_OUTPUT_NAME.match(target.id):
                    continue
                if "INPUT" in target.id:
                    continue
                destination_count += 1
                segment = ast.get_source_segment(source, value) or ""
                compact = re.sub(r"\s+", "", segment)
                if (
                    "analysis/local" not in compact
                    and "DEMO_ROOT" not in segment
                    and not (
                        ('"local"' in segment or "'local'" in segment)
                        and (
                            "__file__" in segment
                            or "THIS_DIR" in segment
                            or "REPO_ROOT" in segment
                        )
                    )
                ):
                    findings["default_not_local"] = (
                        findings.get("default_not_local", 0) + 1
                    )
                for match in re.findall(r"[\"'](analysis/local/[^\"']*)[\"']", segment):
                    samples.add(match)
    ignored_failures = 0
    for destination in sorted(samples):
        result = subprocess.run(
            ["git", "-C", str(root), "check-ignore", "--no-index", "-q", "--", destination]
        )
        if result.returncode != 0:
            ignored_failures += 1
    if ignored_failures:
        findings["default_not_ignored"] = ignored_failures
    return findings, destination_count


def _mode(path: Path) -> int:
    return stat.S_IMODE(path.stat().st_mode)


def _import_writers() -> tuple[list[tuple[str, Any]], Any]:
    from amstats.reports import dashboard  # noqa: PLC0415
    from amstats.identity import enrichment  # noqa: PLC0415
    from amstats.reports import insights  # noqa: PLC0415
    from amstats.reports import local_recovery  # noqa: PLC0415
    from amstats.validation import era_check  # noqa: PLC0415
    from amstats.validation import identity_audit  # noqa: PLC0415
    from amstats.validation import noncatalog_audit  # noqa: PLC0415
    from amstats.validation import replay_reconciliation  # noqa: PLC0415
    from amstats.validation import song_audit  # noqa: PLC0415
    from amstats.storage import facts  # noqa: PLC0415
    from amstats.storage import private_io  # noqa: PLC0415
    from amstats.reports import replay  # noqa: PLC0415
    from amstats.metrics import statistics_export  # noqa: PLC0415
    from amstats.metrics import song_behavior  # noqa: PLC0415

    writers = [
        ("private_io_json", lambda p: private_io.write_json_atomic(p, {"ok": True})),
        ("private_io_text", lambda p: private_io.write_text_atomic(p, "ok\n")),
        ("dashboard_json", lambda p: dashboard.write_json_atomic(p, {"ok": True})),
        ("enrichment_json", lambda p: enrichment.write_json_atomic(p, {"ok": True})),
        ("insights_json", lambda p: insights.write_atomic_json(p, {"ok": True})),
        ("local_recovery_json", lambda p: local_recovery.write_json_atomic(p, {"ok": True})),
        ("era_check_text", lambda p: era_check.write_atomic(p, "ok\n")),
        ("facts_json", lambda p: facts.private_io.write_json_atomic(p, {"ok": True})),
        ("identity_audit_json", lambda p: identity_audit.private_io.write_json_atomic(p, {"ok": True})),
        ("noncatalog_json", lambda p: noncatalog_audit._write_json_atomic(p, {"ok": True})),
        ("replay_json", lambda p: replay.write_json_atomic(p, {"ok": True})),
        ("replay_reconciliation_json", lambda p: replay_reconciliation.private_io.write_json_atomic(p, {"ok": True})),
        ("song_audit_json", lambda p: song_audit.private_io.write_json_atomic(p, {"ok": True})),
        ("statistics_json", lambda p: statistics_export.write_json_atomic(p, {"ok": True})),
        ("song_behavior_json", lambda p: song_behavior.write_json_atomic(p, {"ok": True})),
    ]
    return writers, private_io


def _module_under(module: Any, directory: Path) -> bool:
    file = getattr(module, "__file__", None)
    if not file:
        return False
    try:
        path = Path(file).resolve()
    except OSError:
        return False
    return path == directory or directory in path.parents


def _run_writer_checks(
    writers: list[tuple[str, Any]], private_io: Any
) -> tuple[dict[str, int], int]:
    failures: dict[str, int] = {}

    def fail(rule: str) -> None:
        failures[rule] = failures.get(rule, 0) + 1

    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp)
        for name, writer in writers:
            target = base / name / "nested" / "out.json"
            try:
                writer(target)
                if _mode(target) != 0o600:
                    fail("writer_file_mode")
                if _mode(target.parent) != 0o700:
                    fail("writer_new_dir_mode")
            except Exception:  # noqa: BLE001 - aggregate failure only
                fail(f"writer_error_{name}")
        shared = base / "existing-shared"
        shared.mkdir()
        os.chmod(shared, 0o755)
        target = shared / "out.txt"
        try:
            private_io.write_text_atomic(target, "ok\n")
            if _mode(target) != 0o600:
                fail("writer_existing_file_mode")
            if _mode(shared) != 0o755:
                fail("writer_existing_parent_changed")
        except Exception:  # noqa: BLE001 - aggregate failure only
            fail("writer_existing_parent_error")
    return failures, len(writers)


def _check_alternate_writer_permissions(
    analysis_dir: Path,
) -> tuple[dict[str, int], int]:
    repo_analysis = _THIS_DIR.resolve()
    saved_modules = {
        name: module
        for name, module in sys.modules.items()
        if name != "__main__"
        and not name.startswith("test_")
        and not name.startswith("tests.")
        and _module_under(module, repo_analysis)
    }
    saved_path = list(sys.path)
    try:
        for name in saved_modules:
            sys.modules.pop(name, None)
        filtered_path: list[str] = []
        for entry in saved_path:
            try:
                resolved = Path(entry or os.getcwd()).resolve()
            except OSError:
                filtered_path.append(entry)
                continue
            if resolved != repo_analysis:
                filtered_path.append(entry)
        sys.path[:] = [str(analysis_dir), *filtered_path]
        importlib.invalidate_caches()
        writers, private_io = _import_writers()
        return _run_writer_checks(writers, private_io)
    finally:
        for name, module in list(sys.modules.items()):
            if name in saved_modules:
                sys.modules.pop(name, None)
                continue
            if _module_under(module, analysis_dir) or _module_under(module, repo_analysis):
                sys.modules.pop(name, None)
        sys.modules.update(saved_modules)
        sys.path[:] = saved_path
        importlib.invalidate_caches()


def check_writer_permissions(root: Path) -> tuple[dict[str, int], int]:
    analysis_dir = (Path(root) / "analysis").resolve()
    if not analysis_dir.is_dir():
        raise FileNotFoundError("analysis directory not found under provided root")
    if analysis_dir != _THIS_DIR.resolve():
        return _check_alternate_writer_permissions(analysis_dir)
    if str(analysis_dir) not in sys.path:
        sys.path.insert(0, str(analysis_dir))
    writers, private_io = _import_writers()
    return _run_writer_checks(writers, private_io)


def run_checks(root: Path | None = None) -> dict[str, Any]:
    repo = Path(root) if root is not None else _REPO_ROOT
    files = tracked_files(repo)
    path_findings = check_tracked_paths(repo, files)
    text_findings = check_tracked_text(repo, files)
    default_findings, destination_count = check_default_destinations(repo)
    writer_findings, writer_count = check_writer_permissions(repo)
    rules: dict[str, int] = {}
    for group in (path_findings, text_findings, default_findings, writer_findings):
        for rule, count in group.items():
            rules[rule] = rules.get(rule, 0) + count
    return {
        "tracked_files": len(files),
        "destination_count": destination_count,
        "writers_checked": writer_count,
        "rules": rules,
        "total_findings": sum(rules.values()),
    }


def main(argv: list[str] | None = None) -> int:
    del argv
    try:
        result = run_checks()
    except Exception as exc:  # noqa: BLE001 - aggregate error only
        print(f"privacy_check: ERROR {type(exc).__name__}", file=sys.stderr)
        return 2
    rules = result["rules"]
    total = result["total_findings"]
    print(
        "privacy_check: "
        f"tracked_files={result['tracked_files']} "
        f"default_destinations={result['destination_count']} "
        f"writers_checked={result['writers_checked']} "
        f"total_findings={total}"
    )
    if total:
        failed = ", ".join(f"{rule}={count}" for rule, count in sorted(rules.items()))
        print(f"privacy_check: FAIL rules=[{failed}]")
        return 1
    print("privacy_check: PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
