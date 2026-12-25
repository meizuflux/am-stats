# Listening History · December 25 design and implementation plan

The first experience should answer “What did my year sound like?” A click should answer the next question without losing the first one.

## Decisions from the walkthrough

- First import opens the latest year with eligible listening in the export, even if partial. Show the actual end date and an All Time switch. Keep the existing restore behavior for subsequent launches when valid.
- Click a song or artist to open its page. “See all” opens that period’s rankings. Back restores the exact place the user left.
- Give import and the first reveal the first substantial animation pass. Keep the detail accessible by choice. Revisit Library design later.

## First screen

    ‹  ›     Home                         [ 2026 | All Time ]    Calendar
             Through October 30

             1,502h 40m
             Monthly listening     ▁ ▂ ▅ ▃ ▆ ▄ ▇ ▅ ▆ ▃

             Top songs          See all    Top artists       See all
             01  Cover  Song · Artist      01  Portrait  Artist
             02  Cover  Song · Artist      02  Portrait  Artist
             03  Cover  Song · Artist      03  Portrait  Artist
                                           04  Portrait  Artist
             Leading genre  ›              05  Portrait  Artist

             Explore listening patterns  ›

Illustrative values only. Use one duration, one interactive time chart, visible rank and one quantity per row. Use art when available and a quiet fallback. Stack columns at narrow widths. Include a playlist highlight only with attributable playback. Otherwise link to saved playlists in Library, clearly labeled. Keep custom periods accessible via the date control. Leave the analysis, source files and explanations off the opening screen. Keep material date limits and exclusions next to affected values.

## What the code says

| Finding | Design consequence |
|---|---|
| Overview, Years and drilled months already share the dashboard. PeriodNavigationState tracks a parent and Overview context. MusicDetailCoordinator owns a separate all-history overlay stack. | Reuse the dashboard renderer. Unify route history and time scope before building another page. |
| StatisticsPeriod has all, year and month rows. statistics_export.py aggregates songs by title alone. DayDetailRow can lack exact counters. | A title can combine recordings across artists. Build clickable ranks from identity-preserving records. Do not link a combined total to an arbitrary song. |
| SongDetailView and MusicDetailView+Pages both present songs. Song behavior aggregates months. | One song destination. A daily calendar requires dated matches. Never distribute a monthly total across days. |
| EraTimelineView maps elapsed days to x. The detector already splits unsupported weeks and tests sensitivity. | Fix geometry first. A years-long blank span is insufficient evidence of bad detection. |
| Discovery exports neighbor IDs and cosine scores from session embeddings. Library has playlist edit curves. | A high score can reflect similar surroundings without a shared session. Playlist edits cannot establish playlist listening. |
| The Library crash came from a SwiftUI → AppKit → SwiftUI sizing loop. | Keep one layout owner per section. Prefer native controls, one scroll view and one selection model. |

## Work in order

Paths below are relative to macos/Sources/ListeningHistory unless prefixed with analysis. One UI owner at a time. Use Astra Low for bounded implementation tasks, with the coordinator handling integration and review. Each numbered item is a milestone to split into small file-specific tasks.

### UI1 · Make the import feel alive

**Owner** Import/WelcomeView.swift, ImportView.swift and ImportService.swift, then Charts and Resources/ChartShaders.metal. Coordinate the transition with App/main.swift. Review the existing snapshot publication boundary before changing progress events.

1. Measure folder selection → first feedback, each pipeline stage, validation → usable Home, and repeat launch separately. Use aggregate timings. Find the slowest step before changing caching or concurrency.
2. One native folder/drop target with a brief local-processing explanation. On selection, show immediate feedback, current operation, cancel and actionable retry. Keep diagnostics behind Details.
3. Begin with a quiet field of points. As validated monthly bins become available, gather points into the same month columns Home uses. Reveal a real milestone only once known. If only stage names are available, animate those stages indeterminately and assemble the chart at publication. Never show fabricated counts or progress.
4. Reuse the final chart geometry through the transition. Hand off to interactive Home immediately on success. No artificial wait, recurring splash or persistent draw loop. Reduce Motion and no Metal get the same status and a static reveal. Cancel or failure preserves the previous snapshot and discards stale callbacks.

