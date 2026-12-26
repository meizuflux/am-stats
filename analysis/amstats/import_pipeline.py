#!/usr/bin/env python3
"""Single-process unified import pipeline with JSONL progress and DuckDB staging.

Replaces the legacy per-report subprocess loop: every enabled stage runs in one
Python process driven by the declarative registry in ``amstats.pipeline_stages``.
Progress is emitted as compact v1 JSONL events (counts, durations, ISO dates,
and fixed enum IDs only; never personal metadata or raw paths).

The staged ``listening.duckdb`` base snapshot is built by reconciliation and
then enriched with every enabled staged report over one DuckDB connection and
transaction before a final ``CHECKPOINT``.  The calling app publishes the
generation manifest atomically afterwards.
"""

from __future__ import annotations

import argparse
import contextlib
import importlib
import importlib.util
import io
import json
import os
import re
import shutil
import stat
import sys
import tempfile
import time
import zipfile
from pathlib import Path
from typing import Any, Iterable, Mapping, Sequence

from amstats import pipeline_stages
from amstats.pipeline_stages import CORE_PROFILE

# Keep imports explicit and stdlib/lightweight where possible.
from amstats.ingestion import library  # noqa: E402

DEFAULT_PROFILE = CORE_PROFILE
PROGRESS_SCHEMA_VERSION = 1
MAX_ZIP_MEMBERS = 100_000
MAX_ZIP_TOTAL_BYTES = 8 * 1024 * 1024 * 1024
_ZIP_CHUNK_BYTES = 1024 * 1024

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

_PATH_TOKEN_RE = re.compile(r"(?<![\w])(?:~|/)[^\s,;='\"]+")
_MAX_LOG_LINES_PER_STAGE = 40


