# Listening History — macOS (Swift + AppKit + Metal)

Native macOS desktop app built under `macos/` with Swift 6, AppKit, MetalKit, and Metal. No web server is used and no private listening data is bundled.

## Run

From the repository root:

```sh
macos/run.command
```

`run.command` builds the release binary, assembles `.build/ListeningHistory.app` with bundle identifier `com.meizuflux.amstats.listeninghistory`, precompiles `ChartShaders.metal` into `default.metallib` when the Metal offline toolchain is available (otherwise it bundles the `.metal` source for runtime compilation), ad-hoc signs the app, and launches it. Arguments pass through unchanged.

On a bare launch (no positional snapshot and no `--input`/`--import-only`), the app resolves the data directory (default `<repo>/analysis/local`, or `--data-dir DIR`):

- If `<data-dir>/current.json` exists, it points to `snapshots/<UUID>/listening.duckdb`. The app validates that generation's `manifest.json` and database asset before opening it; an unreadable, incomplete, or mismatched `current.json` is an error and does not fall back to a flat file.
- Only when `current.json` is absent does the app resolve the manual flat `<data-dir>/listening.duckdb`.
- If neither is valid, the app shows the native Welcome/import screen.

Every publication creates a new `<data-dir>/snapshots/<UUID>/` generation (never overwriting an old one), writes `manifest.json`, and atomically replaces `current.json`. Older generations remain on disk for rollback or explicit opening; a failed or cancelled import removes only its incomplete new generation directory. Explicit snapshot paths are always literal.

```sh
macos/run.command                              # bare: current.json generation, else flat database
macos/run.command --data-dir local/research    # bare lookup in another data directory
macos/run.command /absolute/path/to/listening.duckdb
macos/run.command --snapshot /absolute/path/to/listening.duckdb
macos/run.command --input temp                 # import export folder and open dashboard
macos/run.command --input temp --data-dir local/research --generate
macos/run.command --input temp --import-only   # headless import, no window
```

When `--input` is supplied, the app records a source identity from the export folder's canonical path in the generation manifest. A verified current generation matching that path reopens immediately unless `--generate` or `--import-only` is set. A mismatched current generation or flat database cannot prove its source and is regenerated. `--generate` always runs the pipeline into a new generation; with no `--input` and no explicit snapshot it uses `<repo>/temp`. `--no-generate` never runs the pipeline: with `--input` it requires a matching current generation, otherwise it resolves `current.json` or the flat database.

GUI imports resolve the export folder (relative paths check the working directory, then the repository root), show step-by-step progress and an aggregate-only streaming log, run the offline pipeline into a new generation under `<data-dir>`, validate `listening.duckdb`, remove disposable staged core JSON duplicates, update `current.json`, and transition into the dashboard. Core data comes from `listening.duckdb`; optional WIP sibling JSON files (`replay.json`, `insights.json`, `statistics.json`, `song_behavior.json`, `eras.json`, optional `topography.json`, optional `discovery.json`) are discovered automatically. `--skip-discovery` omits only the optional ML discovery step.

`just run` invokes the launcher unchanged. Bare `just run` resolves `current.json` or the flat database; explicit paths and flags pass through literally. `just dev` runs the debug watcher (`macos/dev.py`) and rebuilds/relaunches on Swift/Metal edits; `just dev "/path/to/listening.duckdb"` uses that path literally. Standalone analysis modules remain available via `uv run --project analysis python -m <module>` (see `analysis/README.md`).

To try the app without a real export:

```sh
just demo
macos/run.command "$PWD/analysis/local/demo/data/listening.duckdb"
macos/run.command --verify "$PWD/analysis/local/demo/data/listening.duckdb"
```

The demo data is synthetic and lives under `analysis/local/demo/`; it never replaces the real active generation, flat `analysis/local/listening.duckdb`, or reads `temp/`.

### Welcome and import flow