**Gate** Synthetic success, empty export, malformed file, cancellation, retry, stale completion, existing snapshot and unsupported GPU. Confirm Home is usable without waiting for artwork or optional analysis. Record before/after timings. No automatic visible launches.

### UI2 · One time destination and one Back history

**Owner** Core/ListeningPeriod.swift, PeriodNavigationState.swift, DashboardStore.swift, DashboardWindowController+Sections.swift, Features/MusicDetail/MusicDetailCoordinator.swift and App/SessionState.swift.

Model a location as destination, date scope, entity identity, filters, sort, selected row/day and scroll anchor. Keep a single history for committed navigation. Hover, scrolling, scrubbing and transient selections should not create entries. Use native toolbar arrows and Command-[ / Command-]. Escape dismisses a transient panel first. Adapt current period and detail navigation incrementally.

**Gate** Home → year → month → day → song → artist → Back through every step. Enter the same day from Calendar and verify identical data and return to Calendar. Preserve search, focus and selection on return. Invalidate stale routes after importing a new snapshot. Label all-history-only details explicitly.

### UI3 · Home, rankings and native controls

**Owner** Core/HistoryNavigation.swift, DashboardWindowController+Layout.swift and +Render.swift, Design/UtilityControls.swift, Features/Statistics and Songs. Check analysis/amstats/metrics/statistics_export.py and the song index before wiring rankings.

First ship one vertical path from import to latest-year Home to a song or artist and back. Rank songs by plays and artists by listening time initially, labeled with units. Use the same ranked collection for previews and See all, up to 100 with search and sort. Handle ambiguous matches with a chooser. Keep Play Activity durations separate from Daily Tracks counts and dates. If periods disagree, show the shorter coverage explicitly.

Fold Statistics into See all after its useful sorts and filters remain reachable. Move Years into Calendar. Proposed sidebar groups are Home, Calendar, Eras and Replay for history, Music, Library and Discovery for browsing. Put insights next to the period or entity they explain. Preserve old menu commands and restore saved destinations via redirects.

Use system toolbar, search field, menu, segmented picker and focus behavior. Remove nested control backgrounds, truncated source fragments, repeated totals and instruction strings. Clip scrolled Metal bars and hover bands to the plot, including offscreen captures.

**Gate** Latest partial year, All Time, one-song archive, title collisions, missing artwork and missing optional reports. Check 708, 900 and 1140 point windows, keyboard and VoiceOver. No bars under axis labels or clipped dropdowns.

### UI4 · One music page per identity and a useful calendar

**Owner** Features/MusicDetail, Songs, DayDetail and Charts/YearCalendarHeatmapView.swift.

Use the same song page from search, rankings, Discovery and Calendar. Start with art, linked artist and album, plays, listening time and one time series. Hide secondary diagnostics. Replace the unexplained grid with a labeled calendar showing month, weekday, unit, legend and exact selected value. Distinguish unknown, observed zero and future dates. Selecting a day reveals its leading songs and artists. Selecting a song filters dates where identity supports it. Keep monthly data monthly when daily matches are unavailable.

**Gate** Same recording opens from every source. Check versions, collaborations, leap days, partial months, narrow widths and keyboard selection. No duplicate summary or unqualified album guesses.

### UI5 · Eras that show change

**Owner** Features/Eras/ListeningErasTimeline.swift and ListeningErasView.swift, then analysis/amstats/reports/eras.py only after evaluation.

Trim empty edges. Reserve a fixed narrow break per internal unobserved interval with a day count and accessible dates. Allocate remaining space to observed eras with minimum hit widths and scroll when needed. Use one coordinate map for drawing, labels, pointer, keyboard and accessibility. Preserve real dates. Distinguish sparse observed periods from missing data.

