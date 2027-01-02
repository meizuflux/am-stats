# AGENTS.md

Guidance for coding agents and Orca orchestration workers in `am-stats`.

## Repository

- **Layout:** `macos/Sources/ListeningHistory/` (Swift/AppKit + Metal macOS app), `macos/MusicLibraryBridge/` (local artwork bridge), `analysis/amstats/` (offline Python 3.13 pipeline via `uv`), `macos/Tests/`, and `analysis/tests/`.
- **Gitignore:** Keep `temp/`, `.worktrees/`, and `analysis/local/` gitignored.
- **Commands:**
  - Focused tests: `env PYTHONPATH=analysis uv run --project analysis --extra ml python -m pytest <path>` (or `python -m unittest <module>`) or `swift test --package-path macos --filter <TestName>`
  - Suites: `just test-python` (core `amstats`), `just test-python-experiments`, `just test-swift-core` (fast core, no AppKit UI/perf), `just test-swift-ui` (AppKit UI/navigation/perf), `just test-swift` (full), `just test-bridge`; cap Swift workers with `SWIFT_TEST_WORKERS`
  - Gates: `just check-core` (fast pre-1.0 gate), `just check` (full integration gate)

## Pre-1.0 standards

Pre-1.0 product iteration — optimize for velocity and correctness, not release hardening or back-compat.

- **Strict:**
  - **Offline-by-default:** Keep pipelines offline (`UV_OFFLINE=1`); gate live network behind explicit opt-in.
  - **Metric honesty:** Preserve `nil` vs. `0` coverage, millisecond conservation, and no inferred plays from durations.
  - **Crash-safe publication:** Keep immutable `snapshots/<UUID>/` folders and atomic `current.json` swaps (temp + rename).
- **Deferred (do not add or expand):**
  - **Tamper forensics:** No SHA-256 manifest digests, `lstat`/inode/device/nlink/mtime checks, strict sibling rejection, or double-`fstat`/dir-`fsync` loops.
  - **Cache hashing:** No full-file SHA-256 or `code_fingerprint` disk caches; use `(size, mtime)` + refresh flags, or skip caching.
  - **Local key hashing:** Content-hash image filenames are fine; no new cross-language SHA-256 key-hashing layers for `analysis/local/`.
  - **Read-path checks & legacy parity:** Trust `listening.duckdb` on read (beyond `schema_version` and SQL errors); target DuckDB + current manifest only (no legacy JSON fallbacks or v1/v2 manifests for new work).
  - **Brittle UI tests:** Keep math, SQL, reconciliation, and coverage tests thorough; keep evolving-UI tests to concise behavior/navigation/smoke checks.
  - **UI implementation:** Prefer pure SwiftUI (hosted in a single `NSHostingController`) for new or reworked onboarding, import, and settings screens; reserve AppKit + Metal for charts, calendar heatmaps, and high-row lists.
  - **Internal back-compat shims:** Change internal signatures, helper APIs, and local UserDefaults/cache formats directly and update callers instead of keeping parallel overloads or legacy decoders.
  - **Process & signal hardening:** Prefer simple structural cleanup (e.g., staging temp files inside the unpublished generation directory) over custom signal handlers, grandchild-reaping timers, DoS line-buffer caps, or subprocess stress tests — and re-filter reviewer findings through this pre-1.0 bar before implementing them.

## Testing & command safety

- **Builds & tests:** Default to incremental debug builds and focused tests; reserve release builds for packaging or explicit requests. Syntax-only checks (`swiftc -parse`, `py_compile`) do not count as verification. Run `just check` once at integration gates, not concurrently per worktree.
- **Regression tests:** New regression tests must fail before the fix and pass after; never hide or edit unowned failing tests—report them as blockers.
- **Resource & launch hygiene:** Batch edits before testing, timeout long commands, and skip `just dev`, repeated launches, or captures during routine implementation.
- **Swift build hygiene:** Before the first Swift build in a worktree, check that `macos/Vendor/DuckDBLocal/Cduckdb.xcframework` exists. It is git-ignored; Orca copies it from the main checkout via `.worktreeinclude`, so if it is missing, copy it from there (or run `just duckdb-build` in the main checkout). Without it, `Package.swift` silently compiles DuckDB from source (hundreds of C++ targets, 4–5 GB RAM, most cores). Fresh worktrees still have cold `macos/.build` caches for the app and tests. If you add the binary after a build has already run, run `swift build --build-tests --package-path macos --manifest-cache none` once; otherwise SwiftPM keeps its cached manifest and the debug source build, which makes database tests 10–20× slower. Never run cold Swift builds in multiple worktrees concurrently, or alongside `just dev`. Use `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` so agents and `just dev` share one toolchain (bare `swift` defaults to CommandLineTools), cap parallelism with `swift test -j <n>` when needed, avoid short timeouts that abort and retry cold builds, and kill any leftover build process if a test command is aborted.
