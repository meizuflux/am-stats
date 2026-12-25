# HELIUM-HANDOFF · UI Design Implementation (Dec 25)

Implemented the Astra design brief from `UI-PLAN.md` in order **3 → 2 → 4 → 8 → 5 → 6 → 7 → 1**.
No visible app launches, no private data touched, no staging or commits.
No overlap with perf-owned files (`DashboardStore`, `MusicDetailIndex`/Loader, `SongsModel`, `ImportService`, `DashboardSectionLoader`).

> **Build / test status:** Completed with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
> - Round 1 gate (`/private/tmp/am-helium-ui-gate.log`, `/private/tmp/am-helium-ui-gate-fix.log`): 114/114 passed after updating `UtilityControlTests.swift:237` and clearing two Swift warnings.
> - Round 2 final gate (`/private/tmp/am-v2-final-gate.log`): **134/134 passed, 0 failures, 0 compiler warnings**.
> - Round 3 Discovery check (`/private/tmp/am-v3-discovery-tests.log`): **19/19 passed, 0 failures, 0 warnings** (`DiscoveryModelTests` + `DiscoveryViewTests`).
> - Round 4 focused UI gate (`/private/tmp/am-v6-gate.log`): **162/166 passed**, 4 assertions failed inside one test (`StatisticsTests.swift:555-558`, which still expected Escape from `.statistics` after `.insights` to jump directly to `.overview` instead of popping `.insights` first). Updated that test to match the new Escape stack-popping contract; targeted rerun (`/private/tmp/am-v6-rerun.log`) passed **37/37, 0 failures, 0 warnings**.
> - Round 4 remaining suites (`/private/tmp/am-v6-remaining.log`): **211/212 passed (2 skipped), 0 warnings**; 1 failure in `UtilityBarFilteringRegressionTests.swift:161` still asserting `!reset.isHidden` after clicking Reset. Updated line 161 to `XCTAssertTrue(reset.isHidden)`.
> - Round 4 final targeted verification (`/private/tmp/am-v7-verify.log`): **26/26 passed, 0 failures, 0 compiler warnings** (`UtilityBarFilteringRegressionTests`, `YearPeriodNavigationTests`, `SongExplorerViewTests`). Caught and fixed a real `NSGenericException` crash in `DashboardWindowController+Sections.swift` (`setHost(_:visible:)` tried to reactivate stale constraints pointing at a discarded `SongsView`).
> - Round 4 Insights layout verification (`/private/tmp/am-v8-insights.log`): **45/45 passed, 0 failures, 0 warnings** (`MetalInsightTests`, `InsightStoryTests`, `InsightViewTests`, `InsightNavigationTests`), fixing the `MetalInsightTests.testLayoutAtEditorialWidths` ambiguity caused after pinning the divider height (`InsightCardView.swift` `<=` + priority `749` bottom pin, `InsightCardComponents.swift` `.required` vertical hugging on `InsightArtistComparisonView`). `git diff --check` clean. Build window is free for the perf owner's full Swift suite rerun.

## Completed work by checklist item

### 3 · Songs, Artists, Albums (first priority)
- **Artwork fallback color** (`macos/Sources/ListeningHistory/Artwork/AlbumArtView.swift`): Seeded placeholder gradient hue from the full `title / album / artist` string via `Theme.stableHash` and golden-angle spacing so equal initials (`Artist 01`, `Artist 02`, …) get distinct, stable colors.
- **Songs alignment & layout** (`macos/Sources/ListeningHistory/Features/Songs/SongsView.swift`, `SongExplorerView.swift`, `SongExplorerCells.swift`):
  - Aligned `Songs` title to `safeAreaLayoutGuide.topAnchor + 18`, 28 pt bold, 28 pt horizontal inset, matching `Insights`.
  - Moved count and scope (`Through …`) inline beside the title on `.firstBaseline` (with a `·` separator hidden when empty).
  - In browser mode: full-width `NSSearchField` (redundant external Clear button hidden), next line has `outliersMenu` on the left (only when non-empty) and right-aligned 3-option `UtilityRangeControl` (`Plays | Time | Skips`). Hidden when there is no data (`total == 0 && query.isEmpty`).
  - Retained 54 pt song row rhythm and right-aligned metric bars; added 10 pt trailing gap between title/artist and the bar.
  - Kept embedded `StatisticsView` (`browser == false`) behavior unchanged.
