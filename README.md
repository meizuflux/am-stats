# am-stats (Listening History)

Listening History is a local, single-user macOS app (Swift/AppKit, Metal, and DuckDB) with an offline Python analysis pipeline for exploring your Apple Music Privacy data export. No web server or background tracker runs, and your listening data stays on your Mac unless you explicitly leave network artwork fetching on or run an opt-in lookup command.

![Listening History Overview](docs/assets/overview.png)
*Overview screen rendered from deterministic synthetic demo data (`just demo`). No real listening history is shown.*

## What works today

- **Overview metrics and Metal charts:** 7-day, 30-day, 90-day, and All Time views with Metal activity charts, weekday-by-hour listening heatmap, Top Songs, Top Artists, Top Playlists, genre shares, adaptive daily/monthly/yearly buckets, artist filtering, and day drilldowns.
- **Metal Calendar journal:** Year, month, and day browsing backed by Metal rendering, with an inline day timeline and listening clusters when DuckDB hourly data is present.
- **Songs, Artists, Albums, and Playlists browsers:** Search and sort across recorded history, inspect per-song plays/skips/behavior heatmaps, and browse playlists, additions, and favorites.
- **Local artwork extraction:** `just artwork` builds and runs `music-library-bridge` offline to export hashed ~512px thumbnails from your local Music library (`iTunesLibrary` and `~/Music/Music/Media.localized`) into `analysis/local/artwork/`.
- **Optional Apple artwork fetch:** **Fetch missing artwork from Apple** is on by default in the app (adjustable on Welcome, Import, and **Settings → Privacy**). While browsing, displayed items without local covers can send their numeric Apple Music catalog IDs to `itunes.apple.com` and download covers from `mzstatic.com`. Turn it off in **Settings → Privacy** for strictly offline browsing.
- **Offline DuckDB snapshots and generations:** Pipeline imports write immutable generations under `analysis/local/snapshots/<UUID>/` with a verified `manifest.json` and atomically swap `analysis/local/current.json` (falling back to flat `analysis/local/dashboard.json` only when `current.json` is absent). Older generations stay on disk for rollback or explicit opening.

## Roadmap

These areas are in progress in the macOS app (several already have offline Python recipes listed below, while their sidebar destinations remain marked WIP in the app):

- Listening Eras timeline
- Replay archive and ranked insights
- Statistics rankings view
- ML-powered Similar-Song Discovery and session recommendations
- Faster single-pass imports

## Getting started

### Prerequisites

- macOS 14+ with full Xcode at `/Applications/Xcode.app` (`just` sets `DEVELOPER_DIR` automatically when it is present)
- `fish`, `just`, `uv`, and Python 3.13 (run through `uv run --project analysis python`)

### Try it with synthetic demo data

You do not need a real Apple Music export to run the app. Generate a deterministic fictional dataset and launch it:

```sh
just demo
macos/run.command "$PWD/analysis/local/demo/data/dashboard.json"
```

All demo files live under the gitignored `analysis/local/demo/` directory and never read or replace `temp/` or your real `analysis/local/` outputs.

### Import your Apple Music Privacy export

Request your Apple Music data from Apple's privacy portal, extract it into `temp/` (gitignored), and either:

- Run `just run` (which bootstraps a flat snapshot on a bare launch if `current.json` and `dashboard.json` are absent and `temp/` exists), or
- Launch the app with no data and drag your export folder onto the Welcome screen (or choose **Import Export Folder…** / `⌘I`).

You can also pass an export or snapshot path explicitly:

```sh
macos/run.command --input temp
macos/run.command /absolute/path/to/dashboard.json
```

### Build a local `.dmg`

To package an ad-hoc signed `ListeningHistory.app` and `ListeningHistory.dmg` with bundled Python:

```sh
just dmg
```

This build is **ad-hoc signed without Apple Developer ID notarization**. On another Mac (or if Gatekeeper blocks launch), clear the quarantine attribute or right-click and choose Open:

```sh
xattr -cr /Applications/ListeningHistory.app
```

### Capture the Overview screenshot

To regenerate `docs/assets/overview.png` from a fresh synthetic demo dataset in a temporary directory:

```sh
just screenshot
```

