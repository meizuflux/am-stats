# Listening History

A native macOS app for exploring your Apple Music listening history locally. Drop in your Apple Music data export to browse years of listening activity, heatmaps, songs, artists, albums, and playlists—all on your Mac, with no account login or background tracker.

![Listening History Overview](docs/assets/overview.png)

## Features

- **Overview:** 7-day, 30-day, 90-day, and All Time stats with activity charts, a day-by-hour listening heatmap, Top Songs, Top Artists, Top Playlists, genre shares, artist filtering, and day drilldowns.
- **Calendar:** Scrollable year, month, and day view with an inline hourly day timeline.
- **Songs, Artists, Albums, and Playlists:** Search and sort your full listening history, inspect per-song play/skip patterns, and browse saved library additions, favorites, and playlists.
- **Simple imports:** Drag your Apple Music export `.zip` or folder onto the app (or press `⌘I`). Core listening data is stored locally in a DuckDB database (`listening.duckdb`); optional WIP reports remain JSON siblings.
- **Album & playlist artwork:** Pulls artwork from your local Music library, with an optional toggle in Settings to fetch missing covers from Apple.

## WIP

- Listening Eras timeline
- Replay archive and insights
- Historical Statistics view
- ML-powered similar-song discovery and recommendations

## Running from source

Requires macOS 14+, Xcode (`/Applications/Xcode.app`), `fish`, `just`, `uv`, and Python 3.13.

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
| `just demo` | Generate synthetic demo data under `analysis/local/demo/` |
| `just artwork` | Extract local album artwork from Music.app into `analysis/local/artwork/` |
| `just playlist-artwork` | Extract custom playlist covers from Music.app |
| `just dmg` | Build an ad-hoc signed `.app` and `.dmg` |
| `just check` | Run Python, Swift, bridge, and privacy checks |

## Privacy

Your export (`temp/`) and generated data (`analysis/local/`) stay local and are gitignored. Analysis runs offline. By default, missing album covers can be fetched from Apple using numeric catalog IDs—turn this off in **Settings → Privacy** for strictly offline browsing.

More technical details are in [analysis/README.md](analysis/README.md), [analysis/docs/methods.md](analysis/docs/methods.md), and [macos/README.md](macos/README.md).
