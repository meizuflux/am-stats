"""Declarative registry for the single-process import pipeline."""

from __future__ import annotations

from dataclasses import dataclass

SCHEMA_VERSION = 2
CORE_PROFILE = "core"
PROFILES = (CORE_PROFILE,)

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
    tier: str = "core"
    depends_on: tuple[str, ...] = ()
    outputs: tuple[str, ...] = ()
    duckdb_writer: str | None = None
    optional: bool = False
    requires_ml: bool = False

    @property
    def enabled_by_default(self) -> bool:
        return True

    def plan_entry(self, enabled: bool) -> dict[str, object]:
        return {
            "id": self.id,
            "phase": self.phase,
            "title": self.title,
            "tier": self.tier,
            "optional": self.optional,
            "enabled": enabled,
        }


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

STAGE_BY_ID: dict[str, Stage] = {stage.id: stage for stage in STAGES}
STAGE_INDEX: dict[str, int] = {stage.id: index for index, stage in enumerate(STAGES)}


def resolve_stages() -> tuple[Stage, ...]:
    return STAGES


def disabled_wip_ids(enabled_ids: object = ()) -> list[str]:
    return []


def plan_stages() -> list[dict[str, object]]:
    return [stage.plan_entry(True) for stage in STAGES]


__all__ = [
    "CORE_PROFILE",
    "PHASE_COPY",
    "PHASES",
    "PROFILES",
    "SCHEMA_VERSION",
    "STAGES",
    "STAGE_BY_ID",
    "STAGE_INDEX",
    "Stage",
    "disabled_wip_ids",
    "plan_stages",
    "resolve_stages",
]
