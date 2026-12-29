# Overview improvements

Overview should answer “What defined this period, what changed, and where can I investigate?” Keep the existing period controls, artist filter, four metrics, charts and lower genre and playlist sections. Calendar owns day exploration. The library browsers own full lists. Leave storytelling, recommendations and annual recaps to the planned Explore screens.

## Prerequisites

Completed on `master` (plus the current `Dashboard/` + `Core/` reorganization in the working tree — verify and commit that refactor first so Task 1 starts on a clean baseline):
- [x] DuckDB cutover for core snapshots and detail views (`3a328c2`) and macOS 26 / Liquid Glass surface polish (`f775ead`).
- [x] Read-only DuckDB readers unified on `ReadOnlyDatabaseHandleCache` (`Core/ListeningDatabase+Cache.swift`).
- [x] Dead WIP startup JSON preloads gated behind `!hasDatabase` (`Dashboard/DashboardPreloadCoordinator.swift`).
- [x] Value-typed `DashboardNavigationRouter` extracted (`Core/DashboardNavigationRouter.swift`, wired in `Dashboard/DashboardWindowController+Navigation.swift`).
- [x] Nullable `album_title` added to `activity_duration` (`analysis/amstats/storage/duckdb_snapshot.py`).

## Target experience

Select 30 days and an artist. See the actual archive dates, a supported comparison if available, and rankings for that selection. Choose Plays to inspect the songs behind the count. Open a song, then go Back twice. The list and Overview should each return to their previous position with the same dates, artist and keyboard focus.

## Sequence and ownership

Run in order with one UI owner. Paths below are relative to `macos/Sources/ListeningHistory`. Keep each task's tests in `macos/Tests/ListeningHistoryTests`. Start each behavior change with a failing synthetic regression test. Per `AGENTS.md` pre-1.0 standards, target `listening.duckdb` + current manifest only — do not add new legacy JSON parity branches or read-path row re-validation. Reuse the existing local sources and artwork settings.

### 1. Establish one selection for every link

Owner — `Core/HomeDatabaseModel.swift`, `Core/HomeCoveragePolicy.swift`, `Core/MusicRoute.swift`, `Dashboard/DashboardWindowController+MusicDetail.swift`, and `Features/MusicDetail/MusicDetailModels.swift`.

- Derive a navigation value from the effective Overview selection with inclusive civil dates, artist identity, source availability and requested measure. Reuse `MusicDetailScope` and `HomeCoveragePolicy`. Keep unknown artist distinct from no filter.
- Resolve dates against the imported archive. Never approximate a rolling range with whole months. Distinguish a covered zero from missing or partial data.
- Accept when All Time, a year, a month, a rolling range across New Year and an artist-filtered range resolve consistently on `listening.duckdb`.

### 2. Make metric clicks explain the numbers

Owner — `Dashboard/DashboardWindowController+Layout.swift`, `Dashboard/DashboardWindowController+Sections.swift`, `Dashboard/DashboardWindowController+Navigation.swift`, `Core/ListeningDatabase*.swift`, `Features/Songs/SongExplorerView.swift`, and `Features/MusicDetail/MusicLibraryBrowseViews.swift`.

| Entry | Destination | Ordering and source (`listening.duckdb`) |
| --- | --- | --- |
| Plays | Songs | Descending plays from `daily_song_plays` |
| Songs | Songs | Descending listening time for distinct songs from `activity_duration` |
| Artists | Artists | Descending listening time for credited artists from `activity_duration` |
| Activity bucket | Calendar | Keep the existing selected date or range |

- Use the same inclusion and coverage rules as the clicked metric. Pass a temporary filter to the destination with visible dates, artist and Clear. Ordinary sidebar visits retain their own browse state.
- Query scoped results off the main thread on demand through `ReadOnlyDatabaseHandleCache.shared` (never open raw uncached DuckDB handles and do not use short top-N rollups as the full list). If exact results are unavailable (e.g. uncovered Daily Tracks window), explain why and offer an explicitly labeled All Time link.
- Accept when song plays sum to Plays, distinct rows match Songs and Artists under their respective counting rules, and fast selection changes cannot display an earlier result.

### 3. Preserve the return journey

Owner — `Core/DashboardNavigationRouter.swift`, `Core/MusicRoute.swift`, `Dashboard/DashboardWindowController+Navigation.swift`, `Dashboard/DashboardWindowController+MusicDetail.swift`, `Features/MusicDetail/MusicDetailCoordinator.swift`, and `Features/MusicDetail/MusicNavigationModel.swift`.

