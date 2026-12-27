# Listening History — macOS (Swift + AppKit + Metal)

Native macOS desktop app built only under `macos/` with Swift 6, AppKit, MetalKit, and Metal. No web server is used and no private listening data is bundled.

## Run

From the repository root (or any working directory):

```sh
macos/run.command
```

`run.command` builds the release binary, assembles `.build/ListeningHistory.app` with bundle identifier `com.meizuflux.amstats.listeninghistory`, precompiles `ChartShaders.metal` into `default.metallib` when the Metal offline toolchain is available (otherwise it bundles the `.metal` source for runtime compilation), ad-hoc signs the app, and launches it. It forwards arguments unchanged and injects no positional snapshot.

On a bare launch (no positional snapshot and no `--input`/`--import-only`), the app resolves the data directory (default `<repo>/analysis/local`, or `--data-dir DIR`):

- If `<data-dir>/current.json` exists, it points to `snapshots/<UUID>/dashboard.json`. The app validates that generation's `manifest.json` and report files before opening it. A present but unreadable, incomplete, or mismatched `current.json` is an error; it does not fall back to the flat file.
- Only when `current.json` is absent does the app fall back to the legacy/manual flat `<data-dir>/dashboard.json`.
- If neither a valid generation nor a valid flat snapshot exists, the app shows the native Welcome/import screen.

Every pipeline publication creates a new `<data-dir>/snapshots/<UUID>/` generation (never overwriting an old one), writes its `manifest.json`, and atomically replaces `<data-dir>/current.json`. Older generations remain on disk for rollback or explicit opening. A failed or cancelled import removes only its incomplete new generation directory.

Explicit snapshot paths are always literal: they are not resolved through `current.json` or joined to `--data-dir`.

```sh
macos/run.command                              # bare: current.json generation, else flat fallback
macos/run.command --data-dir local/research    # bare lookup in another data directory
macos/run.command /absolute/path/to/dashboard.json
# or
macos/run.command --snapshot /absolute/path/to/dashboard.json
```

Build and open the dashboard directly from an Apple Music export folder without any clicking:

```sh
macos/run.command --input temp
# force a new generation in a different output directory
macos/run.command --input temp --data-dir local/research --generate
# run the import pipeline headlessly and exit (no window)
macos/run.command --input temp --import-only
```

When `--input` is supplied, the app computes a source identity from the export folder's canonical resolved path and records it in the generation manifest. A verified current generation whose manifest matches that source path is reopened immediately (fast path) unless `--generate` or `--import-only` is set. A mismatched current generation (a different export path) or a legacy flat `dashboard.json` cannot prove its source and is regenerated instead. `--generate` always runs the pipeline into a new generation, refreshing even same-path export changes; with no `--input` and no explicit snapshot it uses `<repo>/temp`. `--no-generate` never runs the pipeline: with `--input` it requires a current generation matching that source path and errors otherwise; without `--input` it resolves `current.json`, or the legacy flat snapshot when `current.json` is absent. For GUI imports, the app resolves the export folder (relative paths check the working directory first, then the repository root), shows the native Import screen with step-by-step progress and an aggregate-only streaming log, runs the offline pipeline into a new generation under `<data-dir>` (default `analysis/local`), validates the produced `dashboard.json` and reports, updates `current.json`, and then transitions straight into the dashboard. All sibling files in that generation directory (`days.json`, `replay.json`, `insights.json`, `statistics.json`, `songs.json`, `song_behavior.json`, `eras.json`, optional `library_insights.json`, optional `topography.json`, optional `discovery.json`, and `listening.duckdb` when listed in the manifest) are discovered automatically. `--skip-discovery` omits only the optional ML discovery step.

`just run` invokes the launcher unchanged after checking for an existing snapshot. Bare `just run` therefore resolves `current.json` or the legacy flat fallback; explicit paths and flags pass through literally. `just dev` runs the debug watcher (`macos/dev.py`), which rebuilds and relaunches on Swift/Metal source edits; bare `just dev` passes no positional snapshot (same `current.json`/legacy-flat resolution), and `just dev "/path/to/snapshot.json"` uses that existing snapshot path literally. Both bootstrap a flat dashboard from temp only on bare launch if the export directory exists and both current.json and dashboard.json are absent. `just dashboard` and `just analyze` remain manual flat workflows under `analysis/local`; when `current.json` exists, open their flat result explicitly with `macos/run.command "$PWD/analysis/local/dashboard.json"` or `just dev "$PWD/analysis/local/dashboard.json"`.