class PipelineError(Exception):
    """Expected pipeline failure carrying a privacy-safe structured code."""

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
    """Line-delimited compact UTF-8 JSON progress emitter."""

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
                    destination.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                descriptor = os.open(
                    str(destination),
                    os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_CLOEXEC,
                    0o600,
                )
                self._handle = os.fdopen(
                    descriptor, "w", encoding="utf-8", newline="\n"
                )
                self._owns_handle = True
        self._current_phase: str | None = None
        self._last_progress_at = 0.0

    def _ts_ms(self) -> int:
        return max(0, int((time.monotonic() - self.start) * 1000))

    def emit(self, event: Mapping[str, Any]) -> None:
        if self._handle is None:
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

    def close(self) -> None:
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
        if phase == self._current_phase:
            return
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
        cached: bool = False,
        force: bool = False,
    ) -> None:
        now = time.monotonic()
        if not force and now - self._last_progress_at < 0.055:
            return
        self._last_progress_at = now
        event: dict[str, Any] = {
            "type": "progress",
            "phase": phase,
            "stage": stage,
            "fraction": round(min(1.0, max(0.0, float(fraction))), 4),
            "overallFraction": round(
                min(1.0, max(0.0, float(overall_fraction))), 4
            ),
            "cached": bool(cached),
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
        cached: bool | None = None,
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
        if status == "done":
            event["cached"] = bool(cached)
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


class _Capture(io.TextIOBase):
    def __init__(self) -> None:
        self._chunks: list[str] = []

    def write(self, text: str) -> int:
        if text:
            self._chunks.append(text)
        return len(text)

    def flush(self) -> None:
        return None

    def value(self) -> str:
        return "".join(self._chunks)


def _read_progress_target(path: str | None) -> str | None:
    if path is None or not path.strip():
        return None
    return path


def _sanitize(
    text: str, private_paths: Sequence[str] = ()
) -> str:
    """Remove raw filesystem paths and control characters from log text."""
    cleaned = text.replace("\x00", " ")
    for path in sorted((p for p in private_paths if p), key=len, reverse=True):
        cleaned = cleaned.replace(path, "<path>")
    cleaned = _PATH_TOKEN_RE.sub("<path>", cleaned)
    cleaned = re.sub(r"[\r\t]+", " ", cleaned).strip()
    return cleaned


def extract_export_zip(
    archive_path: Path,
    *,
    max_members: int = MAX_ZIP_MEMBERS,
    max_total_bytes: int = MAX_ZIP_TOTAL_BYTES,
) -> Path:
    """Safely extract an export ZIP into a private 0700 temp directory.

    Guards against zip-slip paths, symlink/special members, member-count
    bombs, and declared or actual size bombs.  The caller owns cleanup.
    """
    destination = Path(tempfile.mkdtemp(prefix="amstats-export-"))
    try:
        os.chmod(destination, 0o700)
        try:
            archive = zipfile.ZipFile(archive_path)
        except (zipfile.BadZipFile, OSError, ValueError) as exc:
            raise PipelineError(
                "invalid_zip_archive",
                "The selected export archive could not be read.",
                "The file is not a valid ZIP archive or is truncated.",
            ) from None
        total_declared = 0
        names_seen: set[str] = set()
        with archive:
            infos = archive.infolist()
            if len(infos) > max_members:
                raise PipelineError(
                    "invalid_zip_archive",
                    "The selected export archive has too many entries.",
                    f"Entry limit exceeded ({len(infos)} > {max_members}).",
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
                    destination_resolved = destination.resolve()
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
                    target.mkdir(mode=0o700, parents=True, exist_ok=True)
                    continue
                key = str(relative)
                if key in names_seen:
                    raise PipelineError(
                        "invalid_zip_archive",
                        "The selected export archive contains duplicate entries.",
                    )
                names_seen.add(key)
                total_declared += max(0, int(info.file_size))
                if total_declared > max_total_bytes:
                    raise PipelineError(
                        "invalid_zip_archive",
                        "The selected export archive is too large to extract safely.",
                        "Archive expanded size limit exceeded.",
                    )
                target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                if target.is_symlink():
                    raise PipelineError(
                        "invalid_zip_archive",
                        "The selected export archive contains an unsafe path.",
                    )
                written = 0
                try:
                    with archive.open(info, "r") as source:
                        descriptor = os.open(
                            str(target),
                            os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_CLOEXEC,
                            0o600,
                        )
                        with os.fdopen(descriptor, "wb") as sink:
                            while True:
                                chunk = source.read(_ZIP_CHUNK_BYTES)
                                if not chunk:
                                    break
                                written += len(chunk)
                                if written > max_total_bytes:
                                    raise PipelineError(
                                        "invalid_zip_archive",
                                        "The selected export archive is too large to extract safely.",
                                        "Archive expanded size limit exceeded.",
                                    )
                                sink.write(chunk)
                    os.chmod(target, 0o600)
                except PipelineError:
                    raise
                except (
                    zipfile.BadZipFile,
                    OSError,
                    EOFError,
                    RuntimeError,
                    ValueError,
                    NotImplementedError,
                ) as exc:
                    raise PipelineError(
                        "invalid_zip_archive",
                        "The selected export archive could not be extracted.",
                        "The archive is malformed, encrypted, or truncated.",
                    ) from None
        return destination
    except BaseException:
        shutil.rmtree(destination, ignore_errors=True)
        raise


def inspect_export(root: Path) -> dict[str, Any]:
    """Locate the export Activity directory and report found/missing files."""
    best: tuple[tuple[int, int, int], Path, list[str]] | None = None
    if root.is_dir():
        for current, dirs, files in os.walk(root):
            dirs.sort()
            file_set = set(files)
            found = [name for name in EXPECTED_EXPORT_FILES if name in file_set]
            if not found:
                continue
            required_found = sum(1 for name in REQUIRED_EXPORT_FILES if name in file_set)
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


def _ml_available() -> bool:
    try:
        return (
            importlib.util.find_spec("numpy") is not None
            and importlib.util.find_spec("scipy") is not None
        )
    except (ImportError, ValueError):
        return False


def _emit_logs(
    emitter: ProgressEmitter,
    stage_id: str,
    output: str,
    *,
    private_paths: Sequence[str],
    level: str = "info",
) -> None:
    lines = [line for line in output.splitlines() if line.strip()]
    for line in lines[:_MAX_LOG_LINES_PER_STAGE]:
        emitter.log(level, stage_id, _sanitize(line, private_paths))


def _stage_commands(
    stage_id: str,
    input_root: Path,
    output_dir: Path,
    *,
    music_library: Path | None,
    itunes_cache: Path | None,
) -> tuple[str, list[str]] | None:
    """Return (module_name, argv) for an in-process stage module main."""
    if stage_id == "songs":
        return (
            "amstats.metrics.song_explorer.main",
            ["--input", str(input_root), "--output", str(output_dir / "songs.json")],
        )
    if stage_id == "replay":
        return (
            "amstats.reports.replay.main",
            ["--input", str(input_root), "--output", str(output_dir / "replay.json")],
        )
    if stage_id == "insights":
        return (
            "amstats.reports.insights.main",
            [
                "--input",
                str(output_dir / "replay.json"),
                "--output",
                str(output_dir / "insights.json"),
            ],
        )
    if stage_id == "statistics":
        return (
            "amstats.metrics.statistics_export.main",
            [
                "--input",
                str(input_root),
                "--output",
                str(output_dir / "statistics.json"),
                "--weekdays",
            ],
        )
    if stage_id == "song_behavior":
        return (
            "amstats.metrics.song_behavior.main",
            [
                "--input",
                str(input_root),
                "--output",
                str(output_dir / "song_behavior.json"),
            ],
        )
    if stage_id == "eras":
        return (
            "amstats.reports.eras.main",
            [
                "--input",
                str(input_root),
                "--output-prefix",
                str(output_dir / "eras"),
            ],
        )
    if stage_id == "library_insights":
        return (
            "amstats.reports.library_insights.main",
            [
                "--input",
                str(input_root),
                "--output",
                str(output_dir / "library_insights.json"),
            ],
        )
    if stage_id == "topography":
        return (
            "amstats.metrics.topography.main",
            [
                "--input",
                str(input_root),
                "--output",
                str(output_dir / "topography.json"),
            ],
        )
    if stage_id == "discovery":
        return (
            "amstats.discovery.discovery.main",
            [
                "--input",
                str(input_root),
                "--output",
                str(output_dir / "discovery.json"),
            ],
        )
    return None


def _call_module_main(dotted: str, argv: list[str]) -> int:
    module_name, function_name = dotted.rsplit(".", 1)
    module = importlib.import_module(module_name)
    function = getattr(module, function_name)
    result = function(argv)
    return int(result) if isinstance(result, int) else 0


def _remove_stage_outputs(output_dir: Path, stage: pipeline_stages.Stage) -> None:
    for name in stage.outputs:
        path = output_dir / name
        if path.is_file() or path.is_symlink():
            try:
                path.unlink()
            except OSError:
                pass


def _write_empty_songs_report(output_dir: Path) -> None:
    through = "1970-01-01"
    dashboard_path = output_dir / "dashboard.json"
    try:
        payload = json.loads(dashboard_path.read_text(encoding="utf-8"))
        if isinstance(payload.get("endDate"), str) and payload["endDate"]:
            through = payload["endDate"]
    except (OSError, ValueError, TypeError):
        pass
    report = {"schemaVersion": 1, "through": through, "songs": []}
    from amstats.storage import private_io

    private_io.write_json_atomic(output_dir / "songs.json", report)


def _write_library_staged(connection: Any, report: Mapping[str, Any]) -> None:
    from amstats.storage import duckdb_bulk, duckdb_library

    if report.get("schemaVersion") != 1:
        raise ValueError("Unsupported Library schema")
    duckdb_library.write_library(connection, report)
    connection.execute(
        "INSERT OR REPLACE INTO metadata VALUES ('library_playback_available', ?)",
        ["1" if (report.get("playlists") or {}).get("topByPlayTime") is not None else "0"],
    )
    connection.execute(
        "CREATE OR REPLACE TABLE library_stream_months "
        "(position INTEGER PRIMARY KEY, month VARCHAR NOT NULL)"
    )
    growth = (report.get("extended") or {}).get("growth") or {}
    months = (growth.get("genreStreamgraph") or {}).get("months") or []
    if months:
        duckdb_bulk.insert_rows(
            connection,
            "library_stream_months",
            [(index, str(point["month"])) for index, point in enumerate(months)],
        )


def _load_staged_items(
    output_dir: Path,
    completed_stages: Sequence[pipeline_stages.Stage],
) -> list[tuple[str, dict[str, Any], Any]]:
    from amstats.storage import (
        duckdb_eras,
        duckdb_replay,
        duckdb_songs,
    )

    items: list[tuple[str, dict[str, Any], Any]] = []
    for stage in completed_stages:
        writer_name = stage.duckdb_writer
        if not writer_name:
            continue
        if writer_name == "songs":
            path = output_dir / "songs.json"
            if not path.is_file():
                raise StageFailure(
                    stage.id,
                    stage.phase,
                    "The Songs report is missing for staged database insertion.",
                )
            report = json.loads(path.read_text(encoding="utf-8"))
            items.append((stage.id, report, duckdb_songs.write_songs))
        elif writer_name == "replay":
            path = output_dir / "replay.json"
            if not path.is_file():
                raise StageFailure(
                    stage.id,
                    stage.phase,
                    "The Replay report is missing for staged database insertion.",
                )
            report = json.loads(path.read_text(encoding="utf-8"))
            items.append((stage.id, report, duckdb_replay.write_replay))
        elif writer_name == "library":
            path = output_dir / "library_insights.json"
            if not path.is_file():
                raise StageFailure(
                    stage.id,
                    stage.phase,
                    "The Library insights report is missing for staged database insertion.",
                )
            report = json.loads(path.read_text(encoding="utf-8"))
            items.append((stage.id, report, _write_library_staged))
        elif writer_name == "eras":
            path = output_dir / "eras.json"
            if not path.is_file():
                raise StageFailure(
                    stage.id,
                    stage.phase,
                    "The Eras report is missing for staged database insertion.",
                )
            report = json.loads(path.read_text(encoding="utf-8"))
            items.append((stage.id, report, duckdb_eras.write_eras))
    return items


def _validate_staged_database(
    database: Path, items: Sequence[tuple[str, Mapping[str, Any], Any]]
) -> None:
    import duckdb

    if not database.is_file() or database.is_symlink():
        raise StageFailure(
            "reconcile",
            "read",
            "The staged listening database is missing.",
            code="staged_database_invalid",
        )
    connection = duckdb.connect(str(database), read_only=True)
    try:
        version = connection.execute(
            "SELECT value FROM metadata WHERE key = 'schema_version'"
        ).fetchone()
        if version != ("1",):
            raise ValueError("Unsupported snapshot schema")
        tables = {
            row[0]
            for row in connection.execute(
                "SELECT table_name FROM information_schema.tables "
                "WHERE table_schema = 'main'"
            ).fetchall()
        }
        for table in ("metadata", "activity_duration", "daily_song_plays"):
            if table not in tables:
                raise ValueError(f"Missing base table {table}")

        def count(table: str) -> int:
            return int(connection.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0])

        for stage_id, report, _writer in items:
            if stage_id == "songs":
                for table in ("songs_metadata", "songs_catalog", "songs_monthly"):
                    if table not in tables:
                        raise ValueError(f"Missing songs table {table}")
                songs = report.get("songs") or []
                if count("songs_metadata") != 1:
                    raise ValueError("Invalid songs metadata row")
                if count("songs_catalog") != len(songs):
                    raise ValueError("Songs catalog row mismatch")
                expected_months = sum(
                    len(song.get("months") or []) for song in songs
                )
                if count("songs_monthly") != expected_months:
                    raise ValueError("Songs monthly row mismatch")
            elif stage_id == "library_insights":
                required = (
                    "library_summary",
                    "library_playlist_summary",
                    "library_listening_summary",
                    "library_limitations",
                )
                for table in required:
                    if table not in tables:
                        raise ValueError(f"Missing library table {table}")
                row = connection.execute(
                    "SELECT tracks FROM library_summary"
                ).fetchone()
                expected_tracks = int((report.get("summary") or {}).get("tracks", 0))
                if row is None or int(row[0]) != expected_tracks:
                    raise ValueError("Library summary row mismatch")
                if "library_stream_months" not in tables:
                    raise ValueError("Missing library stream months table")
            elif stage_id == "replay":
                for table in ("replay_metadata", "replay_periods", "replay_daily"):
                    if table not in tables:
                        raise ValueError(f"Missing replay table {table}")
                periods = report.get("periods") or []
                if count("replay_metadata") != 1:
                    raise ValueError("Invalid replay metadata row")
                if count("replay_periods") != len(periods):
                    raise ValueError("Replay periods row mismatch")
                expected_daily = sum(len(p.get("daily") or []) for p in periods)
                if count("replay_daily") != expected_daily:
                    raise ValueError("Replay daily row mismatch")
            elif stage_id == "eras":
                for table in ("eras_report", "eras_primary", "eras_coverage"):
                    if table not in tables:
                        raise ValueError(f"Missing eras table {table}")
                if count("eras_report") != 1:
                    raise ValueError("Invalid eras report row")
    finally:
        connection.close()


def _stage_duckdb_reports(
    database: Path,
    items: Sequence[tuple[str, Mapping[str, Any], Any]],
) -> None:
    if not items:
        return
    import duckdb

    if not database.is_file() or database.is_symlink():
        raise StageFailure(
            "reconcile",
            "read",
            "The staged listening database is missing.",
            code="staged_database_invalid",
        )
    connection = duckdb.connect(str(database))
    try:
        version = connection.execute(
            "SELECT value FROM metadata WHERE key = 'schema_version'"
        ).fetchone()
        if version != ("1",):
            raise ValueError("Unsupported snapshot schema")
        connection.begin()
        try:
            for _stage_id, report, writer in items:
                writer(connection, report)
            connection.commit()
        except BaseException:
            try:
                connection.rollback()
            except Exception:
                pass
            raise
        connection.execute("CHECKPOINT")
    finally:
        connection.close()
    _validate_staged_database(database, items)


def _completion_summary(
    output_dir: Path,
    *,
    total_ms: int,
    skipped_stages: Sequence[str],
    disabled_wip: Sequence[str],
    cache_hits: int,
) -> dict[str, Any]:
    dashboard_payload: dict[str, Any] = {}
    try:
        dashboard_payload = json.loads(
            (output_dir / "dashboard.json").read_text(encoding="utf-8")
        )
    except (OSError, ValueError, TypeError):
        dashboard_payload = {}
    rows = dashboard_payload.get("rows") if isinstance(dashboard_payload, dict) else []
    rows = rows if isinstance(rows, list) else []
    row_dates: list[str] = []
    artists: set[str] = set()
    total_milliseconds = 0
    for row in rows:
        if not isinstance(row, dict):
            continue
        date_iso = row.get("date")
        if isinstance(date_iso, str) and date_iso:
            row_dates.append(date_iso)
        artist = row.get("artist")
        if isinstance(artist, str) and artist:
            artists.add(artist)
        milliseconds = row.get("milliseconds")
        if isinstance(milliseconds, int) and not isinstance(milliseconds, bool):
            total_milliseconds += milliseconds
    if total_milliseconds == 0 and isinstance(total_ms, int):
        total_milliseconds = total_ms

    distinct_days = len(set(row_dates))
    days_payload: dict[str, Any] = {}
    try:
        days_payload = json.loads(
            (output_dir / "days.json").read_text(encoding="utf-8")
        )
    except (OSError, ValueError, TypeError):
        days_payload = {}
    days_map = days_payload.get("days") if isinstance(days_payload, dict) else None
    if isinstance(days_map, dict):
        distinct_days = max(distinct_days, len(days_map))
        day_keys = [key for key in days_map if isinstance(key, str)]
        if day_keys:
            row_dates = day_keys

    distinct_songs = 0
    try:
        songs_payload = json.loads(
            (output_dir / "songs.json").read_text(encoding="utf-8")
        )
        songs = songs_payload.get("songs") if isinstance(songs_payload, dict) else None
        if isinstance(songs, list):
            distinct_songs = len(songs)
    except (OSError, ValueError, TypeError):
        pass

    start_date = min(row_dates) if row_dates else None
    end_date = dashboard_payload.get("endDate") if isinstance(dashboard_payload, dict) else None
    if not isinstance(end_date, str) or not end_date:
        end_date = max(row_dates) if row_dates else None
    if not isinstance(start_date, str):
        start_date = None
    if not isinstance(end_date, str):
        end_date = None
    total_hours = round(total_milliseconds / 3_600_000, 2)
    return {
        "totalMilliseconds": int(total_milliseconds),
        "totalHours": total_hours,
        "distinctArtists": len(artists),
        "distinctSongs": distinct_songs,
        "distinctDays": distinct_days,
        "startDate": start_date,
        "endDate": end_date,
        "cacheHits": int(cache_hits),
        "skippedStages": list(skipped_stages),
        "disabledWipStages": list(disabled_wip),
    }


def run_pipeline(
    *,
    input_path: str | os.PathLike[str],
    output_dir: str | os.PathLike[str],
    profile: str = DEFAULT_PROFILE,
    enable_stages: Sequence[str] = (),
    music_library: str | os.PathLike[str] | None = None,
    itunes_cache: str | os.PathLike[str] | None = None,
    progress_jsonl: str | None = None,
) -> int:
    """Run the unified import pipeline synchronously; return a process exit code."""
    start = time.monotonic()
    emitter = ProgressEmitter(_read_progress_target(progress_jsonl), start_time=start)
    temp_extract: Path | None = None
    private_paths: list[str] = []
    output_path = Path(output_dir).expanduser().resolve()
    raw_input = Path(input_path).expanduser()
    try:
        stages = pipeline_stages.resolve_stages(profile, enable_stages)
    except (ValueError, pipeline_stages.UnknownStageError) as exc:
        emitter.error(
            PipelineError(
                "invalid_configuration",
                str(exc),
                phase="prepare",
                stage="preflight",
                recoverable=True,
            )
        )
        emitter.close()
        return 2

    try:
        os.makedirs(output_path, mode=0o700, exist_ok=True)
        private_paths.extend([str(output_path), str(raw_input), str(raw_input.resolve())])
        emitter.plan(
            profile,
            list(pipeline_stages.PHASES),
            pipeline_stages.plan_stages(profile, enable_stages),
        )
        emitter.phase("prepare")

        # Resolve/validate input path, including safe ZIP extraction.
        resolved_input: Path
        if raw_input.is_dir():
            resolved_input = raw_input.resolve()
        elif raw_input.is_file():
            resolved_input = raw_input.resolve()
            if resolved_input.suffix.lower() == ".zip" or zipfile.is_zipfile(resolved_input):
                temp_extract = extract_export_zip(resolved_input)
                resolved_input = temp_extract
                private_paths.append(str(temp_extract))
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
                private_paths.append(str(music_library_path))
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
                private_paths.append(str(itunes_cache_path))

        total_stages = len(stages)
        completed: list[pipeline_stages.Stage] = []
        skipped_stages: list[str] = []
        cache_hits = 0
        activity_dir: Path | None = None
        inspection: dict[str, Any] = {}
        stage_position = 0

        for stage in stages:
            stage_position += 1
            emitter.phase(stage.phase)
            stage_started_at = time.perf_counter()
            emitter.stage(stage.id, stage.phase, "started")
            overall_base = (stage_position - 1) / max(1, total_stages)
            emitter.progress(
                stage.phase,
                stage.id,
                0.0,
                overall_base,
                metric={"label": "stages complete", "value": stage_position - 1, "total": total_stages},
                force=True,
            )

            if stage.id == "preflight":
                inspection = inspect_export(resolved_input)
                preflight_error = _preflight_error(inspection)
                if preflight_error is not None:
                    duration_ms = int((time.perf_counter() - stage_started_at) * 1000)
                    emitter.stage(
                        stage.id,
                        stage.phase,
                        "failed",
                        duration_ms=duration_ms,
                        reason_code="error",
                    )
                    emitter.error(preflight_error)
                    return 2
                activity_dir = inspection["activity_dir"]
                duration_ms = int((time.perf_counter() - stage_started_at) * 1000)
                emitter.stage(
                    stage.id, stage.phase, "done", duration_ms=duration_ms, cached=False
                )
                emitter.log(
                    "info",
                    stage.id,
                    f"Export inspection complete: {len(inspection['found'])} expected files found, "
                    f"{len(inspection['missingOptional'])} optional files missing.",
                )
                completed.append(stage)
                emitter.progress(
                    stage.phase,
                    stage.id,
                    1.0,
                    stage_position / max(1, total_stages),
                    metric={"label": "stages complete", "value": stage_position, "total": total_stages},
                    force=True,
                )
                continue

            if stage.depends_on:
                missing_deps = [
                    dep for dep in stage.depends_on if dep not in {s.id for s in completed}
                ]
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

            if stage.requires_ml and not _ml_available():
                duration_ms = int((time.perf_counter() - stage_started_at) * 1000)
                emitter.stage(
                    stage.id,
                    stage.phase,
                    "skipped",
                    duration_ms=duration_ms,
                    reason_code="ml_unavailable",
                )
                skipped_stages.append(stage.id)
                emitter.log(
                    "warn",
                    stage.id,
                    "Optional ML stage skipped because the ML dependency is unavailable.",
                )
                continue

            try:
                from amstats.storage import export_cache

                export_cache.clear_last_hit()
            except Exception:
                export_cache = None  # type: ignore[assignment]

            stage_ok = True
            cached = False
            captured_out = _Capture()
            captured_err = _Capture()
            output_text = ""
            error_text = ""

            if stage.id == "reconcile":
                from amstats.identity import reconcile as reconcile_module

                def on_progress(records_read: int) -> None:
                    if records_read <= 0:
                        return
                    fraction = min(0.95, records_read / 1_000_000.0)
                    emitter.progress(
                        stage.phase,
                        stage.id,
                        fraction,
                        overall_base + fraction / max(1, total_stages),
                        metric={
                            "label": "records read",
                            "value": int(records_read),
                        },
                    )

                try:
                    result = reconcile_module.run_reconciliation(
                        resolved_input,
                        output_path / "reconciliation.json",
                        music_library_path=music_library_path,
                        itunes_cache=itunes_cache_path,
                        dashboard_output_path=output_path / "dashboard.json",
                        days_output_path=output_path / "days.json",
                        database_output_path=output_path / "listening.duckdb",
                        progress_callback=on_progress,
                    )
                    output_text = reconcile_module.format_summary(result) + "\n"
                except (
                    reconcile_module.ReconciliationError,
                    reconcile_module.dashboard.DashboardError,
                    OSError,
                    UnicodeError,
                    ValueError,
                    TypeError,
                    KeyError,
                ) as exc:
                    stage_ok = False
                    message = str(exc) if isinstance(
                        exc,
                        (
                            reconcile_module.ReconciliationError,
                            reconcile_module.dashboard.DashboardError,
                        ),
                    ) else type(exc).__name__
                    error_text = f"{type(exc).__name__}: {message}\n"
                except Exception as exc:  # privacy-safe unexpected failure
                    stage_ok = False
                    error_text = f"{type(exc).__name__}\n"
            else:
                command = _stage_commands(
                    stage.id,
                    resolved_input,
                    output_path,
                    music_library=music_library_path,
                    itunes_cache=itunes_cache_path,
                )
                if stage.id == "songs" and activity_dir is not None and not (
                    activity_dir / DAILY_TRACKS_CSV
                ).is_file():
                    try:
                        _write_empty_songs_report(output_path)
                        output_text = "Daily Tracks file missing; wrote empty songs archive.\n"
                    except OSError as exc:
                        stage_ok = False
                        error_text = f"{type(exc).__name__}\n"
                elif command is None:
                    stage_ok = True
                else:
                    dotted, argv = command
                    try:
                        with contextlib.redirect_stdout(captured_out), contextlib.redirect_stderr(
                            captured_err
                        ):
                            exit_code = _call_module_main(dotted, argv)
                        stage_ok = exit_code == 0
                        output_text = captured_out.value()
                        error_text = captured_err.value()
                    except ImportError:
                        stage_ok = False
                        error_text = "ImportError\n"
                        if stage.requires_ml:
                            duration_ms = int((time.perf_counter() - stage_started_at) * 1000)
                            emitter.stage(
                                stage.id,
                                stage.phase,
                                "skipped",
                                duration_ms=duration_ms,
                                reason_code="ml_unavailable",
                            )
                            skipped_stages.append(stage.id)
                            emitter.log(
                                "warn",
                                stage.id,
                                "Optional ML stage skipped because the ML dependency is unavailable.",
                            )
                            continue
                    except Exception as exc:  # privacy-safe unexpected failure
                        stage_ok = False
                        error_text = f"{type(exc).__name__}\n"

            duration_ms = int((time.perf_counter() - stage_started_at) * 1000)
            if export_cache is not None:
                hit = export_cache.consume_last_hit()
                cached = bool(hit) if hit is not None else False

            if stage_ok:
                if cached:
                    cache_hits += 1
                emitter.stage(
                    stage.id,
                    stage.phase,
                    "done",
                    duration_ms=duration_ms,
                    cached=cached,
                )
                _emit_logs(
                    emitter,
                    stage.id,
                    output_text,
                    private_paths=private_paths,
                )
                completed.append(stage)
                emitter.progress(
                    stage.phase,
                    stage.id,
                    1.0,
                    stage_position / max(1, total_stages),
                    metric={
                        "label": "stages complete",
                        "value": stage_position,
                        "total": total_stages,
                    },
                    cached=cached,
                    force=True,
                )
                continue

            _remove_stage_outputs(output_path, stage)
            if stage.optional:
                reason_code = "error"
                if stage.id == "library_insights" and inspection.get("missingOptional"):
                    reason_code = "missing_optional_file"
                emitter.stage(
                    stage.id,
                    stage.phase,
                    "skipped",
                    duration_ms=duration_ms,
                    reason_code=reason_code,
                )
                skipped_stages.append(stage.id)
                err_lines = [
                    _sanitize(line, private_paths)
                    for line in error_text.splitlines()
                    if line.strip()
                ]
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
            details = _sanitize(
                "\n".join(
                    line for line in (error_text or output_text).splitlines() if line.strip()
                ),
                private_paths,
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

        # Write all enabled staged DuckDB tables over one connection/transaction.
        emitter.phase("build")
        try:
            staged_items = _load_staged_items(output_path, completed)
            _stage_duckdb_reports(output_path / "listening.duckdb", staged_items)
        except StageFailure as exc:
            emitter.error(exc)
            return 2
        except Exception as exc:
            emitter.error(
                PipelineError(
                    "staged_database_invalid",
                    "The staged listening database could not be written or validated.",
                    type(exc).__name__,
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

        summary = _completion_summary(
            output_path,
            total_ms=0,
            skipped_stages=skipped_stages,
            disabled_wip=pipeline_stages.disabled_wip_ids(
                [stage.id for stage in stages]
            ),
            cache_hits=cache_hits,
        )
        emitter.phase("ready")
        emitter.complete(summary)
        return 0
    except PipelineError as error:
        emitter.error(error)
        return 2
    except Exception as exc:  # never leak personal data in unexpected tracebacks
        emitter.error(
            PipelineError(
                "import_failed",
                "The import could not be completed.",
                type(exc).__name__,
                phase="prepare",
                stage="preflight",
                recoverable=True,
            )
        )
        return 2
    finally:
        if temp_extract is not None:
            shutil.rmtree(temp_extract, ignore_errors=True)
        emitter.close()


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Unified single-process Apple Music import pipeline with JSONL "
            "progress and bulk staged DuckDB tables."
        )
    )
    parser.add_argument("--input", required=True, help="Extracted export folder or export .zip archive")
    parser.add_argument(
        "--output-dir",
        required=True,
        help="Unpublished staged generation directory",
    )
    parser.add_argument(
        "--profile",
        choices=pipeline_stages.PROFILES,
        default=DEFAULT_PROFILE,
        help="Stage profile (default: core)",
    )
    parser.add_argument(
        "--enable-stage",
        action="append",
        default=[],
        metavar="ID",
        help="Enable an additional WIP stage by registry id (repeatable)",
    )
    parser.add_argument("--music-library", default=None, metavar="PATH")
    parser.add_argument("--itunes-cache", default=None, metavar="PATH")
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
        output_dir=args.output_dir,
        profile=args.profile,
        enable_stages=args.enable_stage,
        music_library=args.music_library,
        itunes_cache=args.itunes_cache,
        progress_jsonl=args.progress_jsonl,
    )


if __name__ == "__main__":
    raise SystemExit(main())
