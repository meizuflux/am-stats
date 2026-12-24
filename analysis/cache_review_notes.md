# Independent Caching Audit, Regression Suite & Wiring Notes

**Worktree:** `meizuflux/cache-review` (baseline `41d4350`)  
**Role:** Independent reviewer and integration owner for `cacheevents`, `cachestats`, and `cachedays`  
**Constraints:** No DuckDB, no new dependencies, no edits to `DashboardWindowController.swift` / shared files / `justfile`, no changes on `master`, offline only, synthetic fixtures only, no real ML test split, no private data in git or logs.

---

## 1. Baseline Audit Findings (`41d4350`)

### A. `cacheevents` (`analysis/event_cache.py`, `analysis/ml_data.py`)

| # | Severity | Finding | Location |
|---|---|---|---|
| E1 | High | Zero persistent caching: `ml_data.load_with_source` always calls `events.load_events` (6.8–7.5 s CSV re-parse vs 137 ms `PPMISVD.fit`). | `analysis/ml_data.py:114` |
| E2 | High | Three source files affect the returned `Event` table (`TRACKS_ZIP`, `PLAY_ACTIVITY_CSV`, **and** `DAILY_TRACKS_CSV` for artist fallback). Fingerprinting only the Play Activity CSV misses attribution changes from library/daily tracks updates. | `analysis/events.py:263-279` |
| E3 | High | Code/schema drift risk: changes to `events.py`, `library.py`, `dashboard.py`, `segments.py` (or `Event` dataclass fields) change output without modifying source files. | `analysis/events.py:100-115` |
| E4 | High | **No-ML-leakage invariant:** cache must store the exact unfiltered `list[Event]` (all 14 fields) *before* `sessions.reconstruct`, `_validate_conservation`, and `ml_benchmark.split_listens`. Never store fitted state, splits, vocabularies, or future-derived labels. | `analysis/ml_data.py:114-184`, `analysis/ml_benchmark.py:115-177` |
| E5 | High | **Privacy & safety:** must use safe stdlib serialization (no `pickle`), write under ignored `analysis/local/...` (`analysis/.gitignore` ignores `/local/`), enforce `0600` file permissions atomically, and omit raw PII columns (IP, device IDs, lat/lon, account IDs). Note `Event.artist` / `Event.genre` remain private user history even though `track` / `device` are SHA-256 keys. | `analysis/.gitignore:1`, `analysis/events.py:118-137` |
| E6 | Medium | Existing unit tests monkeypatch `ml_data.events_module.load_events` with `FakeEvent` (which omits `offset_s`, `genre`, `artist`). Caching must bypass cleanly or avoid poisoning when the loader is patched or opt-out is set. | `analysis/test_ml_data.py:17-53` |
| E7 | Medium | Need explicit opt-out / refresh control and graceful fallback (never raise or print private data) on corrupt, truncated, wrong-version, or unreadable cache files. | — |

### B. `cachestats` (`StatisticsModel.swift`, `SongsModel.swift`, `StatisticsView.swift`, `SongExplorerView.swift`)

| # | Severity | Finding | Location |
|---|---|---|---|
| S1 | High | **Stale cache after atomic replacement:** Both `StatisticsLoadCache` and `SongExplorerLoadCache` key only on `(path, modifiedAt, fileSize)`. An atomic replace with the same byte length and same timestamp granularity returns stale cached data! Should include inode (`fileSystemFileNumber`) and/or content digest, plus high-resolution timestamp. | `StatisticsModel.swift:211-235`, `SongsModel.swift:134-159` |
| S2 | High | **Missing-file stale retention & race:** When a file disappears after being cached, neither cache clears its entry (`cachedKey`/`cachedArchive` or `cachedData`). Worse, concurrent detached loads can finish out of order and overwrite a newer cache entry with older data; `SongExplorerLoadCache.load` doesn't check `Task.isCancelled` before writing `cachedKey`/`cachedData`. Neither cache coalesces concurrent loads for the same URL. | `StatisticsModel.swift:225-248`, `SongsModel.swift:150-180` |
| S3 | High | **Unwired off-main path:** `StatisticsView.init` calls synchronous `SongsArchive.load(beside:)` when `loadSongsAsync == false`, and `DashboardWindowController.loadStatisticsView()` calls synchronous `StatisticsArchive.load` without `loadSongsAsync: true`. | `StatisticsView.swift:883`, `DashboardWindowController.swift:1023-1029` |
| S4 | Medium | **Double normalization:** `StatisticsView.init`, `SongExplorerView.init(archive:sourcePath:)`, and `SongExplorerPreparedData.build(from:)` re-run `normalized(...)` on already-normalized archives. | `StatisticsView.swift:871`, `SongExplorerView.swift:795`, `SongsModel.swift:97` |
| S5 | High | **Repeated `reduce` in sort comparator:** `SongRecord.totalPlays` / `totalSkips` / `totalMilliseconds` call `months.reduce(0)` on every comparator call during `O(N log N)` sort plus `localizedCaseInsensitiveCompare`. Precomputing totals and folded sort keys drops sort from 10.75 ms to ~0.94 ms (per DuckDB study report). | `SongsModel.swift:191-201`, `SongsModel.swift:314-345` |
| S6 | High | **View churn & redundant re-sort on keystrokes:** `StatisticsRankCardView.update` tears down and rebuilds up to 200 `StatisticsRankRowView` instances (with Auto Layout constraints & tracking areas) on every period switch, sort change, and keystroke. `StatisticsView.refreshRankings` also re-sorts both lists on every search keystroke instead of caching sorted arrays per `(periodKey, sort)`. | `StatisticsView.swift:796-824`, `StatisticsView.swift:1291-1292` |
| S7 | Low | Single-entry caches are already bounded to 1 archive each; ensure any future multi-path/LRU expansion stays strictly bounded. | `StatisticsModel.swift:217-218`, `SongsModel.swift:141-142` |

