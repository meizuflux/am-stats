#!/usr/bin/env python3
"""Single-process unified import pipeline with JSONL progress and DuckDB staging.

Every enabled stage runs in one Python process driven by the declarative
registry in ``amstats.pipeline_stages``.
Progress is emitted as compact v1 JSONL events (counts, durations, ISO dates,
and fixed enum IDs).

The staged ``listening.duckdb`` base snapshot is built by reconciliation and
then enriched with every enabled staged report over one DuckDB connection and
transaction before a final ``CHECKPOINT``.  The calling app publishes the
generation manifest atomically afterwards.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import shutil
import stat
import sys
import tempfile
import threading
import time
import traceback
import zipfile
from collections import deque
from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Sequence
from uuid import uuid4

from amstats import pipeline_stages

# Keep imports explicit and stdlib/lightweight where possible.
from amstats.ingestion import library  # noqa: E402

PROGRESS_SCHEMA_VERSION = 1
MAX_ZIP_MEMBERS = 100_000
MAX_ZIP_TOTAL_BYTES = 8 * 1024 * 1024 * 1024
MAX_ZIP_DEPTH = 2
_ZIP_CHUNK_BYTES = 1024 * 1024
_SAFE_STDERR_DETAIL_CODES = frozenset(
    {
        "missing_play_activity",
        "missing_library_tracks",
        "invalid_zip_archive",
        "invalid_export_input",
    }
)

PLAY_ACTIVITY_CSV = library.PLAY_ACTIVITY_CSV
TRACKS_ZIP = library.TRACKS_ZIP
DAILY_TRACKS_CSV = library.DAILY_TRACKS_CSV
PLAYLISTS_ZIP = library.PLAYLISTS_ZIP
IMPORT_TRACKS_ZIP = "Apple Music Library Import Tracks.json.zip"
IMPORT_PLAYLISTS_ZIP = "Apple Music Library Import Playlists.json.zip"
ALBUMS_ZIP = "Apple Music Library Albums.json.zip"
ARTISTS_ZIP = "Apple Music Library Artists.json.zip"
ACTIVITY_ZIP = "Apple Music Library Activity.json.zip"
FAVORITES_CSV = "Apple Music - Favorites.csv"

REQUIRED_EXPORT_FILES = (PLAY_ACTIVITY_CSV, TRACKS_ZIP)
OPTIONAL_EXPORT_FILES = (
    DAILY_TRACKS_CSV,
    PLAYLISTS_ZIP,
    IMPORT_TRACKS_ZIP,
    IMPORT_PLAYLISTS_ZIP,
    ALBUMS_ZIP,
    ARTISTS_ZIP,
    ACTIVITY_ZIP,
    FAVORITES_CSV,
)
EXPECTED_EXPORT_FILES = REQUIRED_EXPORT_FILES + OPTIONAL_EXPORT_FILES
EVIDENCE_EXPORT_FILES = (
    "Apple Music - Track Play History.csv",
    "Apple Music - Recently Played Tracks.csv",
    "Apple Music - Container Details.csv",
    "Identifier Information.json.zip",
    "Subscription State Life Cycle.csv",
)
COMBINABLE_EXPORT_FILES = EXPECTED_EXPORT_FILES + EVIDENCE_EXPORT_FILES

_BUILD_PROGRESS_WEIGHT = 0.10


class PipelineError(Exception):
    """Expected pipeline failure carrying a structured code."""

    def __init__(
        self,
        code: str,
        message: str,
        details: str = "",
        *,
        phase: str = "prepare",
        stage: str = "preflight",
        recoverable: bool = True,
    ) -> None:
        super().__init__(message)
        self.code = code
        self.message = message
        self.details = details
        self.phase = phase
        self.stage = stage
        self.recoverable = recoverable


class StageFailure(PipelineError):
    def __init__(
        self,
        stage_id: str,
        phase: str,
        message: str,
        details: str = "",
        *,
        code: str | None = None,
    ) -> None:
        super().__init__(
            code or f"{stage_id}_failed",
            message,
            details,
            phase=phase,
            stage=stage_id,
            recoverable=True,
        )


class ProgressEmitter:

    def __init__(self, target: str | None, *, start_time: float | None = None) -> None:
        self.start = start_time if start_time is not None else time.monotonic()
        self._handle: Any = None
        self._owns_handle = False
        if target:
            if target == "-":
                self._handle = sys.stdout
            else:
                destination = Path(target)
                if destination.parent and str(destination.parent) not in ("", "."):
                    destination.parent.mkdir(parents=True, exist_ok=True)
                descriptor = os.open(
                    str(destination),
                    os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_CLOEXEC,
                )
                self._handle = os.fdopen(
                    descriptor, "w", encoding="utf-8", newline="\n"
                )
                self._owns_handle = True
        self._current_phase: str | None = None
        self._last_progress_at = 0.0
        self._last_overall = 0.0
        self._background_lock = threading.Lock()
        self._background_events: deque[dict[str, Any]] = deque()
        self._terminal = False

    def _ts_ms(self) -> int:
        return max(0, int((time.monotonic() - self.start) * 1000))

    def _write_event(self, event: Mapping[str, Any]) -> None:
        if self._handle is None or self._terminal:
            return
        payload = {"v": PROGRESS_SCHEMA_VERSION, **event, "tsMs": self._ts_ms()}
        # Keep key order stable and compact: v, type, tsMs, then fields.
        ordered = {
            "v": PROGRESS_SCHEMA_VERSION,
            "type": event.get("type"),
            "tsMs": payload["tsMs"],
        }
        for key, value in event.items():
            if key not in ("v", "type", "tsMs"):
                ordered[key] = value
        line = json.dumps(ordered, ensure_ascii=False, separators=(",", ":"))
        self._handle.write(line + "\n")
        self._handle.flush()

    def enqueue_background(self, event: Mapping[str, Any]) -> None:
        with self._background_lock:
            if self._terminal:
                return
            self._background_events.append(dict(event))

    def _normalize_background_event(self, event: dict[str, Any]) -> dict[str, Any]:
        phase = event.get("phase")
        if isinstance(phase, str) and self._current_phase is not None:
            order = (*pipeline_stages.PHASES, "ready")
            if phase in order and self._current_phase in order:
                if order.index(phase) < order.index(self._current_phase):
                    event = dict(event)
                    event["phase"] = self._current_phase
        return event

    def drain_background(self) -> None:
        while True:
            with self._background_lock:
                if not self._background_events:
                    return
                event = self._background_events.popleft()
            if self._terminal:
                continue
            self._write_event(self._normalize_background_event(event))

    def emit(self, event: Mapping[str, Any]) -> None:
        if self._terminal:
            return
        self.drain_background()
        self._write_event(event)
        if event.get("type") in ("complete", "error"):
            self._terminal = True

    def close(self) -> None:
        with self._background_lock:
            self._terminal = True
            self._background_events.clear()
        if self._owns_handle and self._handle is not None:
            try:
                self._handle.flush()
                self._handle.close()
            except OSError:
                pass
        self._handle = None
        self._owns_handle = False

    def plan(
        self,
        mode: str,
        phases: Sequence[str],
        stages: Sequence[Mapping[str, Any]],
    ) -> None:
        self.emit(
            {
                "type": "plan",
                "mode": mode,
                "phases": list(phases),
                "stages": list(stages),
            }
        )

    def phase(self, phase: str) -> None:
        if self._terminal or phase == self._current_phase:
            return
        order = (*pipeline_stages.PHASES, "ready")
        if self._current_phase in order and phase in order:
            if order.index(phase) < order.index(self._current_phase):
                return
        if self._current_phase is not None:
            self.emit(
                {
                    "type": "phase",
                    "phase": self._current_phase,
                    "status": "done",
                }
            )
        self._current_phase = phase
        headline, detail = pipeline_stages.PHASE_COPY.get(
            phase, (phase.capitalize(), "")
        )
        self.emit(
            {
                "type": "phase",
                "phase": phase,
                "status": "active",
                "headline": headline,
                "detail": detail,
            }
        )

    def progress(
        self,
        phase: str,
        stage: str,
        fraction: float,
        overall_fraction: float,
        *,
        metric: Mapping[str, Any] | None = None,
        force: bool = False,
    ) -> None:
        now = time.monotonic()
        if not force and now - self._last_progress_at < 0.055:
            return
        self._last_progress_at = now
        overall = min(1.0, max(0.0, float(overall_fraction)))
        if overall < self._last_overall:
            overall = self._last_overall
        self._last_overall = overall
        event: dict[str, Any] = {
            "type": "progress",
            "phase": phase,
            "stage": stage,
            "fraction": round(min(1.0, max(0.0, float(fraction))), 4),
            "overallFraction": round(overall, 4),
        }
        if metric is not None:
            event["metric"] = {
                "label": str(metric.get("label", "items")),
                "value": int(metric.get("value", 0)),
            }
            if metric.get("total") is not None:
                event["metric"]["total"] = int(metric["total"])
        self.emit(event)

    def stage(
        self,
        stage_id: str,
        phase: str,
        status: str,
        *,
        duration_ms: int | None = None,
        reason_code: str | None = None,
    ) -> None:
        event: dict[str, Any] = {
            "type": "stage",
            "stage": stage_id,
            "phase": phase,
            "status": status,
        }
        if duration_ms is not None:
            event["durationMs"] = max(0, int(duration_ms))
        if reason_code:
            event["reasonCode"] = reason_code
        self.emit(event)

    def log(self, level: str, stage: str, message: str) -> None:
        if not message:
            return
        self.emit(
            {
                "type": "log",
                "level": level,
                "stage": stage,
                "message": message[:500],
            }
        )

    def error(self, error: PipelineError) -> None:
        if self._terminal:
            return
        if self._handle is None:
            sys.stderr.write(f"error [{error.stage}:{error.code}]: {error.message}\n")
            if error.code in _SAFE_STDERR_DETAIL_CODES and error.details:
                sys.stderr.write(f"{error.details}\n")
            elif error.details:
                exc_type = _safe_error_type(error.details)
                if exc_type:
                    sys.stderr.write(f"exception: {exc_type}\n")
            sys.stderr.flush()
            self._terminal = True
            return
        self.emit(
            {
                "type": "error",
                "phase": error.phase,
                "stage": error.stage,
                "code": error.code,
                "message": error.message,
                "details": error.details,
                "recoverable": bool(error.recoverable),
            }
        )

    def complete(self, summary: Mapping[str, Any]) -> None:
        self.emit({"type": "complete", "summary": dict(summary)})


def _read_progress_target(path: str | None) -> str | None:
    if path is None or not path.strip():
        return None
    return path


def _zip_member_timestamp(info: zipfile.ZipInfo) -> float | None:
    try:
        return dt.datetime(
            *info.date_time, tzinfo=dt.timezone.utc
        ).timestamp()
    except (TypeError, ValueError, OverflowError, OSError):
        return None


def _safe_error_type(details: str) -> str:
    for line in reversed(details.splitlines()):
        stripped = line.strip()
        if not stripped:
            continue
        head = stripped.split(":", 1)[0].strip()
        if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_.]*", head):
            return head
        break
    return ""


@dataclass
class _ZipExtractionBudget:
    max_members: int
    max_total_bytes: int
    members_seen: int = 0
    bytes_declared: int = 0
    bytes_written: int = 0
    processed_files: int = 0
    total_files: int = 0


def _is_nested_wrapper_zip(relative: Path) -> bool:
    parts = relative.parts
    if any(part == "__MACOSX" or part.startswith("._") for part in parts):
        return False
    lower_name = relative.name.lower()
    return lower_name.endswith(".zip") and not lower_name.endswith(".json.zip")


def _extract_zip_into(
    archive_path: Path,
    destination: Path,
    *,
    budget: _ZipExtractionBudget,
    depth: int,
    max_depth: int,
    progress_callback: Callable[[int, int], None] | None = None,
) -> None:
    try:
        archive = zipfile.ZipFile(archive_path)
    except (zipfile.BadZipFile, OSError, ValueError):
        raise PipelineError(
            "invalid_zip_archive",
            "The selected export archive could not be read.",
            "The file is not a valid ZIP archive or is truncated.",
        ) from None

    names_seen: set[str] = set()
    nested_archives: list[Path] = []
    destination_resolved = destination.resolve()
    with archive:
        infos = archive.infolist()
        budget.members_seen += len(infos)
        if budget.members_seen > budget.max_members:
            raise PipelineError(
                "invalid_zip_archive",
                "The selected export archive has too many entries.",
                f"Entry limit exceeded ({budget.members_seen} > {budget.max_members}).",
            )
        budget.total_files += sum(
            1
            for info in infos
            if info.filename
            and not info.is_dir()
            and not info.filename.replace("\\", "/").endswith("/")
        )
        for info in infos:
            raw_name = info.filename
            if not raw_name:
                continue
            if "\x00" in raw_name:
                raise PipelineError(
                    "invalid_zip_archive",
                    "The selected export archive contains an unsafe member name.",
                )
            normalized = raw_name.replace("\\", "/")
            if normalized.startswith("/") or re.match(r"^[A-Za-z]:", normalized):
                raise PipelineError(
                    "invalid_zip_archive",
                    "The selected export archive contains an unsafe absolute path.",
                )
            parts = [part for part in normalized.split("/") if part not in ("", ".")]
            if any(part == ".." for part in parts):
                raise PipelineError(
                    "invalid_zip_archive",
                    "The selected export archive contains an unsafe relative path.",
                )
            if not parts:
                continue
            mode = (info.external_attr >> 16) & 0xFFFF
            file_type = stat.S_IFMT(mode)
            if file_type and file_type not in (stat.S_IFREG, stat.S_IFDIR):
                raise PipelineError(
                    "invalid_zip_archive",
                    "The selected export archive contains an unsupported entry type.",
                )
            if stat.S_ISLNK(mode):
                raise PipelineError(
                    "invalid_zip_archive",
                    "The selected export archive contains a symbolic link.",
                )
            relative = Path(*parts)
            target = destination / relative
            try:
                target_parent = target.parent.resolve()
            except OSError:
                raise PipelineError(
                    "invalid_zip_archive",
                    "The selected export archive could not be extracted safely.",
                ) from None
            if not (
                target_parent == destination_resolved
                or destination_resolved in target_parent.parents
            ):
                raise PipelineError(
                    "invalid_zip_archive",
                    "The selected export archive contains an unsafe path.",
                )
            if info.is_dir() or normalized.endswith("/"):
                target.mkdir(parents=True, exist_ok=True)
                continue
            key = str(relative)
            if key in names_seen:
                raise PipelineError(
                    "invalid_zip_archive",
                    "The selected export archive contains duplicate entries.",
                )
            names_seen.add(key)
            budget.bytes_declared += max(0, int(info.file_size))
            if budget.bytes_declared > budget.max_total_bytes:
                raise PipelineError(
                    "invalid_zip_archive",
                    "The selected export archive is too large to extract safely.",
                    "Archive expanded size limit exceeded.",
                )
            target.parent.mkdir(parents=True, exist_ok=True)
            if target.is_symlink():
                raise PipelineError(
                    "invalid_zip_archive",
                    "The selected export archive contains an unsafe path.",
                )
            try:
                with archive.open(info, "r") as source:
                    descriptor = os.open(
                        str(target),
                        os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_CLOEXEC,
                    )
                    with os.fdopen(descriptor, "wb") as sink:
                        while True:
                            chunk = source.read(_ZIP_CHUNK_BYTES)
                            if not chunk:
                                break
                            budget.bytes_written += len(chunk)
                            if budget.bytes_written > budget.max_total_bytes:
                                raise PipelineError(
                                    "invalid_zip_archive",
                                    "The selected export archive is too large to extract safely.",
                                    "Archive expanded size limit exceeded.",
                                )
                            sink.write(chunk)
                timestamp = _zip_member_timestamp(info)
                if timestamp is not None:
                    try:
                        os.utime(target, (timestamp, timestamp))
                    except OSError:
                        pass
                budget.processed_files += 1
                if progress_callback is not None:
                    progress_callback(budget.processed_files, budget.total_files)
                if depth < max_depth and _is_nested_wrapper_zip(relative):
                    nested_archives.append(target)
            except PipelineError:
                raise
            except (
                zipfile.BadZipFile,
                OSError,
                EOFError,
                RuntimeError,
                ValueError,
                NotImplementedError,
            ):
                raise PipelineError(
                    "invalid_zip_archive",
                    "The selected export archive could not be extracted.",
                    "The archive is malformed, encrypted, or truncated.",
                ) from None

    for nested_path in sorted(nested_archives):
        candidate_dir = nested_path.with_suffix("")
        if candidate_dir.exists():
            nested_dir = Path(
                tempfile.mkdtemp(
                    prefix=f"{nested_path.stem}-",
                    dir=str(nested_path.parent),
                )
            )
        else:
            nested_dir = candidate_dir
            nested_dir.mkdir(parents=True, exist_ok=True)
        _extract_zip_into(
            nested_path,
            nested_dir,
            budget=budget,
            depth=depth + 1,
            max_depth=max_depth,
            progress_callback=progress_callback,
        )
        try:
            nested_path.unlink()
        except OSError:
            pass


def extract_export_zip(
    archive_path: Path,
    *,
    additional_inputs: Sequence[Path] = (),
    parent_dir: Path | None = None,
    max_members: int = MAX_ZIP_MEMBERS,
    max_total_bytes: int = MAX_ZIP_TOTAL_BYTES,
    max_depth: int = MAX_ZIP_DEPTH,
    progress_callback: Callable[[int, int], None] | None = None,
) -> Path:
    """Safely extract an export ZIP (and nested wrapper ZIPs) into a temp directory.

    Guards against zip-slip paths, symlink/special members, member-count
    bombs, and cumulative declared or actual size bombs across all members and
    nested archives up to ``max_depth``.  The caller owns cleanup.
    """
    destination = Path(
        tempfile.mkdtemp(
            prefix=".amstats-export-" if parent_dir is not None else "amstats-export-",
            dir=str(parent_dir) if parent_dir is not None else None,
        )
    )
    budget = _ZipExtractionBudget(
        max_members=max_members,
        max_total_bytes=max_total_bytes,
    )
    try:
        for index, archive in enumerate((archive_path, *additional_inputs)):
            part = destination / str(index) if additional_inputs else destination
            part.mkdir(exist_ok=True)
            _extract_zip_into(
                archive, part, budget=budget, depth=0, max_depth=max_depth,
                progress_callback=progress_callback,
            )
        if additional_inputs:
            _combine_export_parts(destination)
        return destination
    except BaseException:
        shutil.rmtree(destination, ignore_errors=True)
        raise


def _combine_export_parts(root: Path) -> None:
    """Combine recognized core and evidence files inside our disposable extraction tree."""
    files: dict[str, Path] = {}
    for current, _, names in os.walk(root):
        for name in COMBINABLE_EXPORT_FILES:
            if name not in names:
                continue
            if name in files:
                raise PipelineError("multiple_exports", "please only import one export")
            files[name] = Path(current) / name
    merged = root / "Apple Music Activity"
    merged.mkdir()
    for name, path in files.items():
        path.rename(merged / name)


def inspect_export(root: Path) -> dict[str, Any]:
    best: tuple[tuple[int, int, int], Path, list[str]] | None = None
    found_complete_export = False
    if root.is_dir():
        for current, dirs, files in os.walk(root):
            dirs.sort()
            file_set = set(files)
            found = [name for name in EXPECTED_EXPORT_FILES if name in file_set]
            if not found:
                continue
            required_found = sum(1 for name in REQUIRED_EXPORT_FILES if name in file_set)
            if required_found == len(REQUIRED_EXPORT_FILES):
                if found_complete_export:
                    raise PipelineError("multiple_exports", "please only import one export")
                found_complete_export = True
            score = (
                required_found,
                len(found),
                1 if Path(current).name == "Apple Music Activity" else 0,
            )
            candidate = Path(current)
            if (
                best is None
                or score > best[0]
                or (score == best[0] and str(candidate) < str(best[1]))
            ):
                best = (score, candidate, found)
    found = best[2] if best is not None else []
    missing_required = [name for name in REQUIRED_EXPORT_FILES if name not in found]
    missing_optional = [name for name in OPTIONAL_EXPORT_FILES if name not in found]
    return {
        "activity_dir": best[1] if best is not None else None,
        "found": found,
        "missingRequired": missing_required,
        "optionalPresent": [name for name in OPTIONAL_EXPORT_FILES if name in found],
        "missingOptional": missing_optional,
    }


def _preflight_error(inspection: Mapping[str, Any]) -> PipelineError | None:
    missing = list(inspection.get("missingRequired") or ())
    if not missing:
        return None
    found = list(inspection.get("found") or ())
    details = (
        f"Found: {', '.join(found) if found else 'none'}\n"
        f"Missing: {', '.join(missing)}"
    )
    if PLAY_ACTIVITY_CSV in missing:
        code = "missing_play_activity"
        message = (
            "Apple Music Play Activity.csv was not found in this export."
            if len(missing) == 1
            else "Apple Music Play Activity.csv and required export files were not found in this export."
        )
    else:
        code = "missing_library_tracks"
        message = "Apple Music Library Tracks.json.zip was not found in this export."
    return PipelineError(
        code,
        message,
        details,
        phase="prepare",
        stage="preflight",
        recoverable=True,
    )



def _emit_logs(
    emitter: ProgressEmitter,
    stage_id: str,
    output: str,
    *,
    level: str = "info",
) -> None:
    for line in output.splitlines():
        if line.strip():
            emitter.log(level, stage_id, line)


REQUIRED_V2_TABLES = (
    "metadata",
    "sources",
    "source_rows",
    "observations",
    "artists",
    "albums",
    "recordings",
    "tracks",
    "track_artists",
    "album_artists",
    "track_identifiers",
    "library_tracks",
    "library_albums",
    "library_artists",
    "import_tracks",
    "playlists",
    "playlist_items",
    "favorites",
    "library_transactions",
    "transaction_items",
    "activity_events",
    "daily_track_counts",
    "field_evidence",
    "duplicate_candidates",
    "coverage_evidence",
    "coverage",
)

REQUIRED_V2_VIEWS = (
    "v_activity",
    "v_counts",
    "v_song_facts",
    "v_local_song_facts",
    "v_song_totals",
    "v_release_totals",
    "v_library_track_activity",
    "v_library_membership",
    "v_observed",
    "v_measure_sources",
    "v_unallocated_local_measures",
    "v_unallocated_local_days",
    "v_day_measures",
    "v_unallocated",
    "v_month_coverage",
    "v_song_months",
    "v_song_activity_months",
    "v_recording_artists",
    "v_fact_artists",
    "v_artist_credit_multiplicity",
    "v_unattributed",
    "v_coverage_bounds",
    "v_songs_through",
    "v_home_daily_activity",
    "v_home_daily_counts",
    "v_home_daily_allocated",
    "v_home_hourly",
    "v_home_artist_hourly",
    "v_home_top_playlists",
    "v_home_unattributed_summary",
    "v_day_detail_events",
    "v_day_play_coverage",
    "v_songs_catalog",
    "v_artwork_catalog_ids",
    "v_library_summary",
    "v_song_artist_facts",
    "v_fact_genres",
)

FORBIDDEN_V1_TABLES = (
    "activity_duration",
    "daily_song_plays",
    "home_summary",
    "home_daily",
    "home_hourly",
    "home_top_songs",
    "home_top_artists",
    "day_detail",
    "day_play_coverage",
    "songs_metadata",
    "songs_catalog",
    "songs_monthly",
)


def _validate_staged_connection(
    connection: Any,
    completed_stage_ids: set[str] | Sequence[str],
    *,
    expected_snapshot_id: str | None = None,
) -> None:
    version = connection.execute(
        "SELECT value FROM metadata WHERE key = 'schema_version'"
    ).fetchone()
    if version != ("2",):
        raise ValueError("Unsupported snapshot schema")
    snapshot_row = connection.execute(
        "SELECT value FROM metadata WHERE key = 'snapshot_id'"
    ).fetchone()
    if not snapshot_row or not snapshot_row[0]:
        raise ValueError("Missing snapshot_id metadata")
    if expected_snapshot_id is not None and snapshot_row[0] != expected_snapshot_id:
        raise ValueError("snapshot_id metadata mismatch")
    rows = connection.execute(
        "SELECT table_name, table_type FROM information_schema.tables "
        "WHERE table_schema = 'main'"
    ).fetchall()
    tables = {name for name, kind in rows if kind == "BASE TABLE"}
    views = {name for name, kind in rows if kind == "VIEW"}
    all_objects = tables | views
    for table in REQUIRED_V2_TABLES:
        if table not in tables:
            raise ValueError(f"Missing v2 table {table}")
    for view in REQUIRED_V2_VIEWS:
        if view not in views:
            raise ValueError(f"Missing v2 view {view}")
    for legacy in FORBIDDEN_V1_TABLES:
        if legacy in all_objects:
            raise ValueError(f"Unexpected legacy v1 object {legacy}")

    if "library_insights" in completed_stage_ids:
        required = (
            "library_summary",
            "library_playlist_summary",
            "library_listening_summary",
            "library_limitations",
            "library_stream_months",
        )
        for table in required:
            if table not in tables:
                raise ValueError(f"Missing library table {table}")
        row = connection.execute(
            "SELECT tracks FROM library_summary"
        ).fetchone()
        expected_tracks = int(
            connection.execute(
                "SELECT COUNT(*) FROM library_tracks"
            ).fetchone()[0]
        )
        if row is None or int(row[0]) != expected_tracks:
            raise ValueError("Library summary row mismatch")
        playback_flag = connection.execute(
            "SELECT value FROM metadata WHERE key = 'library_playback_available'"
        ).fetchone()
        if playback_flag not in (("0",), ("1",)):
            raise ValueError("Missing library_playback_available metadata")


def _completion_stats_from_v2(connection: Any) -> dict[str, Any]:
    total_ms = int(
        connection.execute(
            "SELECT coalesce(CAST(sum(duration_ms) AS BIGINT), 0) FROM activity_events"
        ).fetchone()[0]
    )
    distinct_artists, distinct_songs = connection.execute(
        """
        SELECT CAST(COUNT(DISTINCT fa.artist_id) AS BIGINT),
               CAST(COUNT(DISTINCT CASE
                   WHEN a.recording_id IS NOT NULL THEN 'recording:' || CAST(a.recording_id AS VARCHAR)
                   WHEN a.track_id IS NOT NULL THEN 'track:' || CAST(a.track_id AS VARCHAR)
               END) AS BIGINT)
        FROM v_activity a
        LEFT JOIN v_fact_artists fa ON fa.row_id = a.event_id
        """
    ).fetchone()
    distinct_days = int(
        connection.execute("SELECT COUNT(DISTINCT local_day) FROM v_activity").fetchone()[0]
    )
    start_day, end_day = connection.execute(
        "SELECT activity_start_day, activity_end_day FROM v_coverage_bounds"
    ).fetchone()
    return {
        "totalMilliseconds": total_ms,
        "distinctArtists": int(distinct_artists or 0),
        "distinctSongs": int(distinct_songs or 0),
        "distinctDays": distinct_days,
        "startDate": start_day.isoformat() if start_day is not None else "",
        "endDate": end_day.isoformat() if end_day is not None else "",
    }


def _cleanup_temp_db(path: Path | None) -> None:
    if path is None:
        return
    for candidate in (path, Path(f"{path}.wal")):
        if candidate.is_file() or candidate.is_symlink():
            try:
                candidate.unlink()
            except OSError:
                pass


def _completion_summary(
    *,
    stats: Mapping[str, Any],
    distinct_songs: int,
    skipped_stages: Sequence[str],
) -> dict[str, Any]:
    total_milliseconds = int(stats.get("totalMilliseconds") or 0)
    start_date = stats.get("startDate")
    end_date = stats.get("endDate")
    total_hours = int(round(total_milliseconds / 3_600_000))
    return {
        "totalMilliseconds": total_milliseconds,
        "totalHours": total_hours,
        "distinctArtists": int(stats.get("distinctArtists") or 0),
        "distinctSongs": int(distinct_songs),
        "distinctDays": int(stats.get("distinctDays") or 0),
        "startDate": start_date if isinstance(start_date, str) else "",
        "endDate": end_date if isinstance(end_date, str) else "",
        "skippedStages": list(skipped_stages),
    }


@dataclass
class _StageContext:
    resolved_input: Path
    temp_db: Path
    snapshot_id: str
    music_library_path: Path | None
    itunes_cache_path: Path | None
    emitter: ProgressEmitter
    stage: pipeline_stages.Stage
    stage_start_overall: float
    stage_end_overall: float
    inspection: dict[str, Any]
    connection: Any | None = None
    distinct_songs_count: int | None = None


def _run_preflight_stage(ctx: _StageContext) -> str:
    inspection = inspect_export(ctx.resolved_input)
    ctx.inspection.clear()
    ctx.inspection.update(inspection)
    preflight_error = _preflight_error(inspection)
    if preflight_error is not None:
        raise preflight_error
    return (
        f"Export inspection complete: {len(inspection['found'])} expected files found, "
        f"{len(inspection['missingOptional'])} optional files missing.\n"
    )


def _run_reconcile_stage(ctx: _StageContext) -> str:
    import duckdb
    from amstats.storage import facts

    supplements: dict[str, Path | None] = {}
    if ctx.music_library_path is not None:
        supplements["music_library"] = ctx.music_library_path
    if ctx.itunes_cache_path is not None:
        supplements["itunes_lookup_us"] = ctx.itunes_cache_path
    last_facts_phase: str | None = None
    last_facts_fraction = 0.0
    stage = ctx.stage

    def on_facts_progress(phase: str, fraction: float, detail: str) -> None:
        nonlocal last_facts_phase, last_facts_fraction
        try:
            raw_fraction = float(fraction)
        except (TypeError, ValueError):
            raw_fraction = last_facts_fraction
        if raw_fraction != raw_fraction:
            raw_fraction = last_facts_fraction
        clamped = min(1.0, max(0.0, raw_fraction))
        if clamped < last_facts_fraction:
            clamped = last_facts_fraction
        last_facts_fraction = clamped
        scaled = 0.94 * clamped
        phase_changed = phase != last_facts_phase
        last_facts_phase = phase
        ctx.emitter.progress(
            stage.phase,
            stage.id,
            scaled,
            ctx.stage_start_overall
            + scaled * (ctx.stage_end_overall - ctx.stage_start_overall),
            metric={
                "label": "percent",
                "value": int(round(clamped * 100)),
            },
            force=phase_changed,
        )
        if phase_changed and phase:
            message = f"{phase}: {detail}" if detail else phase
            ctx.emitter.log("info", stage.id, message)

    _cleanup_temp_db(ctx.temp_db)
    connection = duckdb.connect(str(ctx.temp_db))
    # Keep DuckDB's default checkpoint threshold: deferring checkpoints to 1TB writes
    # hundreds of MB to an uncompressed WAL only to re-read and compress it at the end.
    ctx.connection = connection
    activity_dir = ctx.inspection["activity_dir"]
    shared = facts.SharedExportData()
    from amstats.storage import export_tables

    with export_tables.preload_click_activity(connection, activity_dir) as preloaded:
        facts_report = facts.build(
            connection,
            activity_dir,
            ctx.snapshot_id,
            resolve=True,
            utc_end=True,
            supplements=supplements,
            progress=on_facts_progress,
            shared=shared,
        )
    if facts_report["sources"]["tracks"]["availability"] != "available":
        raise StageFailure(
            stage.id,
            stage.phase,
            f"Could not read {TRACKS_ZIP}. Your current snapshot is unchanged. "
            "Download the export again and retry.",
            code="unreadable_library_tracks",
        )
    export_tables.load(connection, activity_dir, shared=shared, preloaded=preloaded)
    total_records = sum(
        int(info.get("rows") or 0)
        for info in (facts_report.get("sources") or {}).values()
    )
    if total_records > 0:
        ctx.emitter.progress(
            stage.phase,
            stage.id,
            0.95,
            ctx.stage_start_overall
            + 0.95 * (ctx.stage_end_overall - ctx.stage_start_overall),
            metric={
                "label": "records read",
                "value": total_records,
                "total": total_records,
            },
            force=True,
        )
    return "v2 facts built, resolved, and reconciled.\n"


def _run_songs_stage(ctx: _StageContext) -> str:
    from amstats.storage import songs

    connection = ctx.connection
    if connection is None:
        raise StageFailure(
            ctx.stage.id,
            ctx.stage.phase,
            "The staged listening database connection is not open.",
            code="staged_database_invalid",
        )
    songs.install(connection)
    return "v2 song and report views installed.\n"


def _run_library_insights_stage(ctx: _StageContext) -> str:
    from amstats.reports import library_insights
    from amstats.storage import staged_reports

    connection = ctx.connection
    if connection is None:
        raise StageFailure(
            ctx.stage.id,
            ctx.stage.phase,
            "The staged listening database connection is not open.",
            code="staged_database_invalid",
        )
    staged_reports.insert_reports(
        connection,
        [(None, library_insights.write_library_staged)],
    )
    return "Library insights written to staged database.\n"


_STAGE_RUNNERS: dict[str, Callable[[_StageContext], str]] = {
    "preflight": _run_preflight_stage,
    "reconcile": _run_reconcile_stage,
    "songs": _run_songs_stage,
    "library_insights": _run_library_insights_stage,
}
assert set(_STAGE_RUNNERS) == {stage.id for stage in pipeline_stages.STAGES}


class _QueuedProgress:
    """Queue artwork events for the main-thread ProgressEmitter writer."""

    def __init__(self, emitter: ProgressEmitter) -> None:
        self._emitter = emitter

    def stage(
        self,
        stage_id: str,
        phase: str,
        status: str,
        *,
        duration_ms: int | None = None,
        reason_code: str | None = None,
    ) -> None:
        event: dict[str, Any] = {
            "type": "stage",
            "stage": stage_id,
            "phase": phase,
            "status": status,
        }
        if duration_ms is not None:
            event["durationMs"] = max(0, int(duration_ms))
        if reason_code:
            event["reasonCode"] = reason_code
        self._emitter.enqueue_background(event)

    def log(self, level: str, stage: str, message: str) -> None:
        if not message:
            return
        self._emitter.enqueue_background(
            {
                "type": "log",
                "level": level,
                "stage": stage,
                "message": message[:500],
            }
        )


def _run_optional_artwork_exports(
    emitter: ProgressEmitter | _QueuedProgress,
    artwork_root: Path,
    *,
    stop_event: threading.Event | None = None,
) -> None:
    """Run optional local artwork extraction alongside core ingestion.

    Mirrors the former standalone subprocess exit codes without aborting the
    core DB import on failure, and emits aggregate counts / enum IDs only.
    """
    from amstats.artwork import playlist_artwork

    artwork_index = playlist_artwork.ArtworkDirectoryIndex()
    media_scan = playlist_artwork.MediaScan()

    def _run_library() -> tuple[bool, str]:
        from amstats.artwork import library_artwork

        stats = library_artwork.export_library_artwork(
            artwork_root, artwork_index=artwork_index, media_scan=media_scan
        )
        line = (
            "Library artwork: "
            f"tracks={stats['tracks']} matched={stats['matched']} "
            f"entries={stats['entries']} cloned={stats['cloned']} "
            f"existing_kept={stats['existing_kept']} "
            f"keys_indexed={stats['keys_indexed']} errors={stats['errors']}"
        )
        ok = not stats["artwork_db_missing"] and (
            int(stats["errors"]) == 0 or int(stats["entries"]) > 0
        )
        return ok, line

    def _run_playlists() -> tuple[bool, str]:
        from amstats.artwork import playlist_artwork

        stats = playlist_artwork.export_playlist_artwork(
            None, artwork_root / "playlists", artwork_index=artwork_index
        )
        line = (
            "Playlist artwork: "
            f"checked={stats['checked']} saved={stats['saved']} "
            f"skipped_existing={stats['skipped_existing']} "
            f"no_custom_art={stats['no_custom_art']} "
            f"missing={stats['missing']} errors={stats['errors']}"
        )
        ok = not stats["permission_denied"] and not stats["artwork_db_missing"]
        return ok, line

    def _run_artists() -> tuple[bool, str]:
        from amstats.artwork import artist_artwork

        stats = artist_artwork.export_artist_artwork(
            artwork_root / "artists", artwork_index=artwork_index, media_scan=media_scan
        )
        line = (
            "Artist artwork: "
            f"checked={stats['checked']} saved={stats['saved']} "
            f"skipped_existing={stats['skipped_existing']} "
            f"no_portrait={stats['no_portrait']} errors={stats['errors']}"
        )
        ok = not stats["artwork_db_missing"] and (
            int(stats["errors"]) == 0 or int(stats["saved"]) > 0
        )
        return ok, line

    jobs: tuple[tuple[str, Callable[[], tuple[bool, str]], str], ...] = (
        (
            "library_artwork",
            _run_library,
            "Local album artwork unavailable; continuing import.",
        ),
        (
            "playlist_artwork",
            _run_playlists,
            "Playlist covers unavailable; continuing import.",
        ),
        (
            "artist_artwork",
            _run_artists,
            "Artist portraits unavailable; continuing import.",
        ),
    )

    for stage_id, run_job, skip_note in jobs:
        if stop_event is not None and stop_event.is_set():
            break
        emitter.stage(stage_id, "prepare", "started")
        started_at = time.perf_counter()
        try:
            ok, summary_line = run_job()
        except Exception:
            duration_ms = int((time.perf_counter() - started_at) * 1000)
            emitter.stage(
                stage_id,
                "prepare",
                "skipped",
                duration_ms=duration_ms,
                reason_code="missing_optional_file",
            )
            emitter.log("warn", stage_id, skip_note)
            continue
        duration_ms = int((time.perf_counter() - started_at) * 1000)
        if summary_line:
            emitter.log("info", stage_id, summary_line)
        if ok:
            emitter.stage(
                stage_id,
                "prepare",
                "done",
                duration_ms=duration_ms,
            )
        else:
            emitter.stage(
                stage_id,
                "prepare",
                "skipped",
                duration_ms=duration_ms,
                reason_code="missing_optional_file",
            )
            emitter.log("warn", stage_id, skip_note)


def run_pipeline(
    *,
    input_path: str | os.PathLike[str],
    output_dir: str | os.PathLike[str],
    additional_inputs: Sequence[str | os.PathLike[str]] = (),
    snapshot_id: str | None = None,
    music_library: str | os.PathLike[str] | None = None,
    itunes_cache: str | os.PathLike[str] | None = None,
    artwork_dir: str | os.PathLike[str] | None = None,
    progress_jsonl: str | None = None,
) -> int:
    start = time.monotonic()
    emitter = ProgressEmitter(_read_progress_target(progress_jsonl), start_time=start)
    temp_extract: Path | None = None
    temp_db: Path | None = None
    db_connection: Any | None = None
    output_path = Path(output_dir).expanduser().resolve()
    raw_input = Path(input_path).expanduser()
    resolved_snapshot_id = (snapshot_id or "").strip() or str(uuid4())
    stages = pipeline_stages.STAGES

    stage_weight_total = sum(stage.weight for stage in stages) or 1.0
    stage_scale = (1.0 - _BUILD_PROGRESS_WEIGHT) / stage_weight_total
    stage_ranges: dict[str, tuple[float, float]] = {}
    cursor = 0.0
    for stage in stages:
        weight = stage.weight * stage_scale
        stage_ranges[stage.id] = (cursor, cursor + weight)
        cursor += weight
    build_start_fraction = 1.0 - _BUILD_PROGRESS_WEIGHT
    artwork_stop = threading.Event()
    artwork_thread: threading.Thread | None = None

    def start_optional_artwork() -> None:
        nonlocal artwork_thread
        if not artwork_dir:
            return
        queued = _QueuedProgress(emitter)
        warning = "Artwork unavailable; continuing import."

        def run_artwork() -> None:
            try:
                root = Path(artwork_dir).expanduser().resolve()
                _run_optional_artwork_exports(queued, root, stop_event=artwork_stop)
            except Exception:
                queued.log("warn", "library_artwork", warning)

        thread = threading.Thread(target=run_artwork, name="import-artwork")
        try:
            thread.start()
        except RuntimeError:
            emitter.log("warn", "library_artwork", warning)
        else:
            artwork_thread = thread

    def join_optional_artwork() -> None:
        nonlocal artwork_thread
        if artwork_thread is not None:
            artwork_thread.join()
            artwork_thread = None
            emitter.drain_background()

    def stop_and_join_artwork() -> None:
        artwork_stop.set()
        join_optional_artwork()

    try:
        os.makedirs(output_path, exist_ok=True)
        emitter.plan(
            "core",
            list(pipeline_stages.PHASES),
            pipeline_stages.plan_stages(),
        )
        emitter.phase("prepare")

        # Resolve/validate input path, including safe ZIP extraction.
        extraction_overall = 0.0
        resolved_input: Path
        if raw_input.is_dir():
            if additional_inputs:
                raise PipelineError("invalid_export_input", "Choose ZIP files to combine export parts.")
            resolved_input = raw_input.resolve()
        elif raw_input.is_file():
            resolved_input = raw_input.resolve()
            if resolved_input.suffix.lower() == ".zip" or zipfile.is_zipfile(resolved_input):
                last_extract_bucket = -1

                def on_extract_progress(processed: int, total: int) -> None:
                    nonlocal extraction_overall, last_extract_bucket
                    fraction = (
                        min(1.0, processed / float(total)) if total > 0 else 0.0
                    )
                    bucket = int(fraction * 20)
                    force = (
                        processed == 1
                        or processed >= total
                        or bucket > last_extract_bucket
                    )
                    if not force:
                        return
                    last_extract_bucket = max(last_extract_bucket, bucket)
                    extraction_overall = 0.04 * fraction
                    emitter.progress(
                        "prepare",
                        "preflight",
                        fraction,
                        extraction_overall,
                        metric={
                            "label": "files extracted",
                            "value": int(processed),
                            "total": int(total),
                        },
                        force=True,
                    )

                temp_extract = extract_export_zip(
                    resolved_input, progress_callback=on_extract_progress,
                    additional_inputs=[Path(path).expanduser() for path in additional_inputs],
                    parent_dir=output_path,
                )
                resolved_input = temp_extract
            else:
                resolved_input = raw_input.parent.resolve()
                raise PipelineError(
                    "invalid_export_input",
                    "That file doesn't look like an Apple Music export.",
                    "Choose the extracted export folder or the export ZIP archive containing Apple Music Activity.",
                )
        else:
            raise PipelineError(
                "missing_export_input",
                "The selected export folder could not be found.",
                recoverable=True,
            )

        music_library_path: Path | None = None
        if music_library:
            candidate = Path(music_library).expanduser()
            if candidate.is_file() and not candidate.is_symlink():
                music_library_path = candidate.resolve()
            else:
                emitter.log(
                    "warn",
                    "prepare",
                    "Music library metadata was unavailable; continuing with export metadata.",
                )
        itunes_cache_path: Path | None = None
        if itunes_cache:
            candidate = Path(itunes_cache).expanduser()
            if candidate.is_file() and not candidate.is_symlink():
                itunes_cache_path = candidate.resolve()

        total_stages = len(stages)
        completed: list[pipeline_stages.Stage] = []
        skipped_stages: list[str] = []
        inspection: dict[str, Any] = {}
        stage_position = 0
        completion_stats: dict[str, Any] = {}
        distinct_songs_count: int | None = None
        temp_db = output_path / f".listening-{uuid4().hex}.duckdb"

        for stage in stages:
            stage_position += 1
            emitter.phase(stage.phase)
            stage_started_at = time.perf_counter()
            emitter.stage(stage.id, stage.phase, "started")
            stage_start_overall, stage_end_overall = stage_ranges[stage.id]
            if stage.id == "preflight":
                stage_start_overall = max(stage_start_overall, extraction_overall)
            emitter.progress(
                stage.phase,
                stage.id,
                0.0,
                stage_start_overall,
                metric={"label": "stages complete", "value": stage_position - 1, "total": total_stages},
                force=True,
            )

            if stage.depends_on:
                completed_ids = {s.id for s in completed}
                missing_deps = [dep for dep in stage.depends_on if dep not in completed_ids]
                if missing_deps and stage.optional:
                    duration_ms = int((time.perf_counter() - stage_started_at) * 1000)
                    emitter.stage(
                        stage.id,
                        stage.phase,
                        "skipped",
                        duration_ms=duration_ms,
                        reason_code="missing_optional_file",
                    )
                    skipped_stages.append(stage.id)
                    continue

            runner = _STAGE_RUNNERS[stage.id]
            ctx = _StageContext(
                resolved_input=resolved_input,
                temp_db=temp_db,
                snapshot_id=resolved_snapshot_id,
                music_library_path=music_library_path,
                itunes_cache_path=itunes_cache_path,
                emitter=emitter,
                stage=stage,
                stage_start_overall=stage_start_overall,
                stage_end_overall=stage_end_overall,
                inspection=inspection,
                connection=db_connection,
                distinct_songs_count=distinct_songs_count,
            )
            stage_ok = True
            output_text = ""
            error_text = ""
            structured_error: PipelineError | None = None
            missing_optional_exc = False
            try:
                output_text = runner(ctx)
                db_connection = ctx.connection
                distinct_songs_count = ctx.distinct_songs_count
            except PipelineError as exc:
                db_connection = ctx.connection
                stage_ok = False
                structured_error = exc
                error_text = exc.details or exc.message
            except FileNotFoundError:
                db_connection = ctx.connection
                stage_ok = False
                missing_optional_exc = True
                error_text = traceback.format_exc()
            except Exception:
                db_connection = ctx.connection
                stage_ok = False
                error_text = traceback.format_exc()

            duration_ms = int((time.perf_counter() - stage_started_at) * 1000)

            if stage_ok:
                emitter.stage(
                    stage.id,
                    stage.phase,
                    "done",
                    duration_ms=duration_ms,
                )
                _emit_logs(
                    emitter,
                    stage.id,
                    output_text,
                )
                completed.append(stage)
                emitter.progress(
                    stage.phase,
                    stage.id,
                    1.0,
                    stage_end_overall,
                    metric={
                        "label": "stages complete",
                        "value": stage_position,
                        "total": total_stages,
                    },
                    force=True,
                )
                if stage.id == "preflight":
                    start_optional_artwork()
                continue

            if stage.optional:
                reason_code = "missing_optional_file" if missing_optional_exc else "error"
                emitter.stage(
                    stage.id,
                    stage.phase,
                    "skipped",
                    duration_ms=duration_ms,
                    reason_code=reason_code,
                )
                skipped_stages.append(stage.id)
                err_lines = [line for line in error_text.splitlines() if line.strip()]
                detail = err_lines[-1] if err_lines else "Optional stage failed."
                emitter.log("warn", stage.id, f"Optional stage skipped: {detail}")
                continue

            emitter.stage(
                stage.id,
                stage.phase,
                "failed",
                duration_ms=duration_ms,
                reason_code="error",
            )
            stop_and_join_artwork()
            if structured_error is not None:
                emitter.error(structured_error)
            else:
                details = "\n".join(
                    line for line in (error_text or output_text).splitlines() if line.strip()
                )
                emitter.error(
                    StageFailure(
                        stage.id,
                        stage.phase,
                        f"The {stage.title} step failed.",
                        details,
                    )
                )
            return 2

        # Join optional artwork before final validation/publication.
        join_optional_artwork()

        # Validate, checkpoint, and atomically publish the staged DuckDB snapshot.
        emitter.phase("build")
        build_span = 1.0 - build_start_fraction

        def emit_build_progress(fraction: float, label: str, value: int = 0) -> None:
            bounded = min(0.95, max(0.0, float(fraction)))
            emitter.progress(
                "build",
                "staged_database",
                bounded,
                build_start_fraction + bounded * build_span,
                metric={"label": label, "value": int(value)},
                force=True,
            )

        emit_build_progress(0.0, "build steps", 0)
        try:
            if (
                temp_db is None
                or not temp_db.is_file()
                or temp_db.is_symlink()
                or db_connection is None
            ):
                raise StageFailure(
                    "reconcile",
                    "read",
                    "The staged listening database is missing.",
                    code="staged_database_invalid",
                )
            emit_build_progress(0.25, "build steps", 1)
            completed_stage_ids = {stage.id for stage in completed}
            emit_build_progress(0.50, "build steps", 2)
            _validate_staged_connection(
                db_connection,
                completed_stage_ids,
                expected_snapshot_id=resolved_snapshot_id,
            )
            completion_stats = _completion_stats_from_v2(db_connection)
            distinct_songs_count = completion_stats["distinctSongs"]
            from amstats.storage import keys

            keys.strip_report_keys(db_connection)
            db_connection.execute("CHECKPOINT")
            emit_build_progress(0.85, "build steps", 3)
            db_connection.close()
            db_connection = None
            database_path = output_path / "listening.duckdb"
            os.replace(temp_db, database_path)
            temp_db = None
        except StageFailure as exc:
            stop_and_join_artwork()
            emitter.error(exc)
            return 2
        except Exception:
            stop_and_join_artwork()
            emitter.error(
                PipelineError(
                    "staged_database_invalid",
                    "The staged listening database could not be written or validated.",
                    traceback.format_exc(),
                    phase="build",
                    stage="staged_database",
                    recoverable=False,
                )
            )
            return 2
        emitter.log(
            "info",
            "staged_database",
            "Staged listening database written, checkpointed, and validated.",
        )
        emit_build_progress(0.95, "build steps", 4)

        if distinct_songs_count is None:
            distinct_songs_count = 0
        summary = _completion_summary(
            stats=completion_stats,
            distinct_songs=distinct_songs_count,
            skipped_stages=skipped_stages,
        )
        emitter.phase("ready")
        emitter.progress(
            "ready",
            "complete",
            1.0,
            1.0,
            metric={
                "label": "stages complete",
                "value": total_stages,
                "total": total_stages,
            },
            force=True,
        )
        emitter.complete(summary)
        return 0
    except PipelineError as error:
        stop_and_join_artwork()
        emitter.error(error)
        return 2
    except Exception:
        stop_and_join_artwork()
        emitter.error(
            PipelineError(
                "import_failed",
                "The import could not be completed.",
                traceback.format_exc(),
                phase="prepare",
                stage="preflight",
                recoverable=True,
            )
        )
        return 2
    finally:
        stop_and_join_artwork()
        if db_connection is not None:
            try:
                db_connection.close()
            except Exception:
                pass
            db_connection = None
        # Earlier successful runs own listening.duckdb until the atomic replace.
        _cleanup_temp_db(temp_db)
        if temp_extract is not None:
            shutil.rmtree(temp_extract, ignore_errors=True)
        emitter.close()


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Unified single-process Apple Music import pipeline with JSONL "
            "progress and v2 staged DuckDB tables and views."
        )
    )
    parser.add_argument("--input", required=True, help="Extracted export folder or export .zip archive")
    parser.add_argument("--input-part", action="append", default=[], help="Additional export ZIP")
    parser.add_argument(
        "--output-dir",
        required=True,
        help="Unpublished staged generation directory",
    )
    parser.add_argument(
        "--snapshot-id",
        default=None,
        metavar="UUID",
        help="Snapshot generation identifier written to metadata.snapshot_id (default: random UUID4)",
    )
    parser.add_argument("--music-library", default=None, metavar="PATH")
    parser.add_argument("--itunes-cache", default=None, metavar="PATH")
    parser.add_argument(
        "--artwork-dir",
        default=None,
        metavar="PATH",
        help=(
            "Optional root directory for local artwork extraction "
            "(extracts library, playlist, and artist artwork in-process)"
        ),
    )
    parser.add_argument(
        "--progress-jsonl",
        default=None,
        metavar="PATH|-",
        help="Write compact v1 JSONL progress events to PATH or '-' for stdout",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    return run_pipeline(
        input_path=args.input,
        additional_inputs=args.input_part,
        output_dir=args.output_dir,
        snapshot_id=args.snapshot_id,
        music_library=args.music_library,
        itunes_cache=args.itunes_cache,
        artwork_dir=args.artwork_dir,
        progress_jsonl=args.progress_jsonl,
    )


if __name__ == "__main__":
    raise SystemExit(main())