To try the app without a real Apple Music export, generate the synthetic demo dataset and launch
it from its ignored directory:

```sh
just demo
macos/run.command "$PWD/analysis/local/demo/data/dashboard.json"
# or verify headlessly first:
macos/run.command --verify "$PWD/analysis/local/demo/data/dashboard.json"
```

The demo export, snapshot, `days.json`, and optional sibling analysis files all live under
`analysis/local/demo/` and are fictional/synthetic; they never replace the real active
generation, flat `analysis/local/dashboard.json`, or read `temp/`. The demo directory is a
manual flat workflow; passing its `dashboard.json` uses that path literally.

The app deliberately does not bundle a dataset. If an explicit snapshot is missing or invalid, the window shows the supplied path and concrete instructions; a bare launch with no usable snapshot shows the native Welcome screen instead of an error wall.

### Welcome and import flow

- **Welcome** explains the local-only, private listening observatory, notes that no data is bundled, and offers "Import Apple Music Export Folder…", "Open Dashboard Snapshot…", and (when present) "Use existing analysis/local". Recent sources are stored in `UserDefaults` and can be reopened with one click or from File → Open Recent.
- Drag an export folder or `.json` snapshot onto the Welcome window. Invalid types, missing folders, wrong export layout, and invalid snapshots show clear inline errors without ever rendering partial data.
- **Import** lists every pipeline step (Dashboard + days, Replay, Insights, Statistics, Songs, Song behavior, Listening eras, optional Library insights, optional Listening topography, optional Discovery), streams aggregate-only script output, and provides Cancel, Retry, error details, and "Open Data Folder" / "Open Dashboard" on success. Cancel terminates the active child process. Every pipeline process is forced offline (`UV_OFFLINE=1`); nothing is sent over the network.
- The File menu exposes Import Export Folder… (`⌘I`), Open Snapshot… (`⌘O`), Open Recent, Close Window (`⌘W`), and Reveal Data Folder. The standard Edit menu (Undo/Redo, Cut/Copy/Paste, Paste and Match Style, Delete, Select All) works in every text field, search field, and the Settings window. `Esc`, range shortcuts, and the rest of the dashboard menus work unchanged once the dashboard opens.

### CLI flags

`ListeningHistory` parses these arguments directly (the launcher forwards them). `--flag=value` forms are also accepted:

- Positional snapshot path, or `--snapshot <path>`: always literal; bypasses `current.json`/data-dir resolution. Siblings resolve only if the file is literally named `dashboard.json`.
- `--input <folder>`: Apple Music export folder (absolute, or relative to the current directory / repository root). Its canonical resolved path identifies the generation source; a mismatch with the current generation regenerates, or errors under `--no-generate`.
- `--data-dir <dir>`: data directory for generation lookup and pipeline output. The default is `<repo>/analysis/local`; relative values resolve against the repository root. Bare launch, `--verify`, and related lookup resolve `<data-dir>/current.json` to `snapshots/<UUID>/dashboard.json`, with legacy flat `<data-dir>/dashboard.json` only when `current.json` is absent.
- `--generate`: force the pipeline to run into a new generation and update `current.json`, even when a matching generation exists; this refreshes same-path export changes. With no `--input` (and no explicit snapshot), uses `<repo>/temp`. Older generations are retained.
- `--no-generate`: never run the pipeline. With `--input`, requires the current generation's manifest to match that source path and errors on mismatch or missing generation; without `--input`, resolves `current.json` or the legacy flat snapshot.
- `--skip-discovery`: skip the optional Discovery step (requires the `ml` extra when run through `uv`). Optional `library_insights` and `topography` steps still run.
- `--show-settings`: open the Settings window on launch.
- `--import-only`: run the pipeline headlessly into a new generation, validate the reports, update `current.json`, print aggregate progress, and exit with status 0/1 without opening a window. With no `--input`, uses `<repo>/temp`.
- `--verify`: resolves/generates the snapshot using the same rules (bare: `current.json` generation, or legacy flat only without `current.json`; explicit path literal; `--input` matching/regeneration), loads it, checks the Metal engine, and prints an aggregate-only JSON report (row count, schema/endDate, 7/30/90/all-time millisecond and minute totals, all-time day/active-day/chart-bucket/granularity stats, 30-day artist/genre counts and unassigned totals, Metal device name, shader source kind). It never prints artist or genre names. Exits non-zero on load/import error or unavailable Metal. Pipeline progress goes to stderr so stdout stays parseable JSON.
- `--capture-dir <dir>`: resolves/generates the snapshot the same way, then runs a headless (`activationPolicy = .prohibited`) render pass that writes 2× PNG captures into the directory at 1140×854, 900×660, and 708×660: overview, collapsed-sidebar overview (900×660), years/calendar, library, songs, and an overview day-drilldown (using `days.json` synchronously when present, selecting the last day with unknown artist or the peak day). Exits non-zero on load, import, or capture error.

