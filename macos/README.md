# Listening History — macOS (Swift + AppKit + Metal)

Native macOS desktop app built only under `macos/` with Swift 6, AppKit, MetalKit, and Metal. It is a separate production app derived from `.archive/prototypes/swift-metal/` (the prototype remains intact there). No web server is used and no private listening data is bundled.

## Run

From the repository root (or any working directory):

```sh
macos/run.command
```

`run.command` builds the release binary, assembles `.build/ListeningHistory.app` with bundle identifier `com.meizuflux.amstats.listeninghistory`, precompiles `ChartShaders.metal` into `default.metallib` when the Metal offline toolchain is available (otherwise it bundles the `.metal` source for runtime compilation), ad-hoc signs the app, and launches it.

By default the launcher passes the absolute path of the shared handoff snapshot:

```text
<repo>/analysis/local/dashboard.json
```

Pass another snapshot explicitly with an absolute path:

```sh
macos/run.command /absolute/path/to/dashboard.json
# or
macos/run.command --snapshot /absolute/path/to/dashboard.json
```

Build and open the dashboard directly from an Apple Music export folder without any clicking:

```sh
macos/run.command --input temp
# force a rebuild into a different output directory
macos/run.command --input temp --data-dir local/research --generate
# run the import pipeline headlessly and exit (no window)
macos/run.command --input temp --import-only
```

When `--input` is supplied, a valid `<data-dir>/dashboard.json` is reopened immediately (fast path) unless `--generate` or `--import-only` is set. Otherwise the app resolves the export folder (relative paths check the working directory first, then the repository root), shows the native Import screen with step-by-step progress and an aggregate-only streaming log, runs the offline pipeline into `<data-dir>` (default `analysis/local`), validates the produced `dashboard.json`, and then transitions straight into the dashboard. All sibling files in that data directory (`days.json`, `replay.json`, `insights.json`, `statistics.json`, `songs.json`, optional `song_behavior.json`, `eras.json`, optional `discovery.json`) are discovered automatically. `--skip-discovery` omits the optional ML discovery step.

`just run` is the root recipe wrapper: it builds `analysis/local/dashboard.json` and `days.json` from `temp` first if the snapshot is missing, then invokes the launcher. `just dev` runs the debug watcher (`macos/dev.py`) on a snapshot (default `analysis/local/dashboard.json`) and relaunches on Swift/Metal source edits.

To try the app without a real Apple Music export, generate the synthetic demo dataset and launch
it from its ignored directory:

```sh
just demo
macos/run.command "$PWD/analysis/local/demo/data/dashboard.json"
# or verify headlessly first:
macos/run.command --verify "$PWD/analysis/local/demo/data/dashboard.json"
```

The demo export, snapshot, `days.json`, and optional sibling analysis files all live under
`analysis/local/demo/` and are fictional/synthetic; they never replace the real
`analysis/local/dashboard.json` or read `temp/`.

The app deliberately does not also look for a bundled dataset. If the snapshot is missing or invalid, the window shows the supplied path and concrete instructions for generating or passing the shared handoff instead of silently rendering synthetic or empty data.

The app deliberately does not bundle a dataset. On launch with no usable snapshot it shows a native Welcome screen instead of an error wall.

### Welcome and import flow

- **Welcome** explains the local-only, private listening observatory, notes that no data is bundled, and offers "Import Apple Music Export Folder…", "Open Dashboard Snapshot…", and (when present) "Use existing analysis/local". Recent sources are stored in `UserDefaults` and can be reopened with one click or from File → Open Recent.
- Drag an export folder or `.json` snapshot onto the Welcome window. Invalid types, missing folders, wrong export layout, and invalid snapshots show clear inline errors without ever rendering partial data.
- **Import** lists every pipeline step (Dashboard + days, Replay, Insights, Statistics, Songs, Listening eras, optional Discovery), streams aggregate-only script output, and provides Cancel, Retry, error details, and "Open Data Folder" / "Open Dashboard" on success. Cancel terminates the active child process. Every pipeline process is forced offline (`UV_OFFLINE=1`); nothing is sent over the network.
- The File menu exposes Import Export Folder… (`⌘I`), Open Snapshot… (`⌘O`), Open Recent, Close Window (`⌘W`), and Reveal Data Folder. The standard Edit menu (Undo/Redo, Cut/Copy/Paste, Paste and Match Style, Delete, Select All) works in every text field, search field, and the Settings window. `Esc`, range shortcuts, and the rest of the dashboard menus work unchanged once the dashboard opens.

