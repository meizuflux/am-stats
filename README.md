# am-stats

Local, single-user listening history research repository. It contains a Swift/AppKit + Metal
macOS app under `macos/` and Python analysis scripts under `analysis/`. Listening history
stays local by default. External metadata requests require explicit opt-in. No background
tracker runs. Keep private exports and reports out of Git.

## Prerequisites

- `fish`, `just`, `uv`, and Python 3.13 (used through `uv run --project analysis python`)
- macOS 14+ with full Xcode installed at `/Applications/Xcode.app` for Swift tests/builds
  (`just` sets `DEVELOPER_DIR` to that developer dir when it is present)

## Commands

Run recipes from the repository root. `just` with no arguments lists all recipes.

```sh
just                       # list recipes
just analyze               # regenerate history, library, and dashboard reports
just replay                # generate historical Replay and insights from the export
just statistics            # generate historical play and skip rankings
just songs                 # generate private searchable song explorer data
just discovery             # generate private similar-song discovery data (ml extra)
just artwork               # offline local artwork extract to analysis/local/artwork/
just artwork-fetch         # opt-in network artwork fallback (numeric IDs only)
just itunes-fetch          # opt in to US catalog lookups by numeric song ID
just itunes-preview        # offline, write a separate dashboard using cached matches
just insights              # rerank insights from the local Replay archive
just dashboard             # manually regenerate flat analysis/local/dashboard.json and days.json
just reconcile             # offline reconciliation + preview under analysis/local/reconciliation/
                           # (auto-uses existing local Music/iTunes supplemental caches)
just history               # regenerate analysis/local/history.{json,md}
just library               # regenerate analysis/local/library.{json,md}
just library-insights      # aggregate additions/playlists/activity/listening insights
just test-library-insights # synthetic library insights tests
just dev                   # watch Swift/Metal sources in debug; resolves current.json or legacy flat
just dev "/abs/path.json"  # watch debug and open an existing snapshot path literally
just run                   # build/launch; bare launch resolves current.json generation or legacy flat
just run /abs/path.json    # launch with an explicit literal snapshot
just demo                  # generate synthetic demo export + pipeline under analysis/local/demo/
just verify                # run --verify on current.json generation, or legacy flat if no current.json
just test                  # all Python and Swift tests
just test-python           # discover all Python test modules
just test-dashboard        # synthetic dashboard handoff tests
just test-history          # synthetic history tests
just test-library          # synthetic library tests
just test-library-insights # synthetic library insights tests
just test-swift            # Swift package tests
just test-bridge           # MusicLibraryBridge Swift package tests
just test-artwork-fallback # mock-HTTP tests for the opt-in artwork fallback
just check                 # Python, Swift, bridge tests, and privacy check (offline)
```

`just run` and `just dev` bootstrap a flat dashboard from `temp/` only on a bare launch
when both `current.json` and `dashboard.json` are absent and the export directory exists. A
bare launch resolves `<data-dir>/current.json` to `snapshots/<UUID>/dashboard.json` (validated
against its `manifest.json`), falling back to flat `<data-dir>/dashboard.json` only when
`current.json` is absent. Explicit snapshot paths are always literal. `just dashboard`,
`just analyze`, and the other report recipes remain manual flat workflows; open a flat file
explicitly with `macos/run.command "$PWD/analysis/local/dashboard.json"` when a generation is
active. `just verify` resolves the active generation, or the legacy flat snapshot when no
`current.json` exists. The app displays the snapshot path if it is missing or invalid.

## Data placement and privacy

- `temp/` holds the extracted local Apple Music export (ignored; keep it local).
- `analysis/local/demo/` holds the synthetic demo export and pipeline outputs created by
  `just demo` (`analysis/local/demo/export` and `analysis/local/demo/data`). It is fictional,
  deterministic, ignored by git, and never reads or replaces `temp/`, the active generation, or
  the real flat `analysis/local/*.json` handoffs. Launch it with
  `macos/run.command "$PWD/analysis/local/demo/data/dashboard.json"`; sibling outputs
  (`days.json`, `replay.json`, `insights.json`, `statistics.json`, `songs.json`, `eras.json`,
  `discovery.json`) load from the same directory. A real Apple Music export is only needed for
  your own listening history, not to try the app.