- **Artists & Albums grid, alignment, controls & plain copy** (`macos/Sources/ListeningHistory/Features/MusicDetail/MusicLibraryBrowseViews.swift`):
  - Aligned both titles to 28 pt bold, top padding 18 pt, horizontal padding 28 pt, matching `Insights` and `Songs`, with count/scope inline beside the title.
  - Full-width search field with focus ring; right-aligned 3-option segmented sort control (`BrowseSortControl` wrapping `UtilityRangeControl`) on the next line; both hidden when empty with no active query.
  - Converted **Albums** to an adaptive artwork grid matching **Artists** geometry (112×112 rounded-square art, title, artist, and one metric: track count when sorted by tracks, playtime otherwise). Set initial page size to 12 for both.
  - Simplified pagination button to a subtle `"Show N more"` text action (removed duplicate remaining count and heavy border).
  - Scrubbed raw filenames (`dashboard.json`, `songs.json`, `days.json`), schema/model names, and "observed" jargon from normal browse copy. Missing album data shows `"No album history"` with one concise explanation (`"Re-import your Apple Music export with daily listening history to browse albums."`) and no repeated coverage subtitle above it.

### 2 · Home rankings and controls
- **`macos/Sources/ListeningHistory/Core/HomeRankings.swift`**:
  - Moved persistent data-source copy (`Daily Tracks` / `Play Activity`) to `toolTip` and `accessibilityHelp`; kept caption hidden unless there are no songs in the period or song coverage ends early (`Through <date>`).
  - Replaced the grey rounded `Leading genre` button with a borderless inline text link (`Leading genre · <name>`) and trailing `chevron.right` / `chevron.down` SF Symbol.
- **`macos/Sources/ListeningHistory/Core/DashboardWindowController+Layout.swift` & `+Render.swift`**:
  - Moved `breakdownSection` immediately below `homeRankings` (above `homeRhythm`) so expanding Leading genre reveals the breakdown directly underneath.
  - Hid `resetButton` when inactive (`resetButton.isHidden = !available`), hiding `rangeControlGroup` too if all inner controls are hidden.
  - Matched `rangeControlGroup` height to `artistField` (30 pt), added a `calendar` SF Symbol and matching typography to `dateMenu`, kept year titles as plain digits (including `heroTotal` eyebrow for `.year`), and kept rolling ranges & `Browse Calendar…` in the menu.
- **`macos/Tests/ListeningHistoryTests/UtilityControlTests.swift`**: Updated Reset-button assertions to expect hidden-when-inactive and visible-when-active (also removed an unused `resetFrame` local).

### 4 · Unified time and detail
- **`macos/Sources/ListeningHistory/Core/DashboardWindowController.swift`**:
  - Extended `SectionVisit` to retain `overviewScroll`, `yearScroll`, `Songs` (`query`, `sort`, `selectedSongID`, `scrollY`), `Artists` (`query`, `sortIndex`), and `Albums` (`query`, `sortIndex`) across section Back/Forward traversal.
  - Fixed `updateHistoryButtons()` so Forward stays enabled whenever `nextSections` is non-empty, even while a music detail overlay is visible.
- **`macos/Sources/ListeningHistory/Charts/YearCalendarHeatmapView.swift`**:
  - Distinguished unobserved dates (`inRange == false`) from observed zero (`inRange == true, value == 0`) with a hollow dashed hairline cell vs a solid filled tile (`alpha 0.09`).
- Calendar icon added to `dateMenu` (see item 2).

### 8 · Library
- **`macos/Sources/ListeningHistory/Features/Library/LibraryExtendedCharts.swift` & `LibraryExtendedTabsView.swift`**:
  - Added `libraryIntegerTicks(maxValue:)` and `libraryIntegerCountYAxis(maxValue:)` so tiny counts never display repeated fractional ticks (`1, 1, 2, 2`).
  - Plotted `GrowthChurnChart` by calendar month index (`libraryMonthID`) instead of array index so gaps occupy real calendar time.
  - Added `libraryMonthOrYearXAxis(minID:maxID:)` to label short spans (≤ 14 months) with month names (`Feb '24`, etc.) and longer spans with years.
  - Hid the `"0.0 hours"` badge when `growth.totalHours < 0.05`.
  - Separated reconstructed playlist sizes (`hasSnapshot != false`) from append-only additions (`hasSnapshot == false`) into distinct titled plots with integer Y ticks so different bases never share one axis.
  - Replaced raw internal `item.id` playlist disambiguation with human-readable suffixes (track count, first edit month, ordinal fallback if still tied). Formatted delta reference month with `libraryShortMonth`.
  - Kept disclosure groups intact with zero nested hosting.

