"""Declarative registry for the single-process import pipeline.

Every stage is declared exactly once below.  Re-enabling a WIP stage later only
requires changing its ``tier`` from ``"wip"`` to ``"core"``; the orchestrator,
JSONL plan/progress events, and staged DuckDB writers are all driven from this
registry.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Iterable, Sequence

SCHEMA_VERSION = 1
CORE_PROFILE = "core"
FULL_PROFILE = "full"
PROFILES = (CORE_PROFILE, FULL_PROFILE)

PHASES = ("prepare", "read", "merge", "build")
PHASE_COPY: dict[str, tuple[str, str]] = {
    "prepare": ("Preparing import", "Inspecting export files and caches"),
    "read": ("Reading listening history", "Scanning play activity and library tracks"),
    "merge": ("Merging metadata", "Combining library, listening and report data"),
    "build": ("Building dashboard", "Writing reports and the listening database"),
    "ready": ("Ready", "Import complete"),
}

# Canonical display order for disabled WIP stage ids in completion summaries.
WIP_SUMMARY_ORDER = (
    "eras",
    "replay",
    "insights",
    "statistics",
    "song_behavior",
    "topography",
    "discovery",
)


@dataclass(frozen=True)
class Stage:
    id: str
    phase: str
    title: str
    tier: str = "core"
    depends_on: tuple[str, ...] = ()
    outputs: tuple[str, ...] = ()
    duckdb_writer: str | None = None
    optional: bool = False
    requires_ml: bool = False

    @property
    def enabled_by_default(self) -> bool:
        return self.tier == "core"

    def plan_entry(self, enabled: bool) -> dict[str, object]:
        return {
            "id": self.id,
            "phase": self.phase,
            "title": self.title,
            "tier": self.tier,
            "optional": self.optional,
            "enabled": enabled,
        }


# Execution order follows non-decreasing phases (prepare -> read -> merge ->
# build).  ``library_insights`` is optional and still runs in the core profile.
STAGES: tuple[Stage, ...] = (
    Stage(
        id="preflight",
        phase="prepare",
        title="Checking export files",
        tier="core",
        outputs=(),
    ),
    Stage(
        id="reconcile",
        phase="read",
        title="Reconciling listening history",
        tier="core",
        depends_on=("preflight",),
        outputs=(
            "dashboard.json",
            "days.json",
            "dashboard-report.json",
            "listening.duckdb",
            "reconciliation.json",
        ),
    ),
    Stage(
        id="songs",
        phase="read",
        title="Songs",
        tier="core",
        depends_on=("reconcile",),
        outputs=("songs.json",),
        duckdb_writer="songs",
    ),
    Stage(
        id="replay",
        phase="read",
        title="Replay archive",
        tier="wip",
        depends_on=("preflight",),
        outputs=("replay.json",),
        duckdb_writer="replay",
    ),
    Stage(
        id="statistics",
        phase="read",
        title="Statistics",
        tier="wip",
        depends_on=("preflight",),
        outputs=("statistics.json",),
    ),
    Stage(
        id="topography",
        phase="read",
        title="Listening topography (optional)",
        tier="wip",
        depends_on=("preflight",),
        outputs=("topography.json",),
        optional=True,
    ),
    Stage(
        id="library_insights",
        phase="merge",
        title="Library insights (optional)",
        tier="core",
        depends_on=("preflight",),
        outputs=("library_insights.json",),
        duckdb_writer="library",
        optional=True,
    ),
    Stage(
        id="insights",
        phase="merge",
        title="Insights",
        tier="wip",
        depends_on=("replay",),
        outputs=("insights.json",),
    ),
    Stage(
        id="song_behavior",
        phase="merge",
        title="Song behavior",
        tier="wip",
        depends_on=("songs",),
        outputs=("song_behavior.json",),
    ),
    Stage(
        id="eras",
        phase="build",
        title="Listening eras",
        tier="wip",
        depends_on=("preflight",),
        outputs=("eras.json", "eras.md"),
        duckdb_writer="eras",
    ),
    Stage(
        id="discovery",
        phase="build",
        title="Discovery (optional)",
        tier="wip",
        depends_on=("preflight",),
        outputs=("discovery.json",),
        optional=True,
        requires_ml=True,
    ),
)

STAGE_BY_ID: dict[str, Stage] = {stage.id: stage for stage in STAGES}
STAGE_INDEX: dict[str, int] = {stage.id: index for index, stage in enumerate(STAGES)}


class UnknownStageError(ValueError):
    """Raised when an explicit --enable-stage id is not in the registry."""


def enabled_stage_ids(
    profile: str = CORE_PROFILE,
    enable_stages: Iterable[str] = (),
) -> tuple[str, ...]:
    if profile not in PROFILES:
        raise ValueError(f"Unknown profile: {profile}")
    extra: set[str] = set()
    for stage_id in enable_stages:
        if stage_id not in STAGE_BY_ID:
            raise UnknownStageError(f"Unknown stage: {stage_id}")
        extra.add(stage_id)
    enabled: list[str] = []
    for stage in STAGES:
        if profile == FULL_PROFILE or stage.enabled_by_default or stage.id in extra:
            enabled.append(stage.id)
    return tuple(enabled)


def resolve_stages(
    profile: str = CORE_PROFILE,
    enable_stages: Iterable[str] = (),
) -> tuple[Stage, ...]:
    ids = enabled_stage_ids(profile, enable_stages)
    return tuple(STAGE_BY_ID[stage_id] for stage_id in ids)


def disabled_wip_ids(enabled_ids: Sequence[str]) -> list[str]:
    enabled = set(enabled_ids)
    return [
        stage.id
        for stage in sorted(
            (STAGE_BY_ID[name] for name in WIP_SUMMARY_ORDER if name in STAGE_BY_ID),
            key=lambda stage: WIP_SUMMARY_ORDER.index(stage.id),
        )
        if stage.tier == "wip" and stage.id not in enabled
    ]


def plan_stages(profile: str, enable_stages: Iterable[str] = ()) -> list[dict[str, object]]:
    enabled = set(enabled_stage_ids(profile, enable_stages))
    return [stage.plan_entry(stage.id in enabled) for stage in STAGES]


__all__ = [
    "CORE_PROFILE",
    "FULL_PROFILE",
    "PHASE_COPY",
    "PHASES",
    "PROFILES",
    "SCHEMA_VERSION",
    "STAGES",
    "STAGE_BY_ID",
    "STAGE_INDEX",
    "Stage",
    "UnknownStageError",
    "WIP_SUMMARY_ORDER",
    "disabled_wip_ids",
    "enabled_stage_ids",
    "plan_stages",
    "resolve_stages",
]