`--verify` example through the launcher:

```sh
# active shared snapshot: analysis/local/current.json generation, or legacy flat if absent
just verify
# or against a specific snapshot path literally:
macos/run.command --verify /absolute/path/to/dashboard.json
# explicit manual flat workflow even when a generation is active:
macos/run.command --verify "$PWD/analysis/local/dashboard.json"
# or build a new generation from an export, verify, and capture without clicking:
macos/run.command --input temp --data-dir local/demo --verify
macos/run.command --input temp --data-dir local/demo --capture-dir /tmp/captures
```

The import pipeline runs the repository scripts with explicit paths and stays offline, writing a new generation directory `<data-dir>/snapshots/<UUID>/` (`<generation>` below), then publishing its manifest and `current.json`:

1. The app reads its local Music library (including synchronized iCloud items) and passes an ephemeral private metadata snapshot to `amstats.identity.reconcile` alongside the export (`--input`, `--output reconciliation.json`, `--dashboard-output`, `--days-output`). Reconciliation fills missing attribution in both dashboard and day details and writes `listening.duckdb` next to the dashboard. If the library is unavailable, import continues using the export alone. An existing local `itunes-lookup/cache.json` under the data directory is also passed automatically. No media is downloaded, and the temporary library snapshot and reconciliation overlay are removed after the import.
2. `amstats.reports.replay --input <export> --output <generation>/replay.json --staged-database <generation>/listening.duckdb`
3. `amstats.reports.insights --input <generation>/replay.json --output <generation>/insights.json`
4. `amstats.metrics.statistics_export --input <export> --output <generation>/statistics.json --weekdays`
5. `amstats.metrics.song_explorer --input <export> --output <generation>/songs.json --staged-database <generation>/listening.duckdb`
6. `amstats.metrics.song_behavior --input <export> --output <generation>/song_behavior.json`
7. `amstats.reports.eras --input <export> --output-prefix <generation>/eras --staged-database <generation>/listening.duckdb`
8. optional `amstats.reports.library_insights --input <export> --output <generation>/library_insights.json --staged-database <generation>/listening.duckdb` (best-effort, skipped on failure; still runs with `--skip-discovery`)
9. optional `amstats.metrics.topography --input <export> --output <generation>/topography.json` (best-effort, skipped on failure)
10. optional `amstats.discovery.discovery --input <export> --output <generation>/discovery.json` (best-effort, skipped on failure or with `--skip-discovery`)

Python resolution prefers `analysis/.venv/bin/python` when executable; otherwise it finds `uv` on `PATH` plus fallback locations (`~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`) and runs `uv run --project analysis [--extra ml] python -m <module>` with `PYTHONPATH=analysis`. The repository root is resolved from `AM_STATS_ROOT` (exported by `run.command`), then by walking up from the working directory, then from the executable/bundle location looking for `analysis/` and `justfile`.