### C. `cachedays` (`DayDetailModel.swift`, `DayDetailView.swift`, new day cache helper)

| # | Severity | Finding | Location |
|---|---|---|---|
| D1 | High | Zero caching and zero async parsing: `DayDetailArchive.load(beside:)` synchronously reads, JSON-decodes, and validates every row of every date in `days.json` on every call. | `DayDetailModel.swift:36-67` |
| D2 | Medium | `DayDetailBuilder.build` scans all `store.entries` linearly per click and does `store.artistNames.enumerated().first { ... }` inside `artistMs.map` (`O(dayArtists × totalArtists)`). | `DayDetailModel.swift:206-295` |
| D3 | Medium | `sortedRows` calls `normalized(...)` repeatedly inside the `O(R log R)` comparator. | `DayDetailModel.swift:239-251` |
| D4 | High | Need coalesced async loading, bounded snapshot-aware reuse (LRU/cap), atomic-replacement invalidation (inode/size/mtime or hash), and request-epoch/cancellation guard so rapid day clicks never display stale summaries. | New helper |
| D5 | Medium | Preserve privacy & invariants: keep `isCleanOptionalString` (no NUL/CR/LF), keep missing titles strictly `nil` (never placeholder strings), respect artist filters including unassigned bucket, preserve attribution/reason codes, and surface `totalsMatchDashboard` mismatches faithfully. | `DayDetailModel.swift:69-72`, `DayDetailModel.swift:217-360` |
| D6 | Low | `DayDetailView.configure` removes and recreates all row subviews on every configure (capped at 15 songs / 8 artists by default, unbounded when "Show all" is expanded). | `DayDetailView.swift:525-612` |

---

## 2. Independent Regression Suites Added (This Worktree)

Both suites use **synthetic temp fixtures only** (zero user data, zero real ML test split) and run offline:

1. **`analysis/test_cache_review_regression.py`**
   - Runs baseline invariants immediately today (`events` 14-field contract, `ml_data` unfiltered-before-split & conservation, `ml_benchmark.split_listens` leakage-purge invariants).
   - Contains auto-activating `event_cache` contract checks (skipped until `analysis/event_cache.py` lands, then automatically enforced):
     - cold/warm exact `Event` parity (all 14 fields including `None` vs `False` flags),
     - invalidation on atomic replacement of **Play Activity CSV** (same byte length + preserved mtime), **Library Tracks zip**, and **Daily Tracks CSV**,
     - corruption/truncation/wrong-schema/symlink graceful fallback,
     - privacy isolation (`0600` mode, no pickle magic/module, ignored directory, no raw PII column headers/values),
     - concurrent threaded cold/warm loads (zero torn reads, no stray temp files),
     - opt-out/refresh API and `ml_data` monkeypatch safety.
2. **`macos/Tests/ListeningHistoryTests/CacheReviewRegressionTests.swift`**
   - Runs baseline parity & invariant checks today (always green on `41d4350`):
     - `StatisticsArchive.loadPrepared` / `SongsArchive.loadPrepared` cold/warm parity & missing/invalid fallback,
     - `DayDetailArchive` strict validation (NUL/CR/LF rejection, `milliseconds > 0`, valid ISO dates, `nil` missing titles preserved),
     - `DayDetailBuilder` artist/unassigned filtering, daily total parity (`totalsMatchDashboard`), and mismatch detection,
     - `SongsPresentation` deterministic sort tie-breaks & `SongExplorerIndex` diacritic/case/width folding.
   - Strict regression checks gated by `AM_STATS_STRICT_CACHE_REVIEW=1` (proven to detect baseline bugs S1/S2 today; must pass 100% after `cachestats` & `cachedays` merge):
     - same-size, preserved-mtime atomic replacement invalidation for `StatisticsLoadCache` & `SongExplorerLoadCache`,
     - missing file after warm load does not retain stale entry when recreated with matching metadata,
     - concurrent load coalescing & cancellation safety (no stale overwrite).

### Running the checks

