"""Declarative registry for the single-process import pipeline."""

from __future__ import annotations

from dataclasses import dataclass

PHASES = ("prepare", "read", "merge", "build")
PHASE_COPY: dict[str, tuple[str, str]] = {
    "prepare": ("Preparing import", "Inspecting export files and caches"),
    "read": ("Reading listening history", "Scanning play activity and library tracks"),
    "merge": ("Merging metadata", "Combining library, listening and report data"),
    "build": ("Building dashboard", "Writing reports and the listening database"),
    "ready": ("Ready", "Import complete"),
}


@dataclass(frozen=True)
class Stage:
    id: str
    phase: str
    title: str
    depends_on: tuple[str, ...] = ()
    outputs: tuple[str, ...] = ()
    duckdb_writer: str | None = None
    optional: bool = False


STAGES: tuple[Stage, ...] = (
    Stage(
        id="preflight",
        phase="prepare",
        title="Checking export files",
        outputs=(),
    ),
    Stage(
        id="reconcile",
        phase="read",
        title="Building listening database",
        depends_on=("preflight",),
        outputs=("listening.duckdb",),
    ),
    Stage(
        id="songs",
        phase="read",
        title="Songs",
        depends_on=("reconcile",),
    ),
    Stage(
        id="library_insights",
        phase="merge",
        title="Library insights (optional)",
        depends_on=("preflight",),
        duckdb_writer="library",
        optional=True,
    ),
)


def plan_stages() -> list[dict[str, object]]:
    return [
        {
            "id": stage.id,
            "phase": stage.phase,
            "title": stage.title,
            "optional": stage.optional,
            "enabled": True,
        }
        for stage in STAGES
    ]


__all__ = [
    "PHASE_COPY",
    "PHASES",
    "STAGES",
    "Stage",
    "plan_stages",
]