- Extend `DashboardNavigationRouter` (`SectionVisit` and `BackAction` / `ForwardAction`) and `MusicOriginState` only for missing state — do not add new private history stacks to `DashboardWindowController`. Preserve year or custom dates, artist, temporary scoped browser filter, expanded ranking and query, scroll, selection and focus. Keep the destination's ordinary sort and search separate from Overview.
- Accept the target journey above plus Overview → album detail → Back and chart → Calendar → Back. Test clearing a temporary filter and navigating via the sidebar independently, with pure state-machine coverage in `DashboardNavigationRouterTests`.

### 4. Clarify rankings before shortening them

Owner — `Dashboard/HomeRankings.swift`, `Core/HomeRankingModels.swift`, `Design/HomeRankingColumn.swift`, and `Design/HomePlaylistsSection.swift`.

- Show five highlights per category. Put the actual measure beside each heading, including time when song plays are unavailable. Keep partial coverage visible and accessible. Rename the playlist link to “See all playlists” to match the sidebar.
- Row clicks open details. “See all” opens the matching DuckDB-scoped browser with the same ordering. Keep existing searchable expansion only wherever the browser cannot reproduce its results. Preserve search and keyboard coverage before retiring any path.
- Accept when the first five browser rows match the preview including ties, fallback units are correct, and no link silently broadens the selection.

### 5. Add Top Albums only where supported

Owner — `Core/ListeningDatabase*.swift`, `Core/HomeDatabaseModel.swift`, `Core/HomeRankingModels.swift`, `Dashboard/HomeRankings.swift`, and `Dashboard/DashboardWindowController+Render.swift`.

- Query `activity_duration.album_title` directly in `listening.duckdb` via `ReadOnlyDatabaseHandleCache.shared` (already populated by `analysis/amstats/storage/duckdb_snapshot.py`; do not deepen `days.json` / `MusicDetailIndex` hydration for new Overview features). Sum observed listening time inside the selection, exclude `NULL`/blank titles, distinguish same-title albums by credited artist, link via existing credited album routes, and disclose incomplete attribution. Never infer albums from song names.
- Compute off the main thread inside the existing `HomeDatabaseCoordinator` pipeline. Check source fingerprint and active selection before applying results. Keep the two-column layout when album attribution is unavailable or the snapshot predates `album_title`.
- Accept when preview times match scoped SQL totals, missing credits never become a fabricated album, and changing dates during loading never flashes stale covers or values.

### 6. Give the charts and rankings a clear reading order

Owner — `Charts/HomeCharts.swift`, `Charts/HomeChartPresentation.swift`, `Dashboard/DashboardWindowController+Layout.swift`, and `Dashboard/HomeRankings.swift`.

- Keep header → metrics → activity and rhythm → rankings → genres and playlists. Start with roughly two thirds of chart width for activity. Stack rhythm below when labels or hit targets would collide.
- Use three equal ranking columns only when titles, units and values fit. At narrower widths use a single accessible category switcher and preserve selection during resize. Avoid a new horizontal scroll area.
- Accept at the minimum supported width, a typical laptop window and a wide window. Keep tests to concise behavior, breakpoint, keyboard/accessibility and smoke checks with synthetic data.

### 7. Add one useful comparison, then verify the whole journey

Owner — `Core/HomeMetricsBuilder.swift`, `Core/HomeMetricsData.swift`, `Design/HomeMetricsRow.swift`, and `Dashboard/DashboardWindowController+Render.swift`.

- Place one optional line beneath the dates. Explain a change with a measured component, for example “You listened on 6 more days, averaging 12 fewer minutes per active day.” Compute only from comparable, fully covered DuckDB windows (`HomeCoveragePolicy`) with nonzero active days. Verify both counts are available before using this rule.
- Suppress the line for All Time, missing baselines, partial coverage, insignificant rounding differences or a sentence that only repeats a metric. Do not imply causation or fetch extra data just to fill the space.
- Accept when the line agrees with the displayed totals and disappears without a blank gap when unsupported. Review the complete navigation journey before integration.

## Verification and rollout

Land tasks 1–3 first. They improve existing journeys independently of new content. Follow with 4–6, then 7. Keep album work independent of the navigation release if attribution is insufficient.

Run the relevant focused debug tests after each batch, adding new cases to the suites below (using Xcode's `DEVELOPER_DIR` per `AGENTS.md` build hygiene). Use synthetic fixtures only.

```fish
timeout 300 env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path macos --filter 'HomeCoveragePolicyTests|HomeMetricCoverageTests|HomeDashboardReaderTests|ListeningDatabaseTests|YearPeriodNavigationTests'
timeout 300 env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path macos --filter 'DashboardNavigationRouterTests|MusicDetailNavigationTests|HomeInteractionTests|HomeRankingTests'
timeout 300 env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path macos --filter 'HomeChartPresentationTests|HomeRhythmTests|HomeLoadRecoveryTests'
```

At the integration checkpoint, review the integrated diff, perform one batched demo UI check and run `timeout 1800 just check` once. Record failures separately from unrelated baseline issues. Remove this temporary plan after integration.