### CLI flags

`ListeningHistory` parses these arguments directly (the launcher forwards them). `--flag=value` forms are also accepted:

- Positional snapshot path, or `--snapshot <path>`.
- `--input <folder>`: Apple Music export folder (absolute, or relative to the current directory / repository root).
- `--data-dir <dir>`: pipeline output directory. The default is `<repo>/analysis/local`; relative values resolve against the repository root.
- `--generate`: force the pipeline to run even when `<data-dir>/dashboard.json` already exists. With no `--input`, uses `<repo>/temp`.
- `--no-generate`: never run the pipeline; only use an existing snapshot.
- `--skip-discovery`: skip the optional `discovery.py` step (requires the `ml` extra when run through `uv`).
- `--import-only`: run the pipeline headlessly, validate `dashboard.json`, print aggregate progress, and exit with status 0/1 without opening a window.
- `--verify`: resolves/generates the snapshot (including from `--input`/`--generate`), loads it, checks the Metal engine, and prints an aggregate-only JSON report (row count, schema/endDate, 7/30/90/all-time millisecond and minute totals, all-time day/active-day/chart-bucket/granularity stats, 30-day artist/genre counts and unassigned totals, Metal device name, shader source kind). It never prints artist or genre names. Exits non-zero on load/import error or unavailable Metal. Pipeline progress goes to stderr so stdout stays parseable JSON.
- `--capture-dir <dir>`: resolves/generates the snapshot the same way, then runs a headless (`activationPolicy = .prohibited`) render pass that writes 2× PNG captures into the directory: overview at 1140×854 and 900×660, collapsed-sidebar overview at 900×660, eras at both sizes, discovery at 1140×854, replay at both sizes, and an overview day-drilldown at both sizes (using `days.json` synchronously when present, selecting the last day with unknown artist or the peak day). Exits non-zero on load, import, or capture error.

`--verify` example through the launcher:

```sh
just verify
# or against a specific snapshot:
macos/run.command --verify /absolute/path/to/dashboard.json
# or build from an export, verify, and capture without clicking:
macos/run.command --input temp --data-dir local/demo --verify
macos/run.command --input temp --data-dir local/demo --capture-dir /tmp/captures
```

The import pipeline runs the repository scripts with explicit paths and stays offline:

1. `analysis/dashboard.py --input <export> --output <data-dir>/dashboard.json --days-output <data-dir>/days.json`
2. `analysis/replay.py --input <export> --output <data-dir>/replay.json`
3. `analysis/insights.py --input <data-dir>/replay.json --output <data-dir>/insights.json`
4. `analysis/statistics_export.py --input <export> --output <data-dir>/statistics.json --weekdays`
5. `analysis/song_explorer.py --input <export> --output <data-dir>/songs.json`
6. `analysis/song_behavior.py --input <export> --output <data-dir>/song_behavior.json`
7. `analysis/eras.py --input <export> --output-prefix <data-dir>/eras`
8. optional `analysis/discovery.py --input <export> --output <data-dir>/discovery.json` (best-effort, skipped on failure or with `--skip-discovery`)

Python resolution prefers `analysis/.venv/bin/python` when executable; otherwise it finds `uv` on `PATH` plus fallback locations (`~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`) and runs `uv run --project analysis [--extra ml] python`. The repository root is resolved from `AM_STATS_ROOT` (exported by `run.command`), then by walking up from the working directory, then from the executable/bundle location looking for `analysis/` and `justfile`.

`--verify` and `--capture-dir` with `--input` resolve/generate the snapshot first; they print only aggregate pipeline and verification output (never private listening values).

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

Siblings are discovered only beside a snapshot literally named `dashboard.json`; for any other snapshot filename they are treated as absent. All are read-only and optional; a missing or invalid file never crashes the app.

