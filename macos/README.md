# Listening History — macOS (Swift + AppKit + Metal)

Native macOS desktop app built only under `macos/` with Swift 6, AppKit, MetalKit, and Metal. It is a separate production app derived from `prototypes/swift-metal/`; the prototype remains intact in its own directory. No web server is used and no private listening data is bundled.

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

The app deliberately does not also look for a bundled dataset. If the snapshot is missing or invalid, the window shows the supplied path and concrete instructions for generating or passing the shared handoff instead of silently rendering synthetic or empty data.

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

## What the dashboard shows

- **7 / 30 / 90 days relative to the supplied `endDate`**, inclusive, with day slots computed from the snapshot date rather than a hardcoded date.
- **Provisional recorded time**: the total KPI is labeled `PROVISIONAL RECORDED TIME` because it sums recorded playback-end segment durations as handed off (no deduplication, track stitching, or caps are invented here).
- **Aggregate milliseconds before rounding**: every total, day, artist, genre, and `Other` bucket sums integer milliseconds first, then converts/rounds to displayed minutes once. For example, two 40-second rows aggregate to 80 seconds and display as `1m`, not `0m + 0m` or `2m`.
- **Unknown attribution**: `null` artist and genre become explicit `Unknown artist` / `Unknown genre` buckets. Their milliseconds count toward all recorded-time totals, charts, filters, and donut shares, but `Unknown artist` is never counted as a unique artist (filtering to it shows `0` unique artists).
- **Large collections**: ranked artists show at most the top 10 with an honest `Showing top 10 of N ranked artists` label; a selected artist outside the cap is pinned once and labeled as such. Genres show at most 8 segments: the top genres plus an explicit `Unknown genre` bucket when present, with the remaining lower-frequency genres folded into a single `Other` donut/legend slice whose tooltip/row reports how many genres it groups. The subtitle states how many genres are shown and how many are in `Other`.
- **Filters**: click an artist row to filter the daily chart, KPIs, and genre donut to that artist (including the unknown-attribution bucket); click again, press `Esc`, or use `Show All`/`Reset` to clear. Switching range clears an artist filter if that artist has no recorded time in the new window. Row views for artists and genres are reused across re-renders rather than rebuilt.
- **Keyboard**: `⌘1` / `⌘2` / `⌘3` select 7 / 30 / 90 days and `⌘0` resets. `DashboardWindow.performKeyEquivalent(with:)` handles these directly as window key equivalents (the main menu also advertises the same shortcuts).
- **Metal rendering**: both charts (`MTKView`) are paused/on-demand with zero idle redraws; a single shared device, command queue, shader library, and render pipelines are used. Analytical SDF shaders draw rounded bars and donut segments.

## Verify and test

Tests use only synthetic fixture data in `macos/Tests/ListeningHistoryTests/Fixtures/synthetic_snapshot.json` and temporary synthetic JSON files; no real snapshot is needed or printed.

```sh
# From the repository root. Xcode's developer dir supplies XCTest.
fish -c 'cd macos && env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test'

# Loader + Metal/shader smoke check on the synthetic fixture (prints only counts/totals, never names).
fish -c 'cd macos && env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift run ListeningHistory --verify "$PWD/Tests/ListeningHistoryTests/Fixtures/synthetic_snapshot.json"'
# Or through the launcher:
fish -c 'macos/run.command --verify "$PWD/macos/Tests/ListeningHistoryTests/Fixtures/synthetic_snapshot.json"'
```

To check a real snapshot without emitting any names, run `--verify` with its absolute path; it reports only load status, counts, durations, Metal device, and shader source kind.

## Limitations

- Recorded `PLAY_END` durations are provisional segment time, not deduplicated plays, sessions, or track-stitched listens.
- The app visualizes the handed-off aggregate rows only; it does not rebuild joins from Apple Music exports, and library/playlist membership or per-track detail is intentionally out of scope.
- Artist primary genre labels are the highest-total genre for that artist across the loaded snapshot; rows with missing genre remain in the explicit `Unknown genre` bucket.
- Precompiled `default.metallib` requires the Metal offline toolchain at build time; without it the app compiles the bundled shader source at runtime.
- macOS 14.0+ and a Metal-capable Mac are required. This is a local single-user desktop visualization, not a server or multi-user service.