`--verify` and `--capture-dir` with `--input` resolve/generate the snapshot first; they print only aggregate pipeline and verification output (never private listening values).

### Snapshot generation layout

Pipeline imports publish immutable generations under `<data-dir>/snapshots/<UUID>/`:

```text
<data-dir>/
  current.json                 # {"id":"<UUID>"}; atomically replaced on publication
  snapshots/<UUID>/
    manifest.json              # version 3, id, generatedAt, source, core report schema/bytes, database metadata
    dashboard.json             # plus days, replay, insights, statistics, songs, song_behavior, eras
    listening.duckdb           # coverage-aware DuckDB snapshot (DuckDB-primary for new features)
    ...                        # optional library_insights.json, topography.json, discovery.json
  dashboard.json               # legacy/manual flat fallback, only when current.json is absent
```

The manifest records a SHA-256 digest of the export folder’s canonical path. Use `--generate` when replacing data in the same folder. There is a single active manifest format (version 3): each managed import requires `dashboard`, `days`, and `songs`, plus `listening.duckdb` as the primary data store for new features. Other sibling reports (Replay, Insights, Statistics, Song Behavior, Eras, Library Insights, Topography, Discovery) are optional and discovered automatically; legacy manifest versions 1 and 2 are not supported pre-1.0.

On managed lookup, the app checks the generation ID, required report membership, schema versions, file existence, and positive byte counts — it does not verify per-file SHA-256 digests on open. An explicit input also requires a matching source path. Publication atomically replaces `current.json` and retains prior generations for Open Recent. Artwork stays in the shared cache at `<data-dir>/artwork/`. Manual recipes such as `just dashboard` still write flat files that can be opened explicitly.

### Snapshot handoff contract

UTF-8 JSON object:

```json
{
  "schemaVersion": 1,
  "endDate": "2026-10-29",
  "rows": [
    {"date": "2026-10-29", "artist": "Example", "genre": "Pop", "milliseconds": 123456}
  ]
}
```

- `schemaVersion` is the integer `1`.
- `endDate` is the ISO `YYYY-MM-DD` latest included local day.
- `rows` are positive-integer millisecond aggregates grouped by date/artist/genre.
- Rows represent recorded `AUDIO PLAY_END` positive durations, with event start UTC plus recorded offset used for local dates. All history is included; unknown (`null`) artist/genre attribution is retained.
- Library membership is independent of listening and playlists; this app intentionally shows recorded listening only.

The loader rejects relative paths, missing files, unsupported schema versions, impossible dates, non-positive durations, and malformed rows. Validation errors identify the row number and reason without echoing artist or genre names.

## Sibling JSON files

The app discovers sibling reports beside files named `dashboard.json`. Explicit paths open the file directly, bypassing managed lookup. This supports standalone dashboards with only a subset of reports.

Dashboard `endDate` reflects Play Activity. Daily Tracks can have a different cutoff. Publication checks ISO dates for Daily Tracks reports and requires matching `through` dates within each dependent pair (Replay and Insights, Songs and Song Behavior).