Sibling handoffs carry a `through` date from their own source coverage. The dashboard `endDate` reflects Play Activity, while Daily Tracks aggregates (`replay.json`, `statistics.json`, `songs.json`) can end earlier. A sibling is accepted when its `through` is a supported ISO `YYYY-MM-DD` date on or before the dashboard `endDate` (and `insights.json` shares `replay.json`'s `through`). Future dates, malformed dates, or unsupported schema versions are treated as invalid/missing; stale siblings may keep their own earlier cutoff.

| File | Produced by | Used by / fallback |
| --- | --- | --- |
| `days.json` | `just dashboard` / `analysis/dashboard.py --days-output` | Overview day drilldown (`schemaVersion` 1: `days` keyed by ISO day with title, album, artist, genre, reason, milliseconds). Missing/invalid → honest legacy fallback to `dashboard.json` aggregates only (artists/unassigned; no song titles or reason codes). Loaded off-main when present; a loading state is shown while decoding. |
| `eras.json` | `just eras` (`analysis/eras.py`) | Listening eras timeline. Validated against the dashboard's all-time recorded total (`validation.actual_recorded_ms`); mismatch or missing/invalid rejects the report, the sidebar Eras item is disabled, and the section shows an empty state. Supports detailed and compact era blocks; optional fields stay optional. |
| `replay.json` | `just replay` (`analysis/replay.py`) | Replay and Insights archive (schema 1: `through` + daily-track monthly/yearly `periods` with artists, songs, albums, genres, daily series). Missing/invalid → Replay shows a missing-archive card; Insights shows its missing-archive card. |
| `insights.json` | `just replay` or `just insights` (`analysis/insights.py`) | Ranked signals for Insights/Replay. Optional: only used when schema 1, its `through` matches `replay.json`, and insight periods exist in the replay periods; otherwise Insights still browses periods with no signals. |
| `statistics.json` | `just statistics` (`analysis/statistics_export.py --weekdays`) | Statistics → Rankings (schema 1, top 100 artists/songs per period, including `all`; Daily Tracks aggregates excluding explicit radio). Missing/invalid → missing-handoff card with expected path and Copy button. |
| `songs.json` | `just songs` (`analysis/song_explorer.py`) | Statistics → Song explorer (all songs with monthly plays, skips and milliseconds). Missing/invalid → in-mode missing state; the rest of Statistics still works. |
| `song_behavior.json` | `just song-behavior` or `just songs` (`analysis/song_behavior.py`) | Optional per-song behavior sibling for Song Explorer (summary, behavior heatmap, patterns/outliers). Missing/invalid/uncovered states are shown honestly; Song Explorer still works without it. |
| `discovery.json` | `just discovery` (`analysis/discovery.py`, needs `--extra ml`) | Discovery (schema 1, unique tracks with neighbor IDs that must exist in the file; scores finite in -1…1). Missing/invalid → "Discovery not found" card showing the `just discovery` command and Copy button. |
| `weekly_profile.json` / `.md` | `analysis/weekly_profile.py` | Optional offline analysis report that may sit in `analysis/local/`; the macOS app does not load it. |

Regenerate `eras.json`, `insights.json`, `days.json`, etc. from the same export; a matching total alone cannot establish identical data.

## Navigation and shortcuts

The compact native sidebar has two groups:

- **Library**: Overview, Years, Listening eras.
- **Explore**: Insights, Replay, Statistics, Discovery.

It collapses from 192 pt (labels) to 56 pt (icons only) with the header button, View → Toggle Sidebar, `⌘\`, or `Ctrl-⌘-S`, respecting Reduce Motion. Years and Listening eras are disabled when no dated records or valid `eras.json` are available.

Global window shortcuts (dashboard sections): `⌘1` / `⌘2` / `⌘3` / `⌘4` select 7 / 30 / 90 days / All Time, `⌘0` resets range/filter/day (or returns from another section to Overview), `⌘F` focuses the artist finder, and `⌘\` / `Ctrl-⌘-S` toggles the sidebar. View also lists section navigation shortcuts: `⇧⌘1` Overview, `⇧⌘2` Years, `⇧⌘3` Listening eras, `⇧⌘4` Insights, `⇧⌘5` Replay, `⇧⌘6` Statistics, `⇧⌘7` Discovery, and `⇧⌘8` Library; these no-op/disable when no dashboard is open or a section is unavailable. The Time Range and View menus advertise the same shortcuts. `Esc` on Explore sections returns to Overview; on dashboard sections it clears the selected day first, then the artist filter.

The app menu includes About (custom credits with the local-only privacy line), Settings… (`⌘,`), Services, Hide/Hide Others/Show All, and Quit. Window includes Minimize (`⌘M`), Zoom, Bring All to Front, and the standard window list; View includes Enter Full Screen (`Ctrl-⌘-F`). The Help menu is fully local and offers Listening History Help (Quick Start), Privacy & Data, and Reveal README — no external URLs or network calls.

### App bundle and icon

`run.command` copies `macos/Resources/AppIcon.icns` into `Contents/Resources/AppIcon.icns` and sets `CFBundleIconFile` = `AppIcon`, `LSApplicationCategoryType` = `public.app-category.music`, and `NSHumanReadableCopyright` in `Info.plist` alongside the existing version fields and bundle identifier. `macos/Resources/AppIcon-512.png` is the optional source preview used for About/documentation. No `NSRequiresAquaSystemAppearance` key is set.

## Sections

### Overview

- **Ranges**: 7 / 30 / 90 days and All Time relative to the snapshot, inclusive. Fixed ranges end at `endDate`; All Time spans the earliest recorded row through `endDate` (actual snapshot bounds) and its header shows that span and day count. Sparse coverage is labeled `Active X of Y days (Z%)`.
- **Adaptive chart buckets**: 7 / 30 / 90-day charts keep one bar per day. All Time uses daily bars up to 120 days, calendar month buckets up to about three years, and calendar year buckets beyond that, including zero-time months/years. Bucket milliseconds sum to the exact window total; hover tooltips show actual date spans; the KPI peak day stays the best real day from daily data.
- **Totals and attribution**: the total KPI is `PROVISIONAL RECORDED TIME` (summed playback-end segment durations, no deduplication/stitching/caps). Totals sum integer milliseconds first and convert/round to displayed minutes once. `null` genre becomes an explicit `Unknown genre` bucket; `null` artist time becomes an `Unassigned artist` row with its own time, share, active days, explanation, tooltip/accessibility help, and click-to-filter behavior. It counts toward totals/charts/filters/genre shares but is excluded from ranked artists and unique-artist counts.
- **Ranked lists**: artists show at most the top 10 (with `Showing top 10 of N ranked artists`; a selected artist outside the cap is pinned and labeled). Genres show the top named genres plus `Unknown genre` when present, with remaining lower-frequency genres folded into one `Other` slice whose tooltip/legend reports how many genres it groups. Rows are reused across re-renders.
- **Filters**: click an artist row (or the distinct unassigned row) to filter chart, KPIs, genre details, and day detail; click again, press `Esc`, or use `Show All`/`Reset`/the filter chip to clear. Genre rows and donut segments cross-highlight on hover. The `⌘F` artist finder completes against ranked artists in the current period and matches exact or containing names (case-insensitive). An artist filter carries over when that artist has time in the next range/period; switching to a range where it has no time drops it.
- **Day drilldown**: on daily charts, click a bar to open the inline day-detail panel below the chart; click the same bar again or use its close button (`Esc`) to clear. The panel has previous/next day buttons, shows total/artists/songs/unassigned metrics, song rows (initial 15 with Show all), artist rows (initial 8 with Show all), reason rows and status banners from `days.json`, and falls back to `dashboard.json` artist aggregates when `days.json` is missing (or during off-main load). Song rows are plays-first when `days.json` carries exact Daily Tracks counters (`plays`/`skips`): bars and order use plays, time stays as a subtle secondary line, skips are noted, and unmatched rows show `— plays`. Dates without Daily Tracks coverage fall back honestly to time-sorted rows with a `time · play counts not covered` caption instead of treating PLAY_END segments as plays. Clicking an artist row in the drilldown toggles the artist filter. On the focused daily chart, `←` / `→` select or step the selected day, `Return` / `Space` selects the hovered bar (or the last day), and `Esc` clears the selected day before clearing any artist filter. Drilldown selection is kept only while the chart remains daily and still contains that day; changing granularity clears it.

### Library growth cards

The Library section reads the private sibling `library_insights.json` handoff (`just library-insights`, schemaVersion 1 additive timeline extension). Its **Growth timeline** card charts tracks, albums, artists, playlists, and favorites (the last from Favorites `Last Modified`) by year or month with custom dark pill controls; artists remain year-only and empty series show honest per-metric messages. **Activity** adds an **Activity over time** diverging chart of added vs. removed tracks and playlists by year or month (legend, tooltip and accessibility labels) above the yearly detail and transaction-type lists.

### Years and Listening eras

Years lists calendar years with recorded time as preview tiles; Listening eras shows modeled eras from `eras.json` when its validation total matches the snapshot. Each tile shows the top known artist and the period's activity in 18 equal slices scaled to that tile's peak with square-root compression; a coverage gap starts a separate period. Selecting a tile or era filters Overview to that period's dates (overriding the range control) and can show the largest gain in share of recorded time between adjacent eras. In the Listening eras section, the timeline supports clicking an era and keyboard `←` / `→` to step, `Home` / `End` to jump to first/last, and `Return` when nothing is selected; coverage gaps are hatched as unobserved rather than modeled as eras. Boundaries are exploratory and depend on analysis settings.

### Insights

Reads `replay.json` plus optional matching `insights.json`. Shows recorded coverage for the selected period, ranked insight cards with kind badges, evidence/comparison text, and an **Open Replay** action on the view and each card (opens Replay at that period). The period bar provides older/newer buttons, a period menu picker, a `Latest` shortcut when not on the newest period, position text, and clickable timeline chips for every archived period. `←` / `→` and `[` / `]` move older/newer when the view has focus; kind filter pills (All plus available signal kinds) reversibly filter the current period, and empty periods offer a jump to the nearest period with signals or Open Replay.

### Replay

Immersive chaptered story deck built from `replay.json` (`ReplayStoryBuilder` derives chapters from period metrics, ranks, daily series and optional insights). Header year/month chips select periods; `←` / `→` step chapters, `↑` / `↓` move older/newer periods, `Home` / `End` jump to first/last chapter, `R` restarts the story, and footer buttons provide previous/next/restart. `Esc` returns to Overview from the section level. Chapter reveals and transitions honor Reduce Motion.

### Statistics and Song explorer

- **Mode switch**: `Rankings | Song explorer` segmented control; Song explorer shows its song count.
- **Rankings**: period-scoped (`all`, years, months from `statistics.json`) top 100 artists and songs. Period controls step older/newer or pick from a period menu, sort the displayed results by Plays / Time / Skips / Name, and search within the displayed top 100 per list (case/diacritic/width-insensitive; `Esc` or Clear restores all). Rank cards expand between the default top 20 rows and all results (when no search is active). The summary shows recorded plays, skips, time and active days for the selected period. A missing `statistics.json` shows an expected-path card with a Copy button (no copying of ranking rows).
- **Song explorer**: searchable all-time catalog from `songs.json` beyond the top 100; search matches every song title/artist (tokens, case/diacritic/width-folded; `Esc` or Clear restores all), sort by Plays / Time / Skips / Title (Plays default). Selecting a song shows total plays/skips/time, highlights (peak month, first seen), a **behavior view** (plays/skips/repeat-play summary, skip rate, completion/skip-backs when Play Activity matched, sample confidence), a year×month heatmap with Plays / Skips / Replays modes, numeric cell labels, a no-data vs recorded-zero distinction, text legend and action-driven hover details (no idle animation), plus the month-by-month table. A **Patterns** strip surfaces clickable outlier findings (Most skipped, Most replayed, Held to the end, Skip-backs) with thresholds/sample sizes in tooltips and accessibility help; clicking selects that song (clearing a hiding search) in the detail pane. Missing/invalid/uncovered `song_behavior.json` states are distinct and honest; missing/invalid `songs.json` shows an in-mode missing state with expected path and Copy button. Missing `song_behavior.json` suggests `just song-behavior`.

### Discovery

Seed-based similar-song exploration from `discovery.json` (ranked by cosine similarity between listening-history embeddings, not audio analysis). Search any song title, artist or album; matches are grouped by exact normalized known artist + title (unknown artists are never merged), capped at 12 groups with expandable disambiguated versions. Choosing a seed shows its ranked neighbors with scores/meters and an explanatory box; the arrow button on a neighbor pivots to it as the new seed, and `Back to …` returns through the last 12 seeds. With no seed selected, up to three starter suggestions appear. Missing `discovery.json` shows the `just discovery` command with Copy.

## Caching, performance and privacy

- Heavy sibling JSON decoding and indexing runs off the main actor: `days.json` uses `DayDetailLoadCache.shared` keyed by file device/inode/mtime/size with generation tokens to discard stale results; Statistics/Song explorer preload in background when launching from `dashboard.json` and reuse `StatisticsLoadCache` / `SongExplorerLoadCache` by path, modification date and size.
- Views and caches are reused rather than rebuilt: the Statistics view (including its Song explorer) is cached across section switches, artist/unassigned/genre/day-detail row views are reused, pre-folded/pre-sorted song index avoids re-folding per keystroke/sort, rankings sort caches are keyed by period/sort, and Metal charts render on demand with zero idle redraws using a shared device/command queue/shader library and buffer rings.
- Dashboard window session state (clamped window frame, active section, Overview range and period bounds, sidebar collapsed flag) is stored locally in UserDefaults under `amstats.sessionState` and restored on the next launch. Only structural values are saved — never artist names, search queries or other labels — and invalid/corrupt/offscreen values safely fall back to defaults. A saved sidebar state takes precedence over the Settings "start collapsed" preference; Cmd+0 Reset only resets the active view, not the saved frame or sidebar state.
- The app has no background tracker or network access: it only reads the snapshot and sibling files you point it at on launch. `itunes-fetch` is a separate explicit offline-except-network analysis recipe, not part of the app. Tests use only synthetic fixtures; private `analysis/local/` data is never bundled.

## Verify and test

Tests use only synthetic fixture data in `macos/Tests/ListeningHistoryTests/Fixtures/synthetic_snapshot.json` and temporary synthetic JSON files; no real snapshot is needed or printed.

```sh
# Run Swift tests via the root justfile (uses local Xcode developer dir if present)
just test-swift
# or directly with Xcode's developer dir supplying XCTest
fish -c 'cd macos && env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test'

# Loader + Metal/shader smoke check on the synthetic fixture (prints only counts/totals, never names)
fish -c 'macos/run.command --verify "$PWD/macos/Tests/ListeningHistoryTests/Fixtures/synthetic_snapshot.json"'

# Verify the real app against analysis/local/dashboard.json (aggregate output only)
just verify

# Deterministic headless layout captures
macos/run.command --snapshot /absolute/path/to/dashboard.json --capture-dir /absolute/path/to/out

# All Python + Swift tests
just test
```

To check a real snapshot without emitting any names, run `--verify` with its absolute path; it reports only load status, counts, durations, Metal device, and shader source kind.

## Limitations

- Recorded `PLAY_END` durations are provisional segment time, not deduplicated plays, sessions, or track-stitched listens.
- The Overview visualizes the handed-off aggregate rows only; library/playlist membership is intentionally out of scope. Replay, Insights, Statistics, Song explorer and Discovery depend on their separate optional sibling handoffs and show missing states without them.
- Artist primary genre labels are the highest-total genre for that artist across the loaded snapshot; rows with missing genre remain in the explicit `Unknown genre` bucket.
- Sibling files only resolve beside a snapshot named `dashboard.json`; a custom-named snapshot loads alone (legacy day fallback, no eras/replay/statistics/songs/discovery).
- Precompiled `default.metallib` requires the Metal offline toolchain at build time; without it the app compiles the bundled shader source at runtime.
- macOS 14.0+ and a Metal-capable Mac are required. This is a local single-user desktop visualization, not a server or multi-user service.
