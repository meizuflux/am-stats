# Listening History

A native macOS app for exploring your Apple Music listening history locally. Drop in your Apple Music data export to browse years of listening activity, heatmaps, songs, artists, albums, and playlists—all on your Mac, with no account login or background tracker.

![Listening History Overview](docs/assets/overview.png)

<img src="docs/assets/import-animation.gif" alt="Import shader animation" width="720">

## Offline import

The [Python importer](analysis/README.md) builds a v2 DuckDB snapshot from your export. When available, an existing US iTunes metadata cache and a read-only [Music Library Bridge](macos/MusicLibraryBridge/README.md) snapshot help identify streams outside the saved library. Neither supplies plays or adds saved items. The app publishes the completed snapshot. See the [roadmap](PLAN.md) for remaining reconciliation work.

## Features

- **Overview:** 7-day, 30-day, 90-day, and All Time stats with activity/rhythm charts, a day-by-hour listening heatmap, Top Songs and Top Artists rankings, playlist highlights, genre shares, artist filtering, scoped metric browsers, and day drilldowns.
- **Calendar:** Scrollable year, month, and day view with an inline hourly day timeline.
- **Songs, Artists, Albums, and Playlists:** Search and sort your full listening history, inspect per-song play/skip patterns, and browse saved library additions, favorites, and playlists.
- **Simple imports:** Drag your Apple Music export `.zip` or folder onto the app (or press `⌘I`). The app validates a new local DuckDB snapshot (`listening.duckdb`) before switching to it. Your previous snapshot stays active if the import fails.
- **Album, playlist & artist artwork:** Extracts local artwork from your Music library and the local AMPArtworkAgent cache during import, with an optional toggle in Settings to fetch missing covers from Apple using numeric catalog IDs.

## WIP

- Listening Eras timeline
- Replay archive and insights
- Historical Statistics view
- ML-powered similar-song discovery and recommendations

## Running from source

Requires macOS 26+, Xcode (`/Applications/Xcode.app`), `fish`, `just`, `uv`, and Python 3.13.

### Try with demo data

```sh
just demo
macos/run.command "$PWD/analysis/local/demo/data/listening.duckdb"
```

### Use your own Apple Music data

1. Request your Apple Music data at [privacy.apple.com](https://privacy.apple.com).
2. Run `just run` and drop the `.zip` archive (or extracted folder) onto the Welcome screen.

You can also extract your export into `temp/` and run `macos/run.command --input temp`.

### Build a `.dmg`

```sh
just dmg
```

This builds `ListeningHistory.app` and `ListeningHistory.dmg` with a bundled Python 3.13 runtime. Because it is ad-hoc signed without an Apple Developer ID, macOS may quarantine it on another Mac—clear it with:

```sh
xattr -cr /Applications/ListeningHistory.app
```

## Development

Built with Swift/AppKit and Metal under `macos/`, and Python (`polars` + `duckdb`) under `analysis/`. Run `just` to list all recipes.

| Command | Description |
| --- | --- |
| `just dev` | Watch Swift/Metal sources and restart on rebuild |
| `just run` | Build and launch the app |
| `just run-fast` | Build an incremental optimized release and launch |
| `just verify` | Verify the active snapshot and Metal/shader path headlessly |
| `just demo` | Generate synthetic demo data under `analysis/local/demo/` |
| `just screenshot` | Capture the synthetic Overview screenshot into `docs/assets/` |
| `just itunes-fetch` | Opt-in iTunes Lookup metadata fetch (numeric song IDs only) |
| `just test-swift-core` | Fast parallel core Swift tests for tight iteration |
| `just test-swift` | Full parallel Swift test suite |
| `just check` | Run Python, Swift, and bridge tests |

## Local data

Your export (`temp/`) and generated data (`analysis/local/`) are gitignored. Analysis runs offline. By default, missing album covers can be fetched from Apple using numeric catalog IDs—turn this off in **Settings → Privacy** for strictly offline browsing.

More technical details are in [analysis/README.md](analysis/README.md) and [macos/README.md](macos/README.md).