| File | Produced by | Used by / fallback |
| --- | --- | --- |
| `days.json` | `just dashboard` / `amstats.reports.dashboard --days-output` | Overview day drilldown (`schemaVersion` 1: `days` keyed by ISO day with title, album, artist, genre, reason, milliseconds). Missing/invalid → honest legacy fallback to `dashboard.json` aggregates only (artists/unassigned; no song titles or reason codes). Loaded off-main when present; a loading state is shown while decoding. |
| `listening.duckdb` | `amstats.identity.reconcile` / `amstats.reports.dashboard --duckdb-output` (published as `manifest.database`) | Coverage-aware DuckDB snapshot preferred by Overview/Home metrics, Calendar day queries, Songs, Artists/Albums, and Library/Playlists readers; JSON siblings remain the fallback. Missing/invalid → readers degrade to the JSON handoffs. |
| `eras.json` | `just eras` (`amstats.reports.eras`) | Listening eras timeline (WIP entry). Validated against the dashboard's all-time recorded total (`validation.actual_recorded_ms`); mismatch or missing/invalid rejects the report and the sidebar entry stays disabled. Supports detailed and compact era blocks; optional fields stay optional. |
| `replay.json` | `just replay` (`amstats.reports.replay`) | Replay and Insights archive (schema 1: `through` + daily-track monthly/yearly `periods` with artists, songs, albums, genres, daily series). Missing/invalid → Replay shows a missing-archive card; Insights shows its missing-archive card. |
| `insights.json` | `just replay` or `just insights` (`amstats.reports.insights`) | Ranked signals for Insights/Replay. Optional: only used when schema 1, its `through` matches `replay.json`, and insight periods exist in the replay periods; otherwise Insights still browses periods with no signals. |
| `statistics.json` | `just statistics` (`amstats.metrics.statistics_export --weekdays`) | Statistics → Rankings (schema 1, top 100 artists/songs per period, including `all`; Daily Tracks aggregates excluding explicit radio). Missing/invalid → missing-handoff card with expected path and Copy button. |
| `songs.json` | `just songs` (`amstats.metrics.song_explorer`) | Songs destination (all songs with monthly plays, skips and milliseconds). Missing/invalid → honest empty state with expected path and Copy button; Statistics remains independent. |
| `song_behavior.json` | `just song-behavior` or `just songs` (`amstats.metrics.song_behavior`) | Optional per-song behavior sibling for Song Explorer (summary, behavior heatmap, patterns/outliers). Missing/invalid/uncovered states are shown honestly; Song Explorer still works without it. |
| `library_insights.json` | `just library-insights` (`amstats.reports.library_insights`) | Playlists/Library history cards and growth activity. Missing/invalid → honest empty state with the recipe hint. |
| `topography.json` | `just topography` (`amstats.metrics.topography`) | Listening topography/rhythm data when published with the generation (optional). |
| `discovery.json` | `just discovery` (`amstats.discovery.discovery`, needs `--extra ml`) | Discovery (schema 1, unique tracks with neighbor IDs that must exist in the file; scores finite in -1…1). Missing/invalid → "Discovery not found" card showing the `just discovery` command and Copy button. |
| `weekly_profile.json` / `.md` | `amstats.metrics.weekly_profile` | Optional offline analysis report that may sit in `analysis/local/`; the macOS app does not load it. |

Regenerate `eras.json`, `insights.json`, `days.json`, etc. from the same export; a matching total alone cannot establish identical data.

## Navigation and shortcuts

The compact native sidebar has three groups:

- **History**: Overview, Calendar, Timeline.
- **Library**: Songs, Artists, Albums, Playlists.
- **Explore**: Discovery, Insights, Replay.