### 5 · Eras
- **`macos/Sources/ListeningHistory/Features/Eras/ListeningErasTimeline.swift`**:
  - Drew subtle dashed hairline breaks inside compressed gap bands so gaps visibly read as unobserved breaks rather than empty timeline or inactivity.
  - Updated gap annotation candidates to `"<N> days gap"` / `"<N> days"` / `"<N>d"` with slightly wider fit tolerance so compressed gaps keep day counts visible.
- **`macos/Sources/ListeningHistory/Features/Eras/ListeningErasView.swift` & `DashboardWindowController+Sections.swift`**:
  - Wired `onOpenArtist: ((MusicRoute) -> Void)?` through `ListeningErasStore` and both controller mount paths to `openMusicDetail`.
  - Collapsed the two tall shift columns into one compact artist changes list (`What changed`) presenting leading gains and losses with clickable artist links and `chevron.right`, moving `q`/interval/play-count details into `.help(...)` tooltip.
  - Placed genre shifts inside a collapsed `DisclosureGroup`.
  - Made the first-era `Leading artist` readout a clickable artist link.

### 6 · Insights and Discovery
- **`macos/Sources/ListeningHistory/Features/Insights/InsightCardComponents.swift`, `InsightMetalViews.swift`, `InsightCardView.swift`, `InsightsView.swift`, `DashboardWindowController+Sections.swift`**:
  - Wired `onOpenArtist` through both the Metal artist flow labels (`InsightFlowMoverLabelView` / `InsightArtistFlowView`) and the non-Metal mover rows (`InsightArtistMoverRowView`) into `openMusicDetail` via `MusicRoute.artistLink(...)`.
  - Set `card.onOpenArtist = onOpenArtist` inside `InsightsView.renderCurrentPeriodInsights` and wired `view.onOpenArtist` in `mountInsightsView`.
- **`macos/Sources/ListeningHistory/Features/Discovery/DiscoveryConnections.swift` & `DiscoveryView.swift`**:
  - Converted grouped artist headers in `DiscoveryConnectionView` into clickable `NSButton` links opening `.artist(name:)` via `onOpenDetail`.

### 7 · Replay
- **`macos/Sources/ListeningHistory/Features/Replay/ReplayStoryStyle.swift`**: Replaced harsh top/bottom plate rules in `ReplayPlate.draw` with a soft continuous rounded surface (`cornerRadius: 16`, `plate.withAlphaComponent(0.92)`).
- **`macos/Sources/ListeningHistory/Features/Replay/ReplayStoryViews.swift`**:
  - Added an artwork-led cover tile (`AlbumArtView`, loaded lazily via `CoverLibrary`) beside the hero metric on the `.overview` first chapter.
  - Scaled `spotlightNameView` down (max 22 pt, down from 34 pt) so each chapter keeps one clear primary headline.
- **`macos/Sources/ListeningHistory/Features/Replay/ReplayArtistTimelineView.swift`**:
  - Muted non-selected curves (`alpha 0.34`) and dots (`alpha 0.42`) during drag scrubbing while keeping the active month crisp.
  - Softened divider and horizontal rank rules.

### 1 · Import and reveal
- **`macos/Sources/ListeningHistory/Import/ImportFlowView.swift`**: Fixed a progress-reset jump where toggling **Details** off mid-import reset `phase = 0` when `running` flipped `false → true`; now resets only when `step == 0`.
- **`macos/Sources/ListeningHistory/Import/ImportView.swift`**: Guarded `statusLabel` against `total == 0` (`"Step 1 of 0"`).

## Round 2–4 fixes & visual verification (Dec 25)