- **Welcome** lets you choose an Apple Music export folder or ZIP archive, or drag either onto the window.
- **Open** handles saved dashboards and recent sources; you can also drop a `.duckdb` file onto the window.
- **Import** lists every pipeline step (local artwork extraction, Dashboard + days, Replay, Insights, Statistics, Songs, Song behavior, Listening eras, optional Library insights, optional Listening topography, optional Discovery), streams aggregate-only output, and provides Cancel, Retry, error details, and "Open Data Folder" / "Open Dashboard" on success. Every pipeline process runs offline (`UV_OFFLINE=1`).
- The File menu exposes Import Export Folder… (`⌘I`), Open Snapshot… (`⌘O`), Open Recent, Close Window (`⌘W`), and Reveal Data Folder. Standard Edit menu commands work in text/search fields and Settings.

### CLI flags

- Positional snapshot path, or `--snapshot <path>`: literal path; bypasses `current.json`/data-dir resolution.
- `--input <folder>`: Apple Music export folder (absolute, or relative to cwd/repo root). Its canonical path identifies the generation source.
- `--data-dir <dir>`: data directory for generation lookup and pipeline output (default `<repo>/analysis/local`).
- `--generate`: force a new generation and update `current.json`, even when a matching generation exists. With no `--input`, uses `<repo>/temp`.
- `--no-generate`: never run the pipeline; resolve an existing generation or flat database, or error.
- `--skip-discovery`: skip optional ML Discovery (optional `library_insights` and `topography` still run).
- `--show-settings`: open Settings on launch.
- `--import-only`: run the pipeline headlessly into a new generation, validate output, update `current.json`, print aggregate progress, and exit 0/1 without opening a window.
- `--verify`: resolve/generate the snapshot, load it, check the Metal engine, and print aggregate-only JSON (counts, totals, coverage, device, shader source). Never prints artist or genre names; exits non-zero on error or unavailable Metal.
- `--capture-dir <dir>`: resolve/generate the snapshot, then run a headless render pass writing 2× PNG captures at 1140×854, 900×660, and 708×660 (overview, collapsed-sidebar overview, years/calendar, library, songs, day-drilldown).

```sh
just verify
macos/run.command --verify /absolute/path/to/listening.duckdb
macos/run.command --input temp --data-dir local/demo --verify
macos/run.command --input temp --data-dir local/demo --capture-dir /tmp/captures
```

### Import pipeline

The import runs offline, writing `<data-dir>/snapshots/<UUID>/`, validating the staged database, and publishing `manifest.json` + `current.json`:

1. Optional local artwork extraction (`library_artwork`, `playlist_artwork`, `artist_artwork`) into `<generation>/artwork/` (best-effort; skipped on failure).
2. Local Music library metadata (including synchronized iCloud items) is passed to `amstats.identity.reconcile` alongside the export; reconciliation fills missing attribution and writes the staged `listening.duckdb` (including day details and coverage tables). An existing `itunes-lookup/cache.json` under the data directory is passed automatically. Temporary library snapshots and overlays are removed after import. Staged `dashboard.json`, `days.json`, `songs.json`, and `library_insights.json` duplicates are excluded from publication and removed after validation.
3. `amstats.reports.replay --input <export> --output <generation>/replay.json --staged-database <generation>/listening.duckdb`
4. `amstats.reports.insights --input <generation>/replay.json --output <generation>/insights.json`
5. `amstats.metrics.statistics_export --input <export> --output <generation>/statistics.json --weekdays`
6. `amstats.metrics.song_explorer --input <export> --output <generation>/songs.json --staged-database <generation>/listening.duckdb`
7. `amstats.metrics.song_behavior --input <export> --output <generation>/song_behavior.json`
8. `amstats.reports.eras --input <export> --output-prefix <generation>/eras --staged-database <generation>/listening.duckdb`
9. Optional best-effort `amstats.reports.library_insights`, `amstats.metrics.topography`, and `amstats.discovery.discovery` (ML extra; omitted with `--skip-discovery`).

Python resolution prefers `analysis/.venv/bin/python` when executable; otherwise it finds `uv` on `PATH` (plus `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`) and runs `uv run --project analysis [--extra ml] python -m <module>` with `PYTHONPATH=analysis`. The repo root resolves from `AM_STATS_ROOT`, by walking up from cwd, or from the executable/bundle location looking for `analysis/` and `justfile`.