It collapses from 192 pt (labels) to 56 pt (icons only) with the header button, View → Toggle Sidebar, `⌘\`, or `Ctrl-⌘-S`, respecting Reduce Motion. Timeline, Discovery, Insights, Replay, and Statistics are kept as disabled WIP entries for now; Calendar is disabled when no dated records are available.

Global window shortcuts (dashboard sections): `⌘1` / `⌘2` / `⌘3` / `⌘4` select 7 / 30 / 90 days / All Time, `⌘0` resets range/filter/day (or returns from another section to Overview), `⌘F` focuses the artist finder, and `⌘\` / `Ctrl-⌘-S` toggles the sidebar. View also lists section navigation shortcuts: `⇧⌘1` Overview, `⇧⌘2` Calendar, `⇧⌘3` Timeline, `⇧⌘4` Insights, `⇧⌘5` Replay, `⇧⌘6` Statistics, `⇧⌘7` Songs, `⇧⌘8` Discovery, and `⇧⌘9` Playlists (Artists and Albums have no shortcuts); these no-op/disable when no dashboard is open or a section is unavailable. The Time Range and View menus advertise the same shortcuts. `Esc` on Explore sections returns to Overview; on dashboard sections it clears the selected day first, then the artist filter.

The app menu includes About (custom credits with the local-only privacy line), Settings… (`⌘,`), Services, Hide/Hide Others/Show All, and Quit. Window includes Minimize (`⌘M`), Zoom, Bring All to Front, and the standard window list; View includes Enter Full Screen (`Ctrl-⌘-F`). The Help menu is fully local and offers Listening History Help (Quick Start), Privacy & Data, and Reveal README — no external URLs or network calls.

### App bundle and icon

`run.command` copies `macos/Resources/AppIcon.icns` into `Contents/Resources/AppIcon.icns` and sets `CFBundleIconFile` = `AppIcon`, `LSApplicationCategoryType` = `public.app-category.music`, and `NSHumanReadableCopyright` in `Info.plist` alongside the existing version fields and bundle identifier. `macos/Resources/AppIcon-512.png` is the optional source preview used for About/documentation. No `NSRequiresAquaSystemAppearance` key is set.

## Sections

> **Status:** Navigation currently enables Overview, Calendar, Songs, Artists, Albums, and Playlists. Timeline, Discovery, Insights, Replay, and Statistics remain WIP entries disabled in the sidebar/Go menu until their views are complete.

### Overview

- **Data source**: Home metrics, charts, rankings, and playlists query the generation's `listening.duckdb` when available (coverage-aware, with prior-period comparisons only on matched coverage), and fall back to the `dashboard.json` rows when no database is present.
- **Ranges**: 7 / 30 / 90 days and All Time relative to the snapshot, inclusive. Fixed ranges end at `endDate`; All Time spans the earliest recorded row through `endDate` (actual snapshot bounds) and its header shows that span and day count. Sparse coverage is labeled `Active X of Y days (Z%)`.
- **Adaptive chart buckets**: 7 / 30 / 90-day charts keep one bar per day. All Time uses daily bars up to 120 days, calendar month buckets up to about three years, and calendar year buckets beyond that, including zero-time months/years. Bucket milliseconds sum to the exact window total; hover tooltips show actual date spans; the KPI peak day stays the best real day from daily data.
- **Totals and attribution**: the total KPI is `PROVISIONAL RECORDED TIME` (summed playback-end segment durations, no deduplication/stitching/caps). Totals sum integer milliseconds first and convert/round to displayed minutes once. `null` genre becomes an explicit `Unknown genre` bucket; `null` artist time becomes an `Unassigned artist` row with its own time, share, active days, explanation, tooltip/accessibility help, and click-to-filter behavior. It counts toward totals/charts/filters/genre shares but is excluded from ranked artists and unique-artist counts.
- **Ranked lists**: artists show at most the top 10 (with `Showing top 10 of N ranked artists`; a selected artist outside the cap is pinned and labeled). Genres show the top named genres plus `Unknown genre` when present, with remaining lower-frequency genres folded into one `Other` slice whose tooltip/legend reports how many genres it groups. Rows are reused across re-renders.
- **Filters**: click an artist row (or the distinct unassigned row) to filter chart, KPIs, genre details, and day detail; click again, press `Esc`, or use `Show All`/`Reset`/the filter chip to clear. Genre rows and donut segments cross-highlight on hover. The `⌘F` artist finder completes against ranked artists in the current period and matches exact or containing names (case-insensitive). An artist filter carries over when that artist has time in the next range/period; switching to a range where it has no time drops it.
- **Day drilldown**: on daily charts, click a bar to open the inline day-detail panel below the chart; click the same bar again or use its close button (`Esc`) to clear. The panel has previous/next day buttons, shows total/artists/songs/unassigned metrics, song rows (initial 15 with Show all), artist rows (initial 8 with Show all), reason rows and status banners from `days.json`, and falls back to `dashboard.json` artist aggregates when `days.json` is missing (or during off-main load). Song rows are plays-first when `days.json` carries exact Daily Tracks counters (`plays`/`skips`): bars and order use plays, time stays as a subtle secondary line, skips are noted, and unmatched rows show `— plays`. Dates without Daily Tracks coverage fall back honestly to time-sorted rows with a `time · play counts not covered` caption instead of treating PLAY_END segments as plays. Clicking an artist row in the drilldown toggles the artist filter. On the focused daily chart, `←` / `→` select or step the selected day, `Return` / `Space` selects the hovered bar (or the last day), and `Esc` clears the selected day before clearing any artist filter. Drilldown selection is kept only while the chart remains daily and still contains that day; changing granularity clears it.

### Playlists and library history

The Playlists section loads `library_insights.json` (with `library_extended` charts when present) and the private DuckDB snapshot when available. It presents library totals, playlist history/overlap, growth by month or year, genre/composition breakdowns, favorites/activity, and listening attribution, with honest empty or unavailable states when the optional handoff is absent.

### Calendar and Timeline

The Calendar destination (former `years` route) is a reverse-chronological, infinite-scroll virtualized Metal journal across all active listening years, with a sticky month header, year/month navigation pills, hover readout, day selection, and a right-hand day inspector. Timeline (`eras`) shows modeled eras from `eras.json` when its validation total matches the snapshot, with keyboard `←` / `→`, `Home` / `End`, and `Return` navigation; coverage gaps are hatched as unobserved rather than modeled as eras. Boundaries are exploratory and depend on analysis settings.

### Insights

Reads `replay.json` plus optional matching `insights.json`. Shows recorded coverage for the selected period, ranked insight cards with kind badges, evidence/comparison text, and an **Open Replay** action on the view and each card (opens Replay at that period). The period bar provides older/newer buttons, a period menu picker, a `Latest` shortcut when not on the newest period, position text, and clickable timeline chips for every archived period. `←` / `→` and `[` / `]` move older/newer when the view has focus; kind filter pills (All plus available signal kinds) reversibly filter the current period, and empty periods offer a jump to the nearest period with signals or Open Replay.

### Replay

Immersive chaptered story deck built from `replay.json` (`ReplayStoryBuilder` derives chapters from period metrics, ranks, daily series and optional insights). Header year/month chips select periods; `←` / `→` step chapters, `↑` / `↓` move older/newer periods, `Home` / `End` jump to first/last chapter, `R` restarts the story, and footer buttons provide previous/next/restart. `Esc` returns to Overview from the section level. Chapter reveals and transitions honor Reduce Motion.

### Statistics

Period-scoped (`all`, years, months from `statistics.json`) top 100 artists and songs. Period controls step older/newer or pick from a period menu, sort the displayed results by Plays / Time / Skips / Name, and search within the displayed top 100 per list (case/diacritic/width-insensitive; `Esc` or Clear restores all). Rank cards expand between the default top 20 rows and all results (when no search is active). The summary shows recorded plays, skips, time and active days for the selected period. A missing `statistics.json` shows an expected-path card with a Copy button (no copying of ranking rows).

### Songs

Dedicated all-time Song Explorer destination backed by `songs.json` beyond the top 100. Search matches every song title/artist (tokens, case/diacritic/width-folded; `Esc` or Clear restores all), sort by Plays / Time / Skips / Title (Plays default). Selecting a song shows total plays/skips/time, highlights (peak month, first seen), a **behavior view** (plays/skips/repeat-play summary, skip rate, completion/skip-backs when Play Activity matched, sample confidence), a year×month heatmap with Plays / Skips / Replays modes, numeric cell labels, a no-data vs recorded-zero distinction, text legend and action-driven hover details (no idle animation), plus the month-by-month table. A **Patterns** strip surfaces clickable outlier findings (Most skipped, Most replayed, Held to the end, Skip-backs) with thresholds/sample sizes in tooltips and accessibility help; clicking selects that song (clearing a hiding search) in the detail pane. Missing/invalid/uncovered `song_behavior.json` states are distinct and honest; missing/invalid `songs.json` shows an empty state with expected path and Copy button. Missing `song_behavior.json` suggests `just song-behavior`.

### Discovery

Seed-based similar-song exploration from `discovery.json` (ranked by cosine similarity between listening-history embeddings, not audio analysis). Search any song title, artist or album; matches are grouped by exact normalized known artist + title (unknown artists are never merged), capped at 12 groups with expandable disambiguated versions. Choosing a seed shows its ranked neighbors with scores/meters and an explanatory box; the arrow button on a neighbor pivots to it as the new seed, and `Back to …` returns through the last 12 seeds. With no seed selected, up to three starter suggestions appear. Missing `discovery.json` shows the `just discovery` command with Copy.

## Caching, performance and privacy

- Heavy sibling JSON decoding and indexing runs off the main actor: `days.json` uses `DayDetailLoadCache.shared` keyed by file device/inode/mtime/size with generation tokens to discard stale results; Statistics and Songs destinations preload in background when launching from `dashboard.json` and reuse `StatisticsLoadCache` / `SongExplorerLoadCache` by path, modification date and size.
- Views and caches are reused rather than rebuilt: Statistics and Songs destinations are cached across section switches, artist/unassigned/genre/day-detail row views are reused, pre-folded/pre-sorted song index avoids re-folding per keystroke/sort, rankings sort caches are keyed by period/sort, and Metal charts render on demand with zero idle redraws using a shared device/command queue/shader library and buffer rings.
- Dashboard window session state (clamped window frame, active section, Overview range and period bounds, sidebar collapsed flag) is stored locally in UserDefaults under `amstats.sessionState` and restored on the next launch. Only structural values are saved — never artist names, search queries or other labels — and invalid/corrupt/offscreen values safely fall back to defaults. A saved sidebar state takes precedence over the Settings "start collapsed" preference; Cmd+0 Reset only resets the active view, not the saved frame or sidebar state.
- Analysis stays offline and no background tracker is used: the app reads the snapshot and sibling files you point it at on launch, and imports run offline (`UV_OFFLINE=1`). An optional **Fetch missing artwork from Apple** switch (default on on Welcome/Import, adjustable anytime in Settings → Privacy) fetches covers only for displayed items missing local art by sending solely validated numeric Apple Music catalog IDs to `https://itunes.apple.com/lookup` and downloading images from `https://*.mzstatic.com` (rate-limited, deduplicated, cached privately under `artwork/remote/`). No titles, artists, albums, or bulk lists are sent, and network artwork fetching is disabled during imports, tests, headless checks, and captures. `itunes-fetch` remains a separate explicit CLI recipe. Tests use only synthetic fixtures; private `analysis/local/` data is never bundled.

