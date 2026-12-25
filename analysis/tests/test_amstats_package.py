#!/usr/bin/env python3
"""Structure, laziness, wrapper, and boundary tests for ``analysis/amstats``."""

from __future__ import annotations

import ast
import importlib
import importlib.util
import subprocess
import sys
import types
import unittest
from pathlib import Path

ANALYSIS_DIR = Path(__file__).resolve().parent.parent
if str(ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(ANALYSIS_DIR))

import amstats  # noqa: E402
import experiments  # noqa: E402

EXPECTED_AMSTATS = {
    "storage": ("demo", "event_cache", "export_cache", "private_io"),
    "ingestion": (
        "catalog_metadata",
        "events",
        "itunes_metadata",
        "library",
        "music_metadata",
        "recording_sources",
        "segments",
    ),
    "identity": (
        "enrichment",
        "itunes_lookup",
        "reconcile",
        "reconcile_dashboard",
        "recording_identity",
    ),
    "metrics": (
        "cooccurrence",
        "diurnal",
        "history",
        "inference",
        "listening_cycles",
        "sessions",
        "song_behavior",
        "song_explorer",
        "statistics_export",
        "topography",
        "weekly_profile",
    ),
    "reports": (
        "dashboard",
        "eras",
        "insights",
        "library_extended",
        "library_insights",
        "local_recovery",
        "replay",
    ),
    "discovery": (
        "artwork_fallback",
        "discovery",
        "ml_contract",
        "ml_data",
        "ml_vectors",
    ),
    "validation": (
        "era_check",
        "noncatalog_audit",
        "privacy_check",
        "recording_validation",
    ),
}

EXPECTED_EXPERIMENTS = (
    "import_index",
    "ml_baselines",
    "ml_benchmark",
    "ml_lifecycle",
    "replication_audit",
)


class AmstatsPackageStructureTest(unittest.TestCase):
    def test_subpackages_and_optional_deps_stay_lazy(self) -> None:
        self.assertEqual(set(amstats.__all__), set(EXPECTED_AMSTATS))
        self.assertEqual(tuple(experiments.__all__), EXPECTED_EXPERIMENTS)
        code = (
            "import importlib, sys; "
            f"sys.path.insert(0, {str(ANALYSIS_DIR)!r}); "
            "import amstats, experiments; "
            f"[importlib.import_module('amstats.' + p) for p in {sorted(EXPECTED_AMSTATS)!r}]; "
            "loaded = [m for m in sys.modules if m in {'numpy', 'scipy'} "
            "or m.startswith(('amstats.ingestion.library', 'amstats.reports.dashboard', "
            "'amstats.discovery.discovery', 'amstats.discovery.ml_vectors', "
            "'experiments.ml_benchmark'))]; "
            "assert not loaded, f'eagerly imported: {loaded}'"
        )
        proc = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True)
        self.assertEqual(proc.returncode, 0, proc.stderr or proc.stdout)

    def test_declared_exports_resolve_to_package_files(self) -> None:
        has_ml = importlib.util.find_spec("numpy") is not None
        for subpkg, members in EXPECTED_AMSTATS.items():
            pkg = importlib.import_module(f"amstats.{subpkg}")
            self.assertEqual(tuple(pkg.__all__), tuple(sorted(members)))
            for name in members:
                path = ANALYSIS_DIR / "amstats" / subpkg / f"{name}.py"
                self.assertTrue(path.is_file(), f"missing {path}")
                if name in {"discovery", "ml_vectors"} and not has_ml:
                    continue
                mod = getattr(pkg, name)
                self.assertIsInstance(mod, types.ModuleType)
                self.assertEqual(Path(mod.__file__).resolve(), path.resolve())

        for name in EXPECTED_EXPERIMENTS:
            path = ANALYSIS_DIR / "experiments" / f"{name}.py"
            self.assertTrue(path.is_file(), f"missing {path}")
            mod = getattr(experiments, name)
            self.assertIsInstance(mod, types.ModuleType)
            self.assertEqual(Path(mod.__file__).resolve(), path.resolve())

    def test_production_package_never_imports_experiments(self) -> None:
        violations: list[str] = []
        for path in sorted((ANALYSIS_DIR / "amstats").rglob("*.py")):
            tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
            for node in ast.walk(tree):
                if isinstance(node, ast.Import):
                    for alias in node.names:
                        if alias.name == "experiments" or alias.name.startswith("experiments."):
                            violations.append(f"{path.relative_to(ANALYSIS_DIR)}:{node.lineno}: import {alias.name}")
                elif isinstance(node, ast.ImportFrom) and node.module:
                    if node.module == "experiments" or node.module.startswith("experiments."):
                        violations.append(f"{path.relative_to(ANALYSIS_DIR)}:{node.lineno}: from {node.module}")
        self.assertEqual(violations, [], "\n".join(violations))

    def test_no_bare_python_files_at_analysis_root(self) -> None:
        bare = sorted(p.name for p in ANALYSIS_DIR.glob("*.py"))
        self.assertEqual(bare, [], f"unexpected bare scripts in analysis/: {bare}")

    def test_unknown_attributes_raise_attribute_error(self) -> None:
        with self.assertRaises(AttributeError):
            getattr(amstats, "does_not_exist")
        with self.assertRaises(AttributeError):
            getattr(amstats.storage, "does_not_exist")
        with self.assertRaises(AttributeError):
            getattr(experiments, "does_not_exist")


if __name__ == "__main__":
    unittest.main()