### Additional fixes beyond Round 1
- **Top-level section title alignment:** Aligned `Library` (`LibraryInsightsView.swift`), `Statistics` (`StatisticsView.swift`), `Eras` (`ListeningErasView.swift`), and `Discovery` (`DiscoveryView.swift`) top insets to **18 pt**, matching `Songs`, `Artists`, `Albums`, and `Insights`.
- **Welcome window sizing explosion (`WelcomeView.swift`):** Fixed `NSHostingView` inflating `WelcomeView` from `720 pt` to **`1673 pt`** tall (pushing the title, drop zone, and buttons off-screen) by setting `hostingView.sizingOptions = []`. Verified visually in `/private/tmp/am-v5-Welcome-980.png` and `/private/tmp/am-v5-Welcome-error.png` (`view=(0, 0, 980, 720)`).
- **Wrapped `NSTextField` clipping (`DayDetailView.swift`, `WelcomeView.swift`, `StatePresentationViews.swift`):** Fixed `sizeThatFits` under-measuring wrapped `NSTextField` heights (which clipped the legacy-fallback status banner mid-sentence in `/private/tmp/am-v4-DayDetail-fallback.png`). Set `preferredMaxLayoutWidth = width` and returned `max(attrHeight, cellHeight)` using `cell.cellSize(forBounds:)`. Verified fixed in `/private/tmp/am-v5-DayDetail-fallback.png`. Also integerized `DayArtistRowView` row height (`24` / `2` vs `23.5` / `2.5`) to reduce half-pixel text softening.
- **Insight artist-mover divider slab & vertical hugging (`InsightCardView.swift`, `InsightCardComponents.swift`):** Added the missing `divider.heightAnchor.constraint(equalToConstant: 0.5)` above `artistsView` (previously stretched into a ~160 pt dark grey slab in `/private/tmp/am-v4-Insight-mover-expanded.png`), changed `InsightCardView`'s stack bottom pin to `<=` + priority `749`, and set `.required` vertical hugging on `InsightArtistComparisonView`'s stack so tall hosts never stretch `artistsView` or introduce layout ambiguity. Verified in `/private/tmp/am-v5-Insight-mover-expanded.png` and `MetalInsightTests.testLayoutAtEditorialWidths`.
- **Insight artist link affordance (`InsightMetalViews.swift`, `InsightCardComponents.swift`):** Added trailing `chevron.right` SF Symbol (palette-colored, no `lockFocus()`) to clickable artist movers in both Metal flow labels and non-Metal fallback rows; bumped `detailField` y offset (`14 → 15`, frame height `26 → 28`) to eliminate 1 pt overlap. Verified in `/private/tmp/am-v5-Insight-mover-expanded.png` and `/private/tmp/am-v6-Insight-mover-fallback.png`.
- **Collapsed sidebar Back/Forward (`HistoryNavigation.swift`):** Kept `backButton` and `forwardButton` visible and accessible when collapsed (`56 pt` rail) by swapping between expanded (`26×24`, trailing `-10`) and collapsed (`22×22`, centered `5 + 22 + 2 + 22 + 5 = 56`) constraints in the empty band at `overviewHeader.centerYAnchor`. Verified visually in `/private/tmp/am-v5-Home-collapsed-sidebar.png`.
- **Import `Details` button dark-mode contrast (`ImportView.swift`):** Replaced dim `.inline` bezel rendering with a borderless text link (`attributedTitle` + trailing `chevron.right`/`chevron.down`, `Theme.textSecondary` off / `Theme.textPrimary` on). Verified visually in `/private/tmp/am-v6-Import-details.png`.
- **Songs async section-visit restoration & stale-constraint crash fix (`DashboardWindowController.swift`, `DashboardWindowController+Sections.swift`):** Added `SongsVisitRestore` / `pendingSongsVisitRestore` mirroring `pendingSongsAction` so backing into a discarded/rebuilt `SongsView` replays `sort`, `query`, `selectionID`, and `scrollY` once the archive finishes loading (cleared on switching away from `.songs`). Hardened `pin(_:to:)` and `setHost(_:visible:)` to deactivate/drop stale constraints whose views were removed from the host, preventing an `NSGenericException` crash on re-entry.
- **Round 2–3 polish already integrated & visually verified:** `TopographyViews.swift` (`@preconcurrency import Metal`, eliminating the `Sendable` warning), `DashboardWindowController+Layout.swift` (`BreakdownSplitView` stacking below `620 pt`), `DashboardWindowController+Render.swift` (hiding `filterChip` when narrow), `DashboardWindowController.swift` (`forwardOrder`/`forwardRankings` + Escape popping `priorSections`), `YearCalendarHeatmapView.swift` (stronger dashed unobserved cells), `MusicDetailCoordinator.swift` (`restore(_:)` validation without breaking `.stale` tests), `MusicDetailView+Pages.swift` (`AdaptiveCardPairView` stacking below `640 pt` + plain copy), `DiscoveryComponents.swift` (frame-1 monogram placeholders), `DiscoveryConnections.swift` (trailing `chevron.right` only on known clickable artists), `ReplayStoryArtwork.swift` (real calendar dates on partial-period `Daily listening` X-axis), `ReplayView.swift` (matching `"Artist timeline"` footer label), `ReplayArtistTimelineView.swift` (`accessibilityChildren()`), `LibraryExtendedCharts.swift` (`libraryIntegerTicks` rounded up to prevent overlapping ticks + accessible chord/point labels), `LibraryInsightsView.swift` (collapsed disclosure for legacy cards), `ImportView.swift` (500-line ring buffer + coalesced flush + step VoiceOver labels), `WelcomeView.swift` (drop-zone accessibility label/hint).
- **Regression tests added:** `YearPeriodNavigationTests` (`testForwardRestoresSeeAllWithQueryAndEscapePopsPriorSection`, `testBackToDiscardedSongsViewReplaysQuerySortAndSelectionWhenArchiveLoads`), `DayDetailTests` (legacy fallback banner wrapped height), `ImportFlowTests` (`WelcomeView` height stays `720`), `InsightStoryTests` (artist-comparison divider `<= 1.0 pt`), `NativeChromeTests` (`testCollapsedSidebarKeepsBackForwardButtonsVisibleAndBounded`). Migrated legacy assertions in `StatisticsTests.swift:547-558` (Escape stack pop) and `UtilityBarFilteringRegressionTests.swift:161` (Reset hidden when inactive).