### Snapshot layout and manifests

```text
<data-dir>/
  current.json                 # {"id":"<UUID>"}; atomically replaced on publication
  snapshots/<UUID>/
    manifest.json              # version 3, id, generatedAt, source, optional report metadata, database metadata
    listening.duckdb           # sole core data store (coverage-aware DuckDB snapshot)
    ...                        # optional WIP replay.json, insights.json, statistics.json, song_behavior.json, eras.json, topography.json, discovery.json
    artwork/                   # local artwork manifest/images, playlists/, artists/
  listening.duckdb             # manual flat database, only resolved when current.json is absent
```

The manifest records a SHA-256 digest of the export folder's canonical path. Use `--generate` when replacing data in the same folder. There is one active manifest format (version 3): each managed import requires `listening.duckdb` with schema version 1; core reports (`dashboard`, `days`, `songs`, `library_insights`) are not required or published. Optional WIP sibling reports are verified when present and discovered automatically; legacy manifest versions 1 and 2 are not supported pre-1.0. On managed lookup the app checks generation ID, optional report membership, schema versions, file existence, and positive byte counts; it does not verify per-file SHA-256 digests on open. Prior generations are retained for Open Recent; artwork stays under `<data-dir>/artwork/`.

### Snapshot handoff contract

The schemaVersion 1 `dashboard.json` fixture remains supported for isolated tests and explicit paths: `{"schemaVersion":1,"endDate":"YYYY-MM-DD","rows":[{"date":"YYYY-MM-DD","artist":null,"genre":null,"milliseconds":123}]}`. Rows are positive-integer millisecond aggregates of recorded `AUDIO PLAY_END` durations grouped by local date/artist/genre; unknown attribution is retained. The loader rejects relative paths, missing files, unsupported schema versions, impossible dates, non-positive durations, and malformed rows.

## Sibling JSON files

Core app data is read from `listening.duckdb`; optional WIP JSON siblings resolve beside it. Explicit paths open the supplied database directly, bypassing managed lookup. The database's activity coverage reflects Play Activity while Daily Tracks can have a different cutoff. Publication validates database schema version 1 and base tables, checks ISO dates for optional Daily Tracks reports, and requires matching `through` dates for dependent WIP pairs (Replay/Insights, Song Behavior/Songs coverage).

| File | Produced by | Used by / fallback |
| --- | --- | --- |
| `listening.duckdb` | `amstats.identity.reconcile` / `amstats.import_pipeline` | Sole core data store for Overview, Calendar/day detail, Songs, Artists/Albums, and Library/Playlists. |
| `days.json` | `amstats.reports.dashboard --days-output` | Legacy standalone report only; imports no longer require or publish it. |
| `eras.json` | `amstats.reports.eras` | Listening eras timeline (WIP). Validated against all-time recorded total; mismatch or invalid disables the entry. |
| `replay.json` | `amstats.reports.replay` | Replay and Insights archive (schema 1). Missing/invalid shows a missing-archive card. |
| `insights.json` | `amstats.reports.insights` | Optional ranked signals for Insights/Replay when schema 1 and `through` matches `replay.json`. |
| `statistics.json` | `amstats.metrics.statistics_export --weekdays` | Statistics rankings (schema 1, top 100 per period); missing/invalid shows an expected-path card. |
| `songs.json` | `amstats.metrics.song_explorer` | Legacy standalone report only; imports persist Songs in `listening.duckdb`. |
| `song_behavior.json` | `amstats.metrics.song_behavior` | Optional per-song behavior sibling for Song Explorer; missing/uncovered states are shown honestly. |
| `library_insights.json` | `amstats.reports.library_insights` | Legacy standalone report only; imports persist Library data in `listening.duckdb`. |
| `topography.json` | `amstats.metrics.topography` | Optional listening topography/rhythm data. |
| `discovery.json` | `amstats.discovery.discovery` (needs `--extra ml`) | Discovery data (schema 1, finite scores, valid neighbor IDs); missing/invalid shows an expected-path card. |
| `weekly_profile.json` / `.md` | `amstats.metrics.weekly_profile` | Optional offline analysis report; the app does not load it. |