The capture script never reads `temp/` or `analysis/local/` and removes its temporary directory on exit.

## Command reference

Run recipes from the repository root. Run `just` with no arguments to list everything.

| Command | Description |
| --- | --- |
| `just dev` / `just dev "/abs/path.json"` | Watch Swift/Metal sources in debug and restart on rebuild |
| `just run` / `just run /abs/path.json` | Build and launch (bare launch resolves `current.json`, then flat `dashboard.json`) |
| `just demo` | Generate synthetic demo export and pipeline under `analysis/local/demo/` |
| `just screenshot` | Regenerate `docs/assets/overview.png` from synthetic demo data |
| `just dmg` | Build an ad-hoc signed `ListeningHistory.app` and `.dmg` |
| `just verify` | Run `--verify` against the active generation (or flat `dashboard.json`) |
| `just analyze` | Regenerate history, library, dashboard handoff, and topography |
| `just dashboard` | Manually regenerate flat `analysis/local/dashboard.json` and `days.json` |
| `just history` | Regenerate `analysis/local/history.{json,md}` |
| `just library` | Regenerate `analysis/local/library.{json,md}` |
| `just library-insights` | Generate `analysis/local/library_insights.json` |
| `just topography` | Generate `analysis/local/topography.json` |
| `just replay` | Generate offline Replay archive and ranked insights |
| `just insights` | Rerank insights from the local Replay archive |
| `just statistics` | Generate offline play and skip rankings |
| `just songs` | Generate searchable song explorer data and playback behavior sibling |
| `just song-behavior` | Generate only `analysis/local/song_behavior.json` |
| `just eras` | Generate the optional Listening Eras timeline |
| `just discovery` | Generate offline similar-song discovery data (`ml` extra) |
| `just reconcile` | Run offline reconciliation + preview under `analysis/local/reconciliation/` |
| `just artwork` | Extract local album artwork offline to `analysis/local/artwork/` |
| `just playlist-artwork` | Extract custom playlist covers from local Music.app via AppleScript |
| `just artwork-fetch` | Opt-in network artwork fallback (numeric catalog IDs only) |
| `just itunes-fetch` | Opt-in US iTunes Lookup by numeric song ID |
| `just itunes-preview` | Offline preview dashboard using cached Music/iTunes matches |
| `just check` | Run Python tests, Swift tests, bridge tests, and `privacy_check` (offline) |
| `just test` | Run all Python and Swift tests |
| `just test-python` | Discover and run all Python test modules (synthetic fixtures only) |
| `just test-swift` | Run the macOS app Swift package tests |
| `just test-bridge` | Run the `MusicLibraryBridge` Swift package tests |
| `just privacy` | Verify tracked files and output destinations contain no private leaks |

## Privacy guarantees

- **Local by default:** Analysis scripts run offline, app imports force `UV_OFFLINE=1`, and no background service or telemetry runs.
- **Gitignored private paths:** `temp/` (your extracted Apple Music export) and `analysis/local/` (generated reports, DuckDB snapshots, artwork cache, reconciliation previews, and demo output) are gitignored. Never commit, log, or paste personal rows, titles, artist names, or identifiers.
- **Default-on app toggle disclosure:** **Fetch missing artwork from Apple** is on by default. When enabled, displayed items without local covers can send numeric Apple Music catalog IDs to `itunes.apple.com` and download covers from `mzstatic.com`. Those requests can reveal listening interests. Disable it in **Settings → Privacy** to keep browsing strictly offline. Network artwork fetching is always disabled during imports, tests, headless checks, and screenshot captures.
- **Separate opt-in CLI lookups:** `just artwork-fetch` and `just itunes-fetch` require explicit execution with `--enable-network`. They send only numeric catalog IDs (and storefront for `itunes-fetch`), omitting titles, timestamps, and account credentials.
- **Synthetic demo and tests:** `just demo`, `just screenshot`, `just test`, and `just check` use synthetic data only. `just privacy` verifies tracked files and output paths stay clean.

See [analysis/README.md](analysis/README.md), [analysis/docs/methods.md](analysis/docs/methods.md), and [macos/README.md](macos/README.md) for analysis methods, snapshot contracts, and detailed app behavior.
