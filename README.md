# Listening History (`am-stats`)

A native macOS app for exploring your Apple Music Privacy data export locally. Drop in your export archive, inspect years of listening activity with GPU-rendered charts and a scrollable calendar journal, and browse your songs, artists, albums, and playlists—with no server, account login, or background tracker.

![Listening History Overview](docs/assets/overview.png)
*Overview rendered from deterministic synthetic demo data (`just demo`). No real listening history is shown.*

## What works today

- **Overview:** 7-day, 30-day, 90-day, and All Time summaries with Metal activity charts, weekday-by-hour listening heatmap, Top Songs, Top Artists, Top Playlists, genre shares, artist filtering, and day drilldowns.
- **Calendar journal:** Scrollable Metal-rendered year, month, and day browsing with an inline day timeline and listening clusters backed by hourly DuckDB data.
- **Songs, Artists, Albums, and Playlists:** Fast search and sorting across your full history, per-song play/skip/behavior views, and saved library additions, favorites, and playlist breakdowns.
- **Single-pass `.zip` or folder import:** Drag your Apple Music export `.zip` (or extracted folder) onto the Welcome screen—or press `⌘I` / **Choose file…**—to reconcile tracks, build a local DuckDB snapshot, and update the app atomically.
- **Offline local artwork:** Extract hashed ~512px album covers directly from your local Music library (`just artwork`) and custom playlist covers from Music.app (`just playlist-artwork`).

## Roadmap

These sections are still marked WIP in the sidebar while their macOS views are built out (several already have working offline Python analysis scripts):

- Listening Eras timeline (change-point detection)
- Replay archive and ranked insights
- Historical Statistics rankings view
- ML-powered Similar-Song Discovery and session recommendations

## Getting started

### Prerequisites

- macOS 14+ with Xcode installed at `/Applications/Xcode.app` (`just` sets `DEVELOPER_DIR` automatically when present)
- `fish`, `just`, `uv`, and Python 3.13 (managed via `uv run --project analysis`)

### Try it with synthetic demo data

You do not need your own Apple Music export to run the app:

```sh
just demo
macos/run.command "$PWD/analysis/local/demo/data/dashboard.json"
```

### Import your Apple Music Privacy export

Request your Apple Music data from Apple's privacy portal, then launch the app (`just run`) and drop the `.zip` archive or extracted folder onto the Welcome screen (or press `⌘I` / **Choose file…**).

You can also place an extracted export in `temp/` (gitignored) or pass a path directly:

```sh
macos/run.command --input temp
macos/run.command /absolute/path/to/dashboard.json
```

### Build a local `.dmg`

To build an ad-hoc signed `ListeningHistory.app` and `ListeningHistory.dmg` with a bundled Python 3.13 runtime (`duckdb`, `polars`, and `amstats`):

```sh
just dmg
```

Because this build is **ad-hoc signed without Apple Developer ID notarization**, macOS Gatekeeper may block it on another Mac until you right-click and choose Open or clear quarantine:

```sh
xattr -cr /Applications/ListeningHistory.app
```

## Common commands

Run recipes from the repository root. Run `just` with no arguments to see every analysis, artwork, and test recipe.

| Command | Description |
| --- | --- |
| `just dev` | Watch Swift/Metal sources in debug and restart on rebuild |
| `just run` | Build and launch (opens active generation, flat snapshot, or Welcome) |
| `just demo` | Generate synthetic demo data under `analysis/local/demo/` |
| `just screenshot` | Regenerate `docs/assets/overview.png` from fresh synthetic demo data |
| `just dmg` | Build an ad-hoc signed `ListeningHistory.app` and `.dmg` |
| `just artwork` | Extract local album artwork offline into `analysis/local/artwork/` |
| `just verify` | Run headless `--verify` checks against the active snapshot |
| `just check` | Run all offline Python, Swift, bridge, and privacy checks |
| `just privacy` | Verify tracked files and output paths contain no private leaks |

## Architecture & privacy

- **Stack:** Native Swift/AppKit and Metal UI under `macos/`, paired with an offline Python (`polars` + `duckdb`) analysis and reconciliation pipeline under `analysis/`.
- **Local by default:** Analysis runs offline on your Mac (`UV_OFFLINE=1` during app imports) with no background daemon or telemetry. Imports write immutable snapshot generations under `analysis/local/snapshots/<UUID>/` with a verified `manifest.json` and atomically swap `analysis/local/current.json`, leaving older generations on disk for rollback.
- **Gitignored private paths:** `temp/` (your export) and `analysis/local/` (snapshots, DuckDB databases, caches, artwork thumbnails, and demo output) are gitignored. Demo generation, screenshot capture, and tests never read or modify your personal export or active snapshot.
- **Apple artwork lookup (default-on toggle):** **Fetch missing artwork from Apple** is enabled by default and can be toggled on the Welcome screen, in **Settings → Privacy**, or inside import details. While browsing, displayed items missing local covers may send numeric Apple Music catalog IDs to `itunes.apple.com` and fetch images from `mzstatic.com`, which can reveal listening interests. Turn it off for strictly offline browsing. Network artwork fetching is always disabled during imports, tests, headless checks, and screenshot captures.
- **Opt-in CLI metadata lookups:** `just artwork-fetch` and `just itunes-fetch` never run automatically; they require explicit CLI execution with `--enable-network` and send only numeric catalog IDs (plus storefront for `itunes-fetch`), omitting titles, timestamps, and account credentials.

See [analysis/README.md](analysis/README.md), [analysis/docs/methods.md](analysis/docs/methods.md), and [macos/README.md](macos/README.md) for analysis methods, snapshot schemas, and detailed app documentation.