On selection show what entered, faded and returned. Give the largest artist-share movements in percentage points with a before/after plot and linked names. The first era establishes a baseline. Remove technical notes, break rationale, unknown-share panels and repeated anchor lists. Keep uncertainty where it changes interpretation. Evaluate the algorithm separately on stable taste, gradual drift, abrupt switches, brief spikes, missing years and returning artists. Compare false splits and boundary stability before changing thresholds.

**Gate** A single old outlier cannot consume the timeline. Selecting any visible era opens the matching dates. No claim of continuous change across gaps.

### UI6 · Insights and Discovery that answer why

**Owner** analysis/amstats/reports/insights.py and discovery/discovery.py, then Features/Insights and Discovery. Coordinate with the existing R5 analysis work.

Demote standalone averages to ordinary metrics. Rank changes by magnitude, support, novelty and whether the listener can explore them. Prefer weekday shifts, returns after an observed absence and changes driven by identifiable artists. Compare equivalent covered intervals via EqualWindow. Suppress repeated facts and allow no insight.

Lead each recommendation with a verified connection when available. Derive shared session counts or shared surrounding tracks from the same eligible history. Describe these as observations, not exact causes of the vector score. Keep cosine in optional details. For older archives explain the general method without inventing a pair-specific reason. Preserve song-to-song pivots and Back.

**Gate** Test positive similarity without direct co-plays, missing context, duplicate titles, partial windows and unsupported inactivity. Each prominent finding must open its underlying music or time period.

### UI7 · Replay and taste over time

**Owner** Features/Replay, Charts and Resources/ChartShaders.metal. After UI1–UI6.

Build a short sequence with one finding per scene, artwork, pause, skip, scrub and links into the same detail pages. Cut repeated ledes and recap text. Prototype a time scrubber with artist paths and song markers. Encode listening share by width, keep IDs stable as ranks cross and break paths at unknown intervals. Show playlist changes on a separate aligned track unless actual playback attribution exists. Start with a static readable frame before interpolating. Provide a keyboard-accessible list and Reduce Motion mode.

**Gate** Reconcile sampled frames with source totals, test disappearances and returns, stop rendering offscreen and check memory during repeated scrubs.

### UI8 · Library follow-up when requested

**Owner** Features/Library and analysis/amstats/reports/library_insights.py. Keep the crash fix intact. Start with growth over time, select an individual playlist and compare observed additions, removals or recorded sizes where supported. Identify gaps and reconstructed values. Keep saved activity separate from playback.

**Gate** Open and resize extended and legacy snapshots, switch all four tabs, test sparse playlist history and verify dates and counts against the export.

## Astra audit and implementation brief · December 25, 01:46 EST

This section supersedes earlier checkpoints. Preserve all existing changes. The user explicitly replaced the old 70% cap, wants Helium to implement the design below and DeepSeek Max to run a separate performance effort. One design implementer. Avoid visible launches, private data, staging and commits. Synthetic offscreen previews are in /private/tmp/am-shell-{Songs,Artists,Albums,Library,Insights}.png and /private/tmp/am-annual.png (the old M04 month labels are already fixed). Design goal is to answer one question immediately and let a click reveal the next level. Use the app's own dark surfaces, muted white type, violet actions, native macOS interactions, clear focus and Reduce Motion.

### Walkthrough checklist and ordered Helium work