Regenerate siblings from the same export; a matching total alone cannot establish identical data.

## Navigation, shortcuts and sections

The native sidebar has History (Overview, Calendar, Timeline), Library (Songs, Artists, Albums, Playlists), and Explore (Discovery, Insights, Replay). It collapses from 192 pt to 56 pt with the header button, View → Toggle Sidebar, `⌘\`, or `Ctrl-⌘-S`. Timeline, Discovery, Insights, Replay, and Statistics are disabled WIP entries for now; Calendar is disabled when no dated records exist.

Global shortcuts: `⌘1`/`⌘2`/`⌘3`/`⌘4` select 7/30/90 days/All Time; `⌘0` resets range/filter/day or returns to Overview; `⌘F` focuses the artist finder; `⇧⌘1`–`⇧⌘9` navigate sections where available. `Esc` returns from Explore sections or clears the selected day, then the artist filter.

> **Status:** Navigation enables Overview, Calendar, Songs, Artists, Albums, and Playlists. Timeline, Discovery, Insights, Replay, and Statistics remain WIP entries disabled in the sidebar/Go menu.

### Overview

- **Data source**: Home metrics, charts, rankings, and playlists query `listening.duckdb` (coverage-aware, with prior-period comparisons only on matched coverage).
- **Ranges and charts**: 7/30/90-day and All Time relative to the snapshot, inclusive. Daily bars for short ranges; All Time uses daily bars up to 120 days, calendar months up to about three years, then calendar years, including zero-time buckets. Bucket milliseconds sum to the exact window total; hover tooltips show actual spans; the KPI peak day stays the best real day.
- **Totals and attribution**: `PROVISIONAL RECORDED TIME` sums playback-end segment durations without deduplication/caps. Totals sum integer milliseconds and convert once. Unknown genre becomes `Unknown genre`; unknown artist time becomes an `Unassigned artist` row with its own time, share, active days, explanation, and click-to-filter behavior.
- **Ranked lists and filters**: artists show at most top 10 (a selected artist outside the cap is pinned); genres show top named genres plus `Unknown genre` and an `Other` slice with grouped count. Click an artist row or unassigned row to filter chart, KPIs, genre details, and day detail; click again, press `Esc`, or use Reset/filter chip to clear. `⌘F` artist finder matches ranked artists in the current period. Artist filters carry over only while the artist has time in the next range/period.
- **Day drilldown**: on daily charts, click a bar to open the inline day-detail panel (click again or `Esc` to clear). It shows previous/next day, totals, song/artist rows with Show all, reasons, and status banners from `day_detail`/`day_play_coverage`. Song rows are plays-first when Daily Tracks coverage supplies exact `plays`/`skips`; otherwise they fall back to time-sorted rows with a `time · play counts not covered` caption. Clicking an artist row toggles the filter. Focused chart keys: `←`/`→` step days, `Return`/`Space` selects the hovered/last bar, `Esc` clears the day before the filter. Changing chart granularity clears the selection.

### Playlists and library history

The Playlists section loads available library tables from `listening.duckdb` (plus extended growth data when present): totals, playlist history/overlap, growth by month/year, genre/composition breakdowns, favorites/activity, and listening attribution, with honest empty/unavailable states.

### Calendar and Timeline

Calendar is a reverse-chronological, infinite-scroll virtualized Metal journal across active listening years, with a sticky month header, year/month pills, hover readout, day selection, and a right-hand day inspector. Timeline (`eras`) shows modeled eras from `eras.json` when its validation total matches the snapshot, with `←`/`→`, `Home`/`End`, and `Return` navigation; coverage gaps are hatched as unobserved. Boundaries are exploratory.

### Insights, Replay, and Statistics

- **Insights** reads `replay.json` plus optional matching `insights.json`: period coverage, ranked insight cards with evidence/comparison, Open Replay actions, period navigation, and kind filters.
- **Replay** is a chaptered story deck built from `replay.json` with year/month chips, chapter navigation, and Reduce Motion-aware reveals.
- **Statistics** shows period-scoped top 100 artists/songs from `statistics.json`, with period controls, sort/search within the top 100, expandable rank cards, and summary plays/skips/time/active days.

### Songs and Discovery

- **Songs** is an all-time Song Explorer backed by `listening.duckdb` `songs_*` tables: search, sort by Plays/Time/Skips/Title, song totals/highlights, optional behavior view (repeat/skip/completion, year×month heatmap, patterns), and month table. Missing/invalid `song_behavior.json` states are distinct; missing Songs tables show an empty state.
- **Discovery** explores `discovery.json` by cosine similarity between listening-history embeddings (not audio analysis): search by title/artist/album, grouped by normalized known artist + title, capped at 12 groups, ranked neighbors with scores, seed pivoting, and back-stack navigation.

## Caching, performance and privacy

- Heavy database/JSON work runs off the main actor: day detail uses `DayDetailLoadCache.shared` keyed by database snapshot identity with generation tokens; Statistics and Songs preload in the background and reuse `StatisticsLoadCache`/`SongExplorerLoadCache` by path and file stamp.
- Views and caches are reused across section switches; row views and pre-folded/pre-sorted song indexes avoid repeated work; rankings caches are keyed by period/sort; Metal charts render on demand with a shared device/command queue/shader library and buffer rings.
- Dashboard window session state (clamped frame, active section, Overview range/period bounds, sidebar collapsed flag) is stored in UserDefaults under `amstats.sessionState` (structural values only; no artist names or searches).
- Analysis stays offline and no background tracker is used; imports run with `UV_OFFLINE=1`. An optional **Fetch missing artwork from Apple** switch (default on, adjustable in Settings → Privacy) sends only validated numeric Apple Music catalog IDs to `https://itunes.apple.com/lookup` and downloads images from `https://*.mzstatic.com` (rate-limited, deduplicated, cached under `artwork/remote/`). No titles, artists, albums, or bulk lists are sent; network fetching is disabled during imports, tests, headless checks, and captures. `itunes-fetch` remains a separate explicit CLI recipe. Tests use synthetic fixtures only; private `analysis/local/` data is never bundled.