- `analysis/local/` holds private generated reports, pipeline generations at
  `snapshots/<UUID>/` (`dashboard.json`, `manifest.json`, and report siblings) referenced by
  `current.json`, the legacy/manual flat `dashboard.json` snapshot, the optional sibling
  `days.json` per-day song detail used by day drilldown, and the opt-in `reconciliation/`
  preview outputs (ignored by git). Publishing a new generation updates only `current.json`;
  older generations are retained for rollback or explicit opening. `just reconcile` also
  auto-detects existing `analysis/local/music-probe/library.json` and
  `analysis/local/itunes-lookup/cache.json` supplemental caches completely offline; absent or
  invalid caches are skipped with a safe fallback. The reconciled preview is opt-in: launch with
  `macos/run.command "$PWD/analysis/local/reconciliation/dashboard.json"` (or `just dev` with that path);
  `just reconcile` never replaces the active generation or the default flat
  `analysis/local/dashboard.json`. When `days.json` is absent, the app falls back to daily
  totals from `dashboard.json`. Never commit, paste, or share its rows, names, or identifiers.
- `.archive/prototypes/` holds retired prototypes kept for reference; the production app lives
  only under `macos/`.
- Python scripts and `--verify` print aggregate counts/diagnostics only. Test recipes use
  synthetic fixtures and never require or write the real snapshot. `just check` runs the
  offline test and privacy recipes; `just verify` separately checks the real shared snapshot
  via `analysis/local/current.json`, or legacy flat `analysis/local/dashboard.json` if no
  `current.json` exists.
- `just artwork` is offline and reads the local Music library (`iTunesLibrary`) plus
  embedded artwork from `~/Music/Music/Media.localized` when present (or pass
  `--media-dir <path>` to the bridge binary). Thumbnails are ~512px JPEGs with
  SHA-256 content-hash names and a private hashed manifest under
  `analysis/local/artwork/`, deterministically merged with any existing manifest; no
  raw metadata appears in filenames or the manifest. It never touches the network and
  may need Media & Apple Music access; when the library helper is unavailable it uses
  the local media fallback. Reopen the dashboard after updating the artwork cache.
  Song Explorer, Discovery and daily song rows show local covers when matched.
  The app prefers catalog IDs, then tries title and artist or album and artist.
  A colored monogram means no matching cover loaded.
- **Fetch missing artwork from Apple** is on by default. While browsing,
  displayed items without local covers can send their numeric Apple Music
  catalog IDs to itunes.apple.com and download covers from mzstatic.com.
  These requests can reveal listening interests. For offline browsing, turn
  this option off in **Settings → Privacy**.
- `just artwork-fetch` is a separate, explicit opt-in fallback that sends numeric catalog
  IDs to Apple's iTunes Lookup service and downloads artwork. It can reveal listening
  interests; only use it if you accept that tradeoff and local artwork is insufficient.
- `just itunes-fetch` sends numeric song IDs and the storefront to Apple. The selection
  can reveal listening interests. It omits names, timestamps and account credentials.
  A US storefront miss says nothing about local files or availability elsewhere.
- `just itunes-preview` uses the private cache offline. For a local Music snapshot, use
  `just itunes-preview "/absolute/path/to/library.json"` to apply local matches first.
  Open the result with `just dev analysis/local/itunes-lookup/dashboard.json`.
  Both checks allow a one-second difference in track length. The catalog check requires
  matching artist, title, album and ID. Aggregate non-catalog rows are excluded.

See `analysis/README.md`, `analysis/docs/methods.md`, and `macos/README.md` for method and app details.