1. **Import and reveal.** Implemented progress-driven Metal field, latest eligible year after import, through date and All Time. Validate the first-run sequence from source. Refine ImportFlowView only if progress or first reveal still jumps. Show one actual stage, one real count when available and no fake progress. Keep cancel and retry clear. No real import.
2. **Home.** Implemented five songs and artists, direct detail and See all, year ticks including 2025, weekday and hour summaries and a native period menu. Finish removing persistent data-source copy from HomeRankings, move it to help and accessibility. Replace the grey leading-genre button with an inline text link and small chevron. Put the genre breakdown directly below when expanded. Keep the selected year as plain digits and the rolling ranges discoverable. Use the same visual hierarchy for the date menu and artist filter. No always-on Reset button when inactive. Preserve date navigation.
3. **Songs, Artists, Albums.** Direct ranked Songs list and Back, faster artist preview and grid implemented. First priority for visual work. Compare am-shell captures. Align all three title baselines at the same window-relative Y as Insights using safe-area inset, 28 pt bold title, 28 pt horizontal inset. Count and scope beside title. One full-width search field and right aligned three-option sort control on the next line. Remove duplicated metadata and empty controls when no data. Song rows retain 54 pt rhythm and right aligned metric bars. Make Albums an adaptive artwork grid with rounded square art, title, artist, and one metric (track count if sorted by tracks), matching Artists grid geometry. Retain exact credited routes and search. Use a subtle Show more action without two counts. Missing album data should say “No album history” and explain which import is needed once. No raw filenames, schema names, model names or observed/unknown jargon in normal copy. Use stable per-name fallback color even for equal initials.
4. **Unified time and detail.** Calendar under Home menu, date drill, section Back/Forward, music overlay history and per-song calendar implemented. Verify moving through month → day → song → artist → Library and returning via arrows retains selection, scroll, filters and original year. Correct restoration gaps only in controller/history files. Make calendar discoverable via a calendar icon on the period menu. Dates without observations should stay visibly different from zero.
5. **Eras.** Sparse edges trimmed, unobserved gaps compressed, technical panels removed and percentage-point changes preserved. Review selected era and ensure one compact changes list presents leading gains and losses with direct artist links. Label fixed-width gaps with number of days. Avoid detector changes and never imply inactivity across gaps.
6. **Insights and Discovery.** Insights now leads with curated highlights, collapsed coverage and one Replay button. Discovery uses real shared sessions, cosine in Help. Inspect remaining structured artist rows and make verified artist names actionable via shared MusicRoute. Keep explanations short and unambiguous, avoid duplicating full song history on Discovery. Existing exports can lack shared counts.
7. **Replay.** Manual and timed playback, artist/song/album links, reduced monthly recap and interactive animated annual artist chart implemented in AppKit. Finish visual polish with artwork-led first scene and fewer borders, one headline per chapter. Add a subtle Metal background only if it responds to actual listening data, sharing existing renderer patterns and static fallback. Never derive playlist listens from saved membership. Keep the timeline readable, muted during scrubs, gaps and stable identities intact. No audio.
8. **Library.** Original crash fixed, one page replaces four tabs, current saved-track growth and individual playlist timeline implemented. Correct fractional count ticks that repeat 1/2 on tiny charts. Space growth points by actual calendar month and label short spans with month names. Hide zero-hour badge, show reconstructed sizes separately from append-only totals. Duplicate titles must use human-readable disambiguation. No artificial historical counts. Keep deeper content in disclosure groups and no nested hosting.

### Execution and verification

Implement in order 3, 2, 4, 8, 5, 6, 7, 1. Use Helium XHigh as sole designer's implementer. Avoid additional UI workers. Incorporate concrete defects from /private/tmp/am-helium-review.log when available. Avoid any file concurrently claimed for performance. Preserve changes already in the working tree. Record concise completed work and remaining gaps in HELIUM-HANDOFF.md. Do useful work until these are complete or the requested resource window runs out. No busywork. The user prioritizes design, avoid repeated builds or large test runs. Use one bounded Swift build at integration if practical, coordinate with performance owner first. Prior checks included Python 655 run, one skip, Swift 591 run with two legacy accessibility expectations subsequently fixed, 44 navigation/layout and 24 shell checks passed. The final Insights checks needed two test migrations to a single Replay action and accessibility count, changed but not rerun.

## Handoff and verification

### December 25, 01:30 EST · Transfer

User wants continued implementation on the other Codex account up to 95% of that account's five-hour window. Check quota from the current session only. They explicitly override AGENTS.md's earlier 70–75% limit for this run. Do not switch back. Use Astra Low as implementor, one UI stream and no focus-stealing launches. No one else is working on the UI at transfer. All work is uncommitted in this checkout. Keep it intact along with the user's unrelated changes.

