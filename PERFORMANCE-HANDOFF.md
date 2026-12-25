# Performance handoff

Performance pass on `am-stats` (Dec 25, 2026). Scope owned by the performance
orchestrator: synthetic benchmarks, data loading/indexes/caches and import
latency measurement. UI, views, controllers, navigation, rendering and
`UI-PLAN.md` are owned by Helium and were not edited here. No staging, commits,
visible app launches, `just dev`, private listening data or real export reads
were used. Swift build windows were coordinated with Helium by message, and
only focused/opt-in tests were run.

All measurements below use generated synthetic fixtures and print aggregate
timings/memory only. Before/after rows will be filled in as work lands;
baseline is marked **before** (current working tree at start, including
Helium's existing uncommitted `MusicDetailIndex` normalization work).

## Environment and methodology

- Host: macOS arm64 (Apple Silicon), Xcode Swift 6 toolchain, DEBUG Swift test
  build (`swift test --package-path macos --filter ...`).
- Swift data-layer harness: `macos/Tests/ListeningHistoryTests/DataPerformanceBenchmarkTests.swift`
  (compiled only with `-Xswiftc -DAM_STATS_BENCHMARKS`, matching `PerformanceBenchmarkTests`,
  and skipped unless `AM_STATS_DATA_PERF=1`; excluded from the normal Swift
  suite). Synthetic
  fixture: 1500 days, 135,000 dashboard rows, 320 artists, 24 genres,
  8,000 songs x 8 months, 600 albums, 1500 days x 8 day-detail rows. File sizes:
  `dashboard.json=11169KB`, `songs.json=4538KB`, `days.json=1505KB`.
- Timings are median of 3–5 trials in the same process; memory is
  `phys_footprint` and RSS from `task_info`. Cold cache loads clear the cache
  before the timed span; warm loads hit the single-entry cache.
- Python import benchmark: deterministic synthetic export from
  `amstats.storage.demo` (`scale=demo`, 13,847 play-activity rows, 5,878 daily
  rows, 146 distinct songs, 34 artists, 16 genres) run through the exact
  stages in `ImportService.commands` with isolated temp data dirs and isolated
  `AM_STATS_EXPORT_CACHE` / `AM_STATS_EVENT_CACHE` roots; per-stage wall time
  and child max RSS via `posix_spawn` + `wait4`. No real `analysis/local` or
  `temp/` input was read or modified.
- Wall/peak memory watched during runs; swap stayed flat at 1441.81 MB used.
- Reusable measurement command: `env PYTHONPATH=analysis analysis/.venv/bin/python
  analysis/benchmarks/import_latency.py` (generates its own synthetic export
  and isolated caches; prints aggregate stage timings and checks cold/warm
  output byte parity). Repeated baseline run: cold 2830.0 ms, warm 2616.4 ms,
  1.08x, outputs identical.
- Coordination note: HEAD moved to `286483f` (external commit at 01:53, not
  made by this perf pass) while baseline work was running; baseline numbers
  correspond to that working-tree state. No staging or commits were performed
  by this pass.

## Baseline measurements (**before**)

### Swift data layer (debug build, synthetic 135k rows / 8k songs / 12k day rows)

| Benchmark | Median | Spread / notes |
|---|---:|---|
| `store_load_cold` | 269.34 ms | [269.40, 267.36, 269.34] |
| `songs_decode_only` | 80.36 ms | split run before wave 3 |
| `songs_normalize_only` | 106.11 ms | split run before wave 3 |
| `songs_prepared_build_only` | 157.18 ms | [157.18, 154.78, 159.47]; 179.92 ms in split run |
| `songs_index_build_only` | 61.23 ms | [61.23, 61.41, 60.94] |
| `songs_index_empty_plays` | 0.74 ms | direct index empty query |
| `songs_load_cold` | 257.00 ms | [259.01, 255.82, 257.00] 3 trials |
| `songs_load_warm` | 0.06 ms | cache hit |
| `songs_results_empty_plays/time/skips` | 0.00 ms | pre-sorted array reuse |
| `songs_search_keystrokes` (7 queries) | 28.75 ms | ~4.1 ms/query |
| `songs_search_broad` | 5.18 ms | query `track 0` |
| `detail_index_build_only` | 281.78 ms | [293.72, 281.78, 280.35] |
| `detail_index_load_cold` | 518.43 ms | [524.62, 518.04, 518.43] 3 trials |
| `detail_index_load_warm` | 0.03 ms | cache hit |
| `artist_browse_entries` | 1.42 ms | per call |
| `album_browse_entries` | 5.11 ms | per call |
| `artist_pages_100` | 3.07 ms | 100 pages |
| `album_pages_100` | 8.02 ms | 100 pages |
| `song_pages_100` | 0.78 ms | 100 pages |
| `artist_browse_cycle_cold` | 552.16 ms | index load + entries + 12 pages |
| `artist_browse_cycle_warm` | 2.04 ms | warm cache |
| `song_browse_cycle_cold` | 275.65 ms | load + results + search |
| `song_browse_cycle_warm` | 7.35 ms | warm cache + search |

Retained memory after repeated alternating snapshot loads through single-entry
`SongExplorerLoadCache` and `MusicDetailIndexCache` (8 cycles): phys_footprint
rose once from 132.14 MB to 154.56 MB (cycle 1), 172.19 MB (cycle 2), 172–175.67
MB (cycles 3–8), then stayed flat at 175.67 MB through cycles 6–8 and after
cache clear; RSS plateaued at ~293.47 MB. No linear growth in later cycles;
allocator held freed pages after clear. Weak-store release check had a harness
lifetime bug in the first run (fixed for rerun; no product leak shown by memory
plateau).

### Python import latency (synthetic `scale=demo` export, isolated caches)

| Stage | Cold | Warm (new generation path) | Same-path cache-hit probe |
|---|---:|---:|---:|
| dashboard (reconcile + days) | 328.8 ms | 341.1 ms | not cached |
| replay | 142.1 ms | 137.1 ms | 56.3 ms |
| insights | 74.7 ms | 73.9 ms | 57.8 ms |
| statistics | 92.5 ms | 92.0 ms | 58.1 ms |
| songs | 70.6 ms | 70.1 ms | 60.0 ms |
| song_behavior | 155.7 ms | 149.8 ms | not cached |
| eras | 1672.4 ms | 1500.6 ms | 69.7 ms |
| library_insights | 144.6 ms | 144.7 ms | not cached |
| topography | 87.1 ms | 84.8 ms | not cached |
| discovery | 279.3 ms | 245.1 ms | 177.0 ms |
| **Total** | **3047.9 ms** | **2839.2 ms** | ~sum of hits |

Evidence of the warm-import cache bug: export-cache keys in the cached modules
include destination paths (`output` / `output_prefix` in `compute_key`
options). Every import publishes to a new `<data-dir>/snapshots/<UUID>/`
directory, so warm imports miss and duplicate identical cache entries per
generation path. The same-path probe above runs each cached module with the
same output path and demonstrates the available hit latency. Peak RSS per
child stage ranged 24–69 MB; cold vs warm outputs except the private
reconciliation overlay were byte-identical. `AM_STATS_EXPORT_CACHE` entries
created: two duplicate entries per cached component for the same source
content (cold path vs warm path).

## Implementation and verification

Work is dispatched as bounded sequential DeepSeek implementer subagents with
disjoint ownership. Swift builds are run by the orchestrator only, after
coordinating with Helium; Python-only subagent runs its own focused Python
tests. No subagent stages or commits.

### Wave 1 · `MusicDetailIndex` data-layer optimization (DeepSeek)

Files: `macos/Sources/ListeningHistory/Features/MusicDetail/MusicDetailIndex.swift`
(+116/-52) and new
`macos/Tests/ListeningHistoryTests/MusicDetailPerformanceRegressionTests.swift`.
Changes: array-indexed activity accumulation mapped once to normalized artist
keys; init-local caches for repeated identity/display folding; precomputed
artist and album browse arrays; precomputed album representative songs reused
by browse rows and `albumLink(for:)`. Outputs/order preserved.

Verification: `swift test --filter 'DataPerformanceBenchmarkTests|MusicDetailIndexTests|MusicDetailPerformanceRegressionTests'`
with `AM_STATS_DATA_PERF=1`: 21 tests, 0 failures (includes 14 existing
`MusicDetailIndexTests` + 5 new regression tests + 2 benchmark/retention tests).

Debug-build measurements (same fixture; note run-to-run debug variance ~10%,
which is why small deltas are not claimed as wins):

| Benchmark | Before | After wave 1 |
|---|---:|---:|
| `detail_index_build_only` | 281.78 ms | 220.88 ms (-21.6%) |
| `detail_index_load_cold` | 518.43 ms | 497.77 ms (-4.0%) |
| `detail_index_load_warm` | 0.03 ms | 0.03 ms |
| `artist_browse_entries` | 1.42 ms | 0.00 ms (precomputed) |
| `album_browse_entries` | 5.11 ms | 0.04 ms (precomputed) |
| `artist_pages_100` | 3.07 ms | 1.79 ms |
| `album_pages_100` | 8.02 ms | 9.08 ms (small, noisy; revisit if needed) |
| `song_pages_100` | 0.78 ms | 0.90 ms |
| `artist_browse_cycle_cold` | 552.16 ms | 499.07 ms (-9.6%) |
| `artist_browse_cycle_warm` | 2.04 ms | 0.27 ms (-86.8%) |

Additional baseline splits captured in the same run: `songs_decode_only`
80.36 ms, `songs_normalize_only` 106.11 ms, `songs_prepared_build_only`
179.92 ms, `songs_index_build_only` 72.57 ms, direct index empty query
`songs_index_empty_plays` 0.74 ms. This shows the pre-sorted prepared array is
cheap to build (~2 ms) and should be kept, while songs normalization/index are
the real song-load targets for the next wave.

Retained-memory baseline evidence (`testSyntheticDataCacheRetentionBounds`,
synthetic only):
- `DashboardSectionLoader.discoveryCache`: 24 distinct source paths -> 24
  retained entries; phys_footprint grew 6.34 -> 14.72 MB across 24 small
  600-track synthetic archives (linear, unbounded).
- `ErasReplayCache.erasByKey`: 24 distinct sources -> 24 retained entries.
- `ErasReplayCache.replayBySourcePath`: 24 distinct sources -> 24 retained
  entries.
- Single-entry `SongExplorerLoadCache` + `MusicDetailIndexCache` alternating
  8 snapshots: plateaued at 187.97 MB phys / 300.91 MB RSS from cycle 5 on;
  `weak_store_released=true` after harness lifetime fix (caches do not retain
  `DashboardStore`); no linear growth in later cycles. Allocator keeps freed
  pages after cache clear (187.97 MB).

Unbounded discovery/eras/replay caches are queued for a bounded-cache wave.

### Wave 2 · Python export-cache path independence (DeepSeek)

Files: `analysis/amstats/reports/eras.py`, `analysis/amstats/reports/replay.py`,
`analysis/amstats/metrics/statistics_export.py`,
`analysis/amstats/metrics/song_explorer.py`; new test
`analysis/tests/test_export_cache_paths.py`.

Changes: destination-only options (`output` / `output_prefix`) removed from
`compute_key` in these four modules while retaining input paths, content
fingerprints and all output-affecting options. Cache-hit stdout rewrites the
current destination path for `replay` (`output: ...`) and `eras`
(`wrote ... and ...`), preserving exact cold-run text/newlines.

Tests run by subagent:
`env PYTHONPATH=analysis timeout 240 analysis/.venv/bin/python -m unittest analysis.tests.test_export_cache_paths analysis.tests.test_export_cache analysis.tests.test_eras analysis.tests.test_replay analysis.tests.test_statistics_export analysis.tests.test_song_explorer`
-> 59 tests, OK (1 skipped). New module alone: 7 tests, OK.

Post-wave import benchmark (same synthetic export, isolated caches; cold into
new generation path, warm into another new generation path; zero output
mismatches):

| Stage | Before cold | Before warm | After cold | After warm |
|---|---:|---:|---:|---:|
| dashboard | 328.8 ms | 341.1 ms | 349.3 ms | 348.2 ms |
| replay | 142.1 ms | 137.1 ms | 136.4 ms | 34.2 ms |
| insights | 74.7 ms | 73.9 ms | 73.1 ms | 72.9 ms |
| statistics | 92.5 ms | 92.0 ms | 92.8 ms | 35.7 ms |
| songs | 70.6 ms | 70.1 ms | 71.2 ms | 36.4 ms |
| song_behavior | 155.7 ms | 149.8 ms | 157.0 ms | 156.4 ms |
| eras | 1672.4 ms | 1500.6 ms | 1687.4 ms | 45.4 ms |
| library_insights | 144.6 ms | 144.7 ms | 146.3 ms | 142.4 ms |
| topography | 87.1 ms | 84.8 ms | 84.9 ms | 84.9 ms |
| discovery | 279.3 ms | 245.1 ms | 251.8 ms | 248.9 ms |
| **Total** | **3047.9 ms** | **2839.2 ms** | **3050.3 ms** | **1205.4 ms** |

Repeated before baseline: 2830.0 / 2616.4 ms. After wave 2: warm total
1205.4 ms (2.53x vs before cold, -54% vs before warm; 1844.9 ms saved).
Remaining warm misses: dashboard (uncached reconcile), insights, song_behavior,
library_insights, topography, discovery (next Python cache wave).

### Wave 3 · `SongsModel` normalization fast path (DeepSeek)

Files: `macos/Sources/ListeningHistory/Features/Songs/SongsModel.swift`
(+89/-25); new `macos/Tests/ListeningHistoryTests/SongsPerformanceRegressionTests.swift`.

Changes: already-sorted validated records reuse the decoded `SongRecord` and
month array (totals verified) instead of rebuilding/re-summing; duplicate-set
allocation avoided for sorted unique months; allocation-free UTF-8 clean/
non-blank text checks matching `HandoffContract.isCleanText` +
`trimmingCharacters(in: .whitespacesAndNewlines)`; byte-level `validMonth`
fast path; `SongExplorerIndex` comparators and pre-sorted prepared arrays left
intact to preserve exact localized ordering and O(1) empty-query reuse.

Measurements (debug, split the same run before vs after wave 3; no other Swift
changes in between):

| Benchmark | Before (pre-wave-3 split) | After wave 3 |
|---|---:|---:|
| `songs_decode_only` | 80.36 ms | 80.78 ms |
| `songs_normalize_only` | 106.11 ms | 18.60 ms (-82.5%) |
| `songs_prepared_build_only` | 179.92 ms | 93.20 ms (-48.2%) |
| `songs_index_build_only` | 72.57 ms | 74.68 ms |
| `songs_load_cold` | 292.68 ms | 203.29 ms (-30.5%) |
| `songs_load_warm` | 0.07 ms | 0.07 ms |
| `songs_results_empty_plays/time/skips` | 0.00 ms | 0.00 ms (preserved) |
| `songs_search_keystrokes` | 31.82 ms | 32.06 ms |
| `songs_search_broad` | 6.02 ms | 5.76 ms |
| `detail_index_load_cold` | 497.77 ms | 410.59 ms (also benefits from faster songs normalize) |
| `song_browse_cycle_cold` | 298.86 ms | 210.48 ms |
| `artist_browse_cycle_cold` | 499.07 ms | 402.43 ms |

### Wave 4 · Bounded Swift data caches (DeepSeek)

Files: `macos/Sources/ListeningHistory/Core/DashboardSectionLoader.swift`,
`macos/Sources/ListeningHistory/Core/ErasReplayCache.swift`; new
`macos/Tests/ListeningHistoryTests/DataCacheRetentionRegressionTests.swift`.

Changes: LRU cap of 4 entries for `discoveryCache`; independent LRU cap of 4 for
`erasByKey` and `replayBySourcePath`; recency updated on reads/inserts/preloads;
evictions/removals drop order tracking so values deallocate; existing
cached-nil semantics, reset/cancel/coalescing/generation/in-flight behavior
preserved. New tests cover cap, newest-hit vs oldest-eviction, cached-nil,
single/all reset, preloaded/read recency, and invalidate clearing.

Verification: combined waves 1/3/4 focused Swift run
`swift test --package-path macos --filter "DataPerformanceBenchmarkTests|SongsPerformanceRegressionTests|MusicDetailPerformanceRegressionTests|DataCacheRetentionRegressionTests|MusicDetailIndexTests|StatisticsSongCacheTests|SongExplorerTests|PerformanceCacheRegressionTests|PerfPassRegressionTests|ErasReplayCacheTests|CacheReviewRegressionTests|DayDetailCacheTests"`
with `AM_STATS_DATA_PERF=1` -> **84 executed, 2 skipped, 0 failures**
(18.9 s). The 2 skipped are existing opt-in tests in that filter.

Retention after wave 4 (`testSyntheticDataCacheRetentionBounds`, 24 distinct
synthetic sources):
- `discovery_cache_entries` max=4 (was max=24); phys_footprint 8.11 -> 9.77 MB
  (was 6.34 -> 14.72 MB), flat after the cap is reached.
- `eras_cache_entries` max=4 (was 24); `replay_cache_entries` max=4 (was 24).
- Single-entry alternating-load cycle: plateaued at 171.25 MB phys /
  295.52 MB RSS from cycle 5 on; `weak_store_released=true`; after clear flat
  (allocator retains freed pages, no linear growth).

### Known issues / follow-ups after waves 1–4

- `album_pages_100` measured 8.02 -> 8.98 ms (small/noisy; album browse entries
  are precomputed but page resolution still resolves tracks per request). Not a
  regression target; worth revisiting only with an album-page profile.
- `store_load_cold` (~269–303 ms debug for 135k rows) was measured but not
  optimized in this pass.
- `SongExplorerIndex` localized title sorting (~72 ms debug) was intentionally
  left unchanged to avoid changing locale-sensitive ordering.

### Wave 5 · Remaining import-stage cache coverage (DeepSeek)

Files: `analysis/amstats/metrics/song_behavior.py`,
`analysis/amstats/metrics/topography.py`,
`analysis/amstats/reports/library_insights.py`,
`analysis/amstats/reports/insights.py`,
`analysis/amstats/discovery/discovery.py`; new test
`analysis/tests/test_export_cache_coverage.py`.

Changes: added content-fingerprinted `export_cache` for `song_behavior`
(Daily Tracks + Play Activity inputs; keeps input/explicit play-activity options;
no output path), `topography` (Play Activity input; no output path), and
`library_insights` (all actual export inputs + `top_artists`; excludes output;
cache hit rewrites summary to current destination). Fixed path-dependent keys:
`insights` removes both per-generation replay input and output paths (replay
content fingerprint remains); `discovery` removes input/output paths while
retaining `neighbors`, `dimensions`, `max_tracks`, `seed`. Existing atomic/private
writes, cache fallback and error behavior preserved.

Tests run by subagent:
- `test_export_cache_coverage + test_song_behavior + test_topography + test_library_insights + test_insights + test_discovery + test_export_cache_paths + test_export_cache`
  -> 110 tests OK.
- `test_replay + test_eras + test_statistics_export + test_song_explorer`
  -> 47 tests OK (1 skipped).

Orchestrator full Python suite gate:
`env PYTHONPATH=analysis timeout 240 analysis/.venv/bin/python -m unittest discover -s analysis/tests`
-> **670 tests OK (1 skipped)** in 6.31s.
Privacy gate:
`env PYTHONPATH=analysis analysis/.venv/bin/python -m amstats.validation.privacy_check`
-> PASS (323 tracked files, 31 default destinations, 10 writers, 0 findings).

Import benchmark after wave 5 (same-permanent `analysis/benchmarks/import_latency.py`
synthetic export, isolated caches; cold vs warm into separate new generation
paths; output_mismatches=none):

| Stage | Before cold | Before warm | After cold | After warm |
|---|---:|---:|---:|---:|
| dashboard | 328.8 ms | 341.1 ms | 284.7 ms | 289.6 ms |
| replay | 142.1 ms | 137.1 ms | 111.7 ms | 29.5 ms |
| insights | 74.7 ms | 73.9 ms | 63.1 ms | 30.7 ms |
| statistics | 92.5 ms | 92.0 ms | 77.8 ms | 31.6 ms |
| songs | 70.6 ms | 70.1 ms | 59.8 ms | 33.0 ms |
| song_behavior | 155.7 ms | 149.8 ms | 139.8 ms | 35.1 ms |
| eras | 1672.4 ms | 1500.6 ms | 1408.4 ms | 41.5 ms |
| library_insights | 144.6 ms | 144.7 ms | 122.0 ms | 34.0 ms |
| topography | 87.1 ms | 84.8 ms | 75.2 ms | 32.5 ms |
| discovery | 279.3 ms | 245.1 ms | 211.7 ms | 133.2 ms |
| **Total** | **3047.9 ms** | **2839.2 ms** | **2554.0 ms** | **690.7 ms** |

Warm import total: **2839.2 -> 690.7 ms** (3.70x vs same-run cold; 1863.3 ms
saved; ~76% lower than baseline warm). Every previously cached/missed stage now
hits across generation paths; remaining warm time is dominated by uncached
private `reconcile` (dashboard) 289.6 ms and discovery hit (content fingerprint +
ML module import) 133.2 ms.

### Final Swift verification status

Focused perf/data suites (with `AM_STATS_DATA_PERF=1`): **84 executed, 2
skipped, 0 failures** across benchmark/retention + all changed data/index/cache
suites (see wave 4).

Full Swift suite (`swift test --package-path macos`): **608 executed, 4 skipped,
7 failures**. All 7 failures are in UI-owned files concurrently edited by
Helium (not in perf-owned files; perf-focused suites passed in the same tree):
- `MetalInsightTests.testLayoutAtEditorialWidths` line 1254 `XCTAssertFalse`
  (InsightsView layout ambiguity at viewport sizes) — 6 failures.
- `YearPeriodNavigationTests.testBackToDiscardedSongsViewReplaysQuerySortAndSelectionWhenArchiveLoads`
  line 447 `XCTUnwrap(displayedSongs.first?.id)` nil — test file was modified by
  Helium at 02:25:41 while this full suite was running. Reported to Helium as
  unowned/stale failures rather than edited/hidden. Re-run full suite after
  Helium completes UI fixes if coordination window allows.

## Files touched by this performance pass

Swift sources:
- `macos/Sources/ListeningHistory/Features/MusicDetail/MusicDetailIndex.swift`
- `macos/Sources/ListeningHistory/Features/Songs/SongsModel.swift`
- `macos/Sources/ListeningHistory/Core/DashboardSectionLoader.swift`
- `macos/Sources/ListeningHistory/Core/ErasReplayCache.swift`

Python sources:
- `analysis/amstats/reports/eras.py`, `replay.py`, `insights.py`, `library_insights.py`
- `analysis/amstats/metrics/statistics_export.py`, `song_explorer.py`,
  `song_behavior.py`, `topography.py`
- `analysis/amstats/discovery/discovery.py`

Benchmarks/tests/docs:
- `macos/Tests/ListeningHistoryTests/DataPerformanceBenchmarkTests.swift`
- `macos/Tests/ListeningHistoryTests/MusicDetailPerformanceRegressionTests.swift`
- `macos/Tests/ListeningHistoryTests/SongsPerformanceRegressionTests.swift`
- `macos/Tests/ListeningHistoryTests/DataCacheRetentionRegressionTests.swift`
- `analysis/benchmarks/import_latency.py`
- `analysis/tests/test_export_cache_paths.py`,
  `analysis/tests/test_export_cache_coverage.py`
- `PERFORMANCE-HANDOFF.md`

No staging or commits were performed. Existing uncommitted changes in
`AGENTS.md`, `PLAN.md`, `agent-evals/`, `UI-PLAN.md`, `HELIUM-HANDOFF.md` and
Helium-owned UI files were preserved untouched.

## Unresolved items / recommendations

1. **Unowned Swift full-suite failures** above require Helium/UI owner fix and a
   final full-suite rerun once UI edits settle.
2. **Warm import remaining cost**: `amstats.identity.reconcile` (dashboard +
   days) is uncached by design because it also produces the private row-keyed
   `reconciliation.json` overlay; caching that overlay would duplicate private
   metadata. Optimize reconcile internals only after profiling if cold/warm
   dashboard latency becomes a target.
3. **Input-path cache locality**: `song_behavior`, `topography`,
   `library_insights`, `replay`, `eras`, `statistics_export`, `song_explorer`
   still include the export `input` path in cache keys (normal repeat imports of
   same folder hit; copying an export to a new path misses until content-keyed
   input paths are dropped). Content fingerprints already cover file changes.
4. **Cache growth by distinct content**: export cache is content-addressed and
   has no pruning; repeated different exports accumulate cache entries on disk.
   Event cache is single-file overwritten. Not changed here.
5. **Swift debug-build measurements**: numbers are debug (`-Onone`) and show
   ~10% run-to-run noise; release numbers will be lower in absolute terms.
   Remaining hot spots not changed: `store_load_cold` (~269–303 ms debug for
   135k rows), `SongExplorerIndex` localized title sort (~72 ms debug), search
   per-keystroke scan (~5–32 ms debug for 8k songs), and album page resolution
   (`album_pages_100` 8.0–9.0 ms).
6. **Allocator retention**: single-entry caches release references (verified
   weak store + flat cycle memory), but macOS malloc keeps freed pages in RSS/
   phys_footprint after cache clear (171–188 MB in benchmark). This is allocator
   high-water retention, not continued per-load growth.