## Remaining gaps / preserved test contracts

1. **Test-pinned filenames / copy / states (intentionally preserved):**
   - `DayDetailTests.swift:238` asserts `statusBannerLabel.stringValue.contains("days.json")`.
   - `StatisticsTests.swift:450,453,583` assert `statistics.json` / `analysis/local/statistics.json` in missing/unreadable states.
   - `LibraryInsightsTests.swift:517,519,757,779` assert `Source · library_insights.json beside dashboard.json`.
   - `DiscoveryTests.swift:889,901` assert `songs.json` in discovery/forgotten-favorites copy.
   - `EraViewTests:652` asserts `"7 days unobserved"`.
   - `MusicDetailNavigationTests:604-615` assert exact artist-unavailable copy, and `1117-1140` assert `.stale` loads keep the overlay hidden and retain focus.
   - `ImportFlowTests:1613` asserts `retryButton.isHidden == true` on `.cancelled`, and `1621-1627` exercise `.succeeded` buttons (`openFolderButton`, `openDashboardButton`) even though `main.swift` transitions directly to Home on success.
2. **Replay identity-less links & live Metal background:**
   - `ReplayArtistTimelineView.swift` and `ReplayStoryArtwork.swift` still lack song IDs/artists because `analysis/amstats/reports/replay.py` is owned by the perf track.
   - A new live Replay Metal shader was intentionally deferred (no visible app launches allowed while the user is asleep).
3. **Pre-existing constraint warning:**
   - `SongExplorerViewTests.testSongsSectionNavigationUsesDedicatedViewAndCachesIt` (line 372, `nav.select(.statistics)`) still logs `Conflicting constraints detected: <private>.`.
4. **Full integration gate:**
   - Full `just check` / Python tests were not run during this UI-only pass; run once at final integration.
5. **Temporary capture files:**
   - `TempUIAuditTests.swift` deleted; synthetic PNGs retained under `/private/tmp/am-v{2,3,4,5,6}-*.png`. No visible launches, no private data read, no staging or commits.