Last integrated run after detail polish passed 586 Swift tests, two skipped, zero failures, no warnings. Offscreen artist, album and song captures showed redundant source prose and stretched month controls, now fixed. Synthetic images under /private/tmp/am-review-*.png predate the last polish and omit Metal content. Next prioritize the same level of simplification in Insights, Replay and Discovery, improve the first import reveal and scoped browsing per the plan below. Preserve the recent Home/Artists decisions even where older plan notes differ, especially five songs. The user wants demonstrable visual changes, fewer repetitive tables and native controls. Revisit Library growth last. No need to burn through quota if the useful work is complete.

### December 25, 01:28 EST · Home, Artists and music details

Latest gate ran 586 Swift tests, 2 skipped, 0 failures, no compiler or layout warnings, 28 seconds. git diff --check clean. Changes in working tree, no staging. User explicitly superseded 70–75% checkpoint limit for this run and wants current Codex account through 100%, other reset account through 95%. Managed and system sign-ins are present. The Orca CLI selector applies to new launches. Live chat auto-switch remains unverified. No visible app launches while user explores.

- Home has five songs and five artists, a single year/All Time menu for calendar scopes with every recorded year, and a persisted selected year. Year ticks center on bars, show all ten at screenshot width and prefer the peak when space runs out. Large scales use hours. HomeRhythm shows Monday–Sunday plus local hour summaries from real topography bins for all time, year and month. Artist-filtered and rolling ranges omit unsupported hours. Song coverage caption appears only when it ends early.
- Artists loads an off-main dashboard preview concurrently with the full detail index. Twelve artist tiles, show more, full search. Index normalizes keys once and avoids copying per-event accumulators. A synthetic 30k-row, 3k-artist run took ~141 ms for preview + new host, ~47 ms for dashboard-only index. No personal archive benchmark or guarantee for day-index loading. Synthetic offscreen captures /private/tmp/am-review-rhythm.png and /private/tmp/am-review-artistgrid.png exclude live Metal layers.
- Removed repeated KPI and summary panels across detail pages. SongListeningCalendar uses title/artist-matched daily durations, jumps across empty months, does not estimate plays. Added HomeRhythmTests, YearAxisTests and regressions to HomeRankingTests and MusicDetailNavigationTests. Keep new files with callers.
- Next review detail pages visually, improve Insights and Replay from UI5–UI7, verify live Metal only when it will not interrupt the user. Remaining navigation issue is separate date and overlay histories across sidebar switches. No broad parallel UI streams. Use Astra Low for implementation.

### December 25 · Song Explorer and visual review

Astra Low simplified Songs, moved highlights into a native menu, put the monthly grid behind Listening patterns, and repaired Home ranking widths. Reviewed synthetic offscreen Home, import fallback, wide and compact Songs, expanded patterns and empty history. No visible launch. The captures do not verify live Metal output or import timing. A dated song calendar and full consolidation of song detail destinations remain open.

The full Swift suite ran 581 tests with 2 skips and zero failures in 28 seconds. No constraint warnings in the final run. New coverage checks menu actions, six years of expanded patterns, compact scrolling, width changes and readable ranking titles. Temporary preview code was removed. Changes remain uncommitted.

### December 25, 01:01 EST · UI2 and UI3 navigation gate

Home now has a native calendar menu, the latest year and All Time switch, and keyboard-accessible presets for relative ranges. SessionState stores the Home year preference independently of Years and Eras. Command-] moves forward through date drills and music details. Switching sections discards pending detail loads. Compact layouts truncate long genre and filter labels before pushing the shell wider. Astra Low added asynchronous ranking layout, search and route coverage.

Full bounded Swift suite passed in 26 seconds with 580 executed, 2 skipped, 0 failures. Earlier runs exposed 708/900 point fit, hit testing, and filtered date issues. All 62 related checks passed after the corrections. git diff --check passed. No visible launch, private import, or staging.