## Verify and test

Tests use only synthetic fixture data in `macos/Tests/ListeningHistoryTests/Fixtures/synthetic_snapshot.json` and temporary synthetic JSON files; no real snapshot is needed or printed.

```sh
# Run Swift tests via the root justfile (uses local Xcode developer dir if present)
just test-swift
# or directly with Xcode's developer dir supplying XCTest
fish -c 'cd macos && env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test'

# Loader + Metal/shader smoke check on the synthetic fixture (prints only counts/totals, never names)
fish -c 'macos/run.command --verify "$PWD/macos/Tests/ListeningHistoryTests/Fixtures/synthetic_snapshot.json"'

# Verify the real app against the active generation (or legacy flat if no current.json)
just verify

# Deterministic headless layout captures
macos/run.command --snapshot /absolute/path/to/dashboard.json --capture-dir /absolute/path/to/out

# All Python + Swift tests
just test
```

To check a real snapshot without emitting any names, run `--verify` with its absolute path (literal) or use `just verify` for the active generation; it reports only load status, counts, durations, Metal device, and shader source kind.

## Limitations

- Recorded `PLAY_END` durations are provisional segment time, not deduplicated plays, sessions, or track-stitched listens.
- Overview prefers the generation's `listening.duckdb` when present and falls back to the handed-off aggregate rows; library/playlist membership is not inferred from listening rows. Replay, Insights, Statistics, Song explorer and Discovery depend on their separate optional sibling handoffs and show missing states without them.
- Artist primary genre labels are the highest-total genre for that artist across the loaded snapshot; rows with missing genre remain in the explicit `Unknown genre` bucket.
- Sibling files only resolve beside a snapshot named `dashboard.json`; a custom-named snapshot loads alone (legacy day fallback, no eras/replay/statistics/songs/discovery).
- Precompiled `default.metallib` requires the Metal offline toolchain at build time; without it the app compiles the bundled shader source at runtime.
- macOS 14.0+ and a Metal-capable Mac are required. This is a local single-user desktop visualization, not a server or multi-user service.