## Verify and test

Tests use only synthetic fixture data in `macos/Tests/ListeningHistoryTests/Fixtures/synthetic_snapshot.json` and temporary synthetic files; no real snapshot is needed or printed.

```sh
# Fast core Swift tests for tight iteration (parallel; skips UI-heavy classes and slow async cache tests)
just test-swift-core
# Full Swift test suite (parallel; uses SwiftPM's CPU-count default)
just test-swift
# Cap parallel workers for either Swift recipe
SWIFT_TEST_WORKERS=2 just test-swift-core
# Or directly with Xcode's developer dir supplying XCTest
fish -c 'cd macos && env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test'

# Loader + Metal/shader smoke check on the synthetic fixture (aggregate-only output)
fish -c 'macos/run.command --verify "$PWD/macos/Tests/ListeningHistoryTests/Fixtures/synthetic_snapshot.json"'

# Verify the real app against the active generation (or flat database if no current.json)
just verify

# Deterministic headless layout captures
macos/run.command --snapshot /absolute/path/to/listening.duckdb --capture-dir /absolute/path/to/out

# All Python + Swift tests
just test

# Full offline gate (Python, Swift, bridge, privacy)
just check
```

## Limitations

- Recorded `PLAY_END` durations are provisional segment time, not deduplicated plays, sessions, or track-stitched listens.
- Core app data is read from `listening.duckdb`; library/playlist membership is not inferred from listening rows. Songs reads database `songs_*` tables; Replay, Insights, Statistics, and Discovery depend on optional WIP sibling handoffs.
- Artist primary genre labels are the highest-total genre for that artist across the loaded snapshot; missing genres remain in `Unknown genre`.
- Optional WIP siblings resolve beside `listening.duckdb` (or an explicit legacy `dashboard.json` fixture); a custom-named JSON snapshot loads alone.
- Precompiled `default.metallib` requires the Metal offline toolchain at build time; otherwise the bundled shader source compiles at runtime.
- macOS 26.0+ and a Metal-capable Mac are required. This is a local single-user desktop visualization, not a server or multi-user service.