Next check real visual composition and import timings, add visible navigation controls, unify date and music history across section boundaries, and simplify Song Explorer. The current forward stacks cover each flow separately. Keep the user's existing changes intact.

### December 25, 00:48 EST · Home, navigation and Eras · 93% at last gate

User raised this run’s ceiling to 95%. Changes are in the working tree. Keep the earlier UI1 changes below. New Core/HomeRankings.swift and Design/HomeRankingColumn.swift (Astra Low) use the prepared song archive for monthly, annual and all-time plays by exact recording ID, and the dashboard for artist time. See all opens searchable top 100 inline. Rolling and filtered dates retain the older breakdown. Controller layout, sections, render and navigation wire these views to shared detail routes. Command-[ goes back. Direct month entry returns to Overview, year drill restores scroll. MetalBarChartView+Rendering clips the axis gutter. Eras trims sparse edges, compresses gaps, removes technical panels and keeps changes in percentage points. No detector changes.

Final bounded Swift filter gate passed 78 tests in 3.98s. Log /private/tmp/am-home-verified.log. Includes HomeRankingTests, YearPeriodNavigationTests, EraViewTests, ImportRevealTests and music detail checks. Earlier failures came from old gap scaling, inside vs external label expectations and Back capitalization. Updated geometry tests preserve collision and hit testing. git diff --check passed. No live app launched.

Next verify actual compact and wide Home with an asynchronously loaded synthetic archive, search, expanded lists and scroll restoration. Check import end to end, then finish UI2–UI3 including forward navigation, range picker and saved scope. Sidebar still says Overview. Song Explorer, calendar and later milestones remain. Recheck current quota and concurrent changes before starting.

### December 25, 00:39 EST · UI1 first slice · 70% Codex window

Working tree, uncommitted. Astra Low edited Import/ImportView.swift. Coordinator added Import/ImportFlowView.swift, updated WelcomeView, MetalChartEngine, ChartShaders.metal, MetalBarChartView, App/main.swift, Core/ListeningPeriod and DashboardWindowController + Layout/Render. Keep new ImportRevealTests.swift. Real stage events drive a decorative field with a static fallback. Replaced the 450 ms success delay with a latest-year Overview and chart reveal. Added Year/All Time and guarded runner callbacks. Existing session and menu paths still need unification in UI2.

Offscreen bounded swift test --package-path macos --filter 'ImportRevealTests|WelcomeImportViewTests|YearPeriodNavigationTests|SessionStateTests|ImportServiceTests' passed 36/36 after fixing a preexisting transition continuing under Reduce Motion. git diff --check passed for sources. No visible launch or private import. Next verify UI1 visually when appropriate, measure import stages with isolated synthetic data and check cancellation/retry and Home scope restoration. Then UI2 and UI3. Home still uses the dashboard breakdown, with new song/artist previews pending. Respect concurrent edits and recheck quota before resuming.

- Planning baseline 7a0abdf. Existing working changes include the first UI pass, Metal contours, Discovery grouping, Replay cleanup and Library crash fix. Keep new files alongside their callers. No staging or rollback of unrelated edits. Review current status and the existing PLAN.md before ownership changes.
- Earlier integrated Swift run recorded 571 tests, 2 skipped, 0 failures. The Library fix subsequently passed 10 focused tests, including extended layout. These results predate any new milestones. Earlier compact captures exposed chart clipping and toolbar truncation, still open.
- Start UI1 with event and timing inspection, then agree the Home transition geometry with UI3. Use fish, bounded tests and one integrated gate. Avoid just dev, visible app launches or focus-stealing tests while the user is exploring. Preserve the local snapshot. Keep private listening records and captures out of Git.
- Follow AGENTS.md quota limits. Checkpoint at 70–75% of the session budget. Record task, touched files, tests and remaining risks here before changing sessions. Automatic transfer has not been verified.