```fish
# Python (synthetic only)
uv run --project analysis --extra ml python analysis/test_cache_review_regression.py

# Swift default (baseline green)
set -gx DEVELOPER_DIR /Applications/Xcode.app/Contents/Developer
swift test --package-path macos --filter CacheReviewRegressionTests

# Swift strict mode (exposes baseline S1/S2 defects; must be green post-merge)
set -gx DEVELOPER_DIR /Applications/Xcode.app/Contents/Developer
env AM_STATS_STRICT_CACHE_REVIEW=1 swift test --package-path macos --filter CacheReviewRegressionTests
```

---

## 3. Exact Wiring Needed (Not Edited Here)

Do **not** edit `DashboardWindowController.swift`, shared files, or `justfile` inside worker branches. Once all three worker branches are integrated and reviewed, wire them as follows:

### 1. `macos/Sources/ListeningHistory/DashboardWindowController.swift`
- **Statistics tab reuse & async loading (`loadStatisticsView()`, currently line ~1023):**
  - Replace unconditional `for view in host.subviews { view.removeFromSuperview() }` + synchronous `StatisticsArchive.load` + synchronous `StatisticsView(archive:sourcePath:)` with:
    1. Keep/reuse `statisticsView` when `store.sourcePath` and file version token match.
    2. Track a monotonic `statisticsLoadGeneration: Int` and an in-flight `Task<Void, Never>?` (`statisticsLoadTask`). Cancel previous task on re-entry or tab switch (`statisticsView?.cancelPendingLoads()`).
    3. Load off-main via `await StatisticsArchive.loadPrepared(beside: sourcePath)` and `await SongsArchive.loadPrepared(beside: sourcePath)` (or instantiate `StatisticsView(archive:sourcePath:loadSongsAsync: true)` so the top card renders immediately while `SongExplorerView` loads off-main).
    4. Guard UI update on `generation == self.statisticsLoadGeneration && !Task.isCancelled`.
- **Day drilldown wiring (currently absent on `41d4350`, WIP on `master`):**
  - Keep a monotonic `dayDetailGeneration: Int` and in-flight `Task<Void, Never>?` for rapid day clicks (`dayA -> dayB -> dayC`).
  - Show immediate `DayDetailBuilder.build(..., archive: nil, isArchiveLoading: true, ...)` fallback summary while requesting the day slice from the new async day cache helper keyed by `(dashboardPath, isoDay, snapshotToken)`.
  - Guard completion on `generation == self.dayDetailGeneration && !Task.isCancelled && selectedISODay == requestedDay`.
  - Invalidate/clear day cache view state when `store.sourcePath` changes or snapshot reloads.
  - Wire `onClose`, `onStepDay`, and `onToggleArtist` directly to the controller's existing day/artist state and `render(store.snapshot)`.

### 2. `justfile` (no edits needed for `days.json`; optional ML cache flags)
- `just dashboard` (line 23) and `just run` (line 18) already pass `--days-output analysis/local/days.json`.
- After `cacheevents` lands, document its exact `--no-cache` / `--refresh-cache` CLI flags or env var for `ml_benchmark.py`, `discovery.py`, and `ml_lifecycle.py` (no new dependencies or DuckDB).

### 3. `analysis/.gitignore`
- Already contains `/local/` (line 1). Confirm `event_cache` default location sits under `analysis/local/` (never outside ignored paths).

---

## 4. Phase 2 Integration & Benchmark Checklist

When reopened with the three completed commit hashes:
1. Verify each commit is signed (`git log -1 --show-signature <hash>`) and touches only owned files (zero edits to `DashboardWindowController.swift`, shared files, `justfile`, or `master`).
2. Merge/cherry-pick into `meizuflux/cache-review` with signed commit(s) if clean; stop and escalate if any conflict touches shared files.
3. Run full targeted + independent regression suites:
   - `uv run --project analysis --extra ml python -m unittest discover -s analysis`
   - `env AM_STATS_STRICT_CACHE_REVIEW=1 swift test --package-path macos` (must pass with zero failures on S1/S2/D1–D5 checks)
   - Verify any `event_cache` tests pass and check `test_cache_review_regression.py` runs **all** checks (0 unexpected skips).
4. Run privacy & ML-leakage audit:
   - Inspect cache file permissions (`0600`), ignored path status (`git status --ignored`), zero `pickle` usage, zero raw PII columns, exact unfiltered `Event` parity before split, no fitted/split data persisted.
5. Measure before/after timings (cold & warm, median across runs, synthetic + read-only `/Users/ryan/Projects/meizuflux/am-stats/temp` using worktree-local ignored output only, aggregate numbers only — never print titles/artists/IDs):
   - Python: `ml_data.load_with_source` cold build vs warm reload vs baseline CSV parse; peak RSS; cache byte size.
   - Swift `-O`: `Statistics` / `SongExplorer` prepare, sort, search; `DayDetail` cold first-day vs warm repeat-day vs filtered click; bounded cache memory under repeated distinct days/snapshots.
6. Confirm clean `git status`, no untracked/private files, no push, no edits on `master`.
