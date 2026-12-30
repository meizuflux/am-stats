# Python import and analysis

## Production import

From the repository root, choose a fresh private output directory. Omit either optional metadata flag if its file is unavailable.

```sh
env UV_OFFLINE=1 PYTHONPATH=analysis uv run --project analysis --frozen python -m amstats.import_pipeline \
  --input temp --output-dir analysis/local/import-review \
  --itunes-cache analysis/local/itunes-lookup/cache.json \
  --music-library analysis/local/music-library.json
```

This builds an unpublished `listening.duckdb`. Swift supplies the snapshot UUID and publishes validated generations in the app. The importer reads existing metadata offline. See the [bridge instructions](../macos/MusicLibraryBridge/README.md) for a standalone Music export.

1. Stage source rows and observations. Resolve library placements, recordings and playback against saved items.
2. For unmatched store playback, compare normalized title and album plus media length within one second. Require one artist and a unique catalog ID or a single bridge-only candidate for a placement. Competing IDs can still support a credit. A verified catalog ID can reuse a saved track across an album rename without claiming a saved item.
3. Enrich Daily Tracks by catalog ID with matching title and primary credit. A bridge row alone cannot establish that ID. Allocate local days only after playback links are fixed. Validate and checkpoint the database.

Measure song coverage as the share of `activity_events.duration_ms` with a track or direct recording. Report artist coverage separately using `resolved_artist`. Inspect `match_reason` and `field_evidence` for attribution. Never add Daily reported time to playback time.

`analysis/amstats/import_pipeline.py` is the production Python CLI. Other production modules expose regular functions; the artwork helpers remain CLI entrypoints because Swift invokes them during import.

## Synthetic demo dataset (`just demo`)

```sh
just demo
# or with explicit options:
env PYTHONPATH=analysis uv run --project analysis --extra ml python -m amstats.storage.demo --clean
# export only, no pipeline:
env PYTHONPATH=analysis uv run --project analysis python -m amstats.storage.demo --no-pipeline
```

`analysis/amstats/storage/demo.py` deterministically generates a fictional Apple Music Activity export under ignored `analysis/local/demo/export/` and runs the offline import pipeline into `analysis/local/demo/data/listening.duckdb`. It includes synthetic library rows, songs, artists, genres, playlists, imports, favorites, a multi-year Play Activity history, anomalies, pause/scrub/crossfade segments, unknown metadata, and listening gaps; the same seed produces identical bytes.

Everything is synthetic and stays under `analysis/local/demo/`; the script refuses to write into `temp/` or real `analysis/local/` outputs. `--scale small` creates a quick fixture for tests. Launch instructions are printed after generation:

```sh
macos/run.command "$PWD/analysis/local/demo/data/listening.duckdb"
macos/run.command --verify "$PWD/analysis/local/demo/data/listening.duckdb"
```

Tests live in `analysis/tests/test_demo.py`.

## Local output

Local report, JSON, cache, and artwork writers use `analysis/amstats/storage/file_io.py`: atomic same-directory temp file, flush/fsync, `os.replace`. Keep generated outputs under ignored `analysis/local/`.

## Library insights

`analysis/amstats/reports/library_insights.py` builds an offline snapshot of library additions, playlists, favorites, activity, and listening attribution from export files. It is called by the import pipeline as a stage; its payload is staged into `listening.duckdb` through `duckdb_library.write_library` and `library_insights.json` is not published.

SchemaVersion 1 includes `throughDate`, `summary`, `additions`, `playlists`, `favorites`, `activity`, `listening`, and `limitations`:

- **summary/additions**: current track/album/artist/playlist/favorite/membership counts; additions by UTC year/month plus earliest/latest dates using `Date Added To Library`, `Date Created In Library`, and playlist `Added Date` (valid ISO-8601/date-only/epoch forms; invalid dates omitted and noted).
- **playlists/favorites**: container counts by type, item references (resolved via Track Identifier / Apple Music Track Identifier / Purchased Track Identifier; duplicates kept in raw totals), largest/recent playlists, favorite totals by type/year/month/preference.
- **activity/listening**: per-year/month library events and added/removed deltas with transaction-type counts; listening streams `Apple Music Play Activity.csv` with the same inclusion rules as the import pipeline, attributing to the current library only via conservative unique exact normalized title + album matches. `inLibraryMs + notInLibraryMs == includedMs` is asserted; `topArtists` is capped (default 10) and sorted deterministically.
- Missing/unreadable/empty export files degrade to zero/null counts plus explicit `limitations` notes; output is aggregate-only.

## Local-first artwork

The macOS app extracts local album, playlist, and artist artwork offline during import via `amstats.discovery.library_artwork`, `playlist_artwork`, and `artist_artwork`. `macos/MusicLibraryBridge --export-artwork` remains a standalone CLI for scanning `iTunesLibrary` and `~/Music/Music/Media.localized` (or `--media-dir <path>`) via AVFoundation metadata. Extracted artwork uses a private `schemaVersion` 1 manifest under `<data-dir>/artwork/` with hashed lookup keys (`albumArtist`, `titleArtist`, `catalogId`, `artwork-key-v1`); raw metadata never appears in filenames or manifests. Output is aggregate-only, offline, and skips symlinks.

## Package layout (`analysis/amstats/`, `analysis/tests/`, `analysis/experiments/`)

All Python code lives inside packages under `analysis/` — there are no bare `.py` scripts at the top level. Subpackage `__init__.py` files import lazily so `import amstats` never imports heavy modules or optional ML dependencies (`numpy`, `scipy`). Run modules with `PYTHONPATH=analysis`:

```sh
PYTHONPATH=analysis uv run --project analysis python -m amstats.import_pipeline --help
```

| Directory | Modules |
| --- | --- |
| `amstats/common.py`, `amstats/eligibility.py` | Shared stdlib-only helpers and playback-row eligibility rules |
| `amstats/storage/` | `file_io`, `export_cache`, `event_cache`, `demo`; DuckDB helpers (`duckdb_bulk`, `duckdb_library`, `duckdb_library_details`, `duckdb_songs`, `facts`, `songs`, `staged_reports`) and `schema.sql` / `views.sql` |
| `amstats/ingestion/` | `library`, `events`, `segments`, `recording_sources`, `daily_tracks`, `music_metadata`, `parsing`, `timestamps` |
| `amstats/identity/` | `recording_identity`, `groups`, `attribution`, `daily_credits`, `evidence`, `supplements` |
| `amstats/metrics/` | `sessions`, `cooccurrence` (optional analytics) |
| `amstats/reports/` | `library_insights`, `library_extended` |
| `amstats/discovery/` | `library_artwork`, `playlist_artwork`, `artist_artwork` |
| `amstats/validation/` | `snapshot` |
| `experiments/` | `ml_baselines`, `ml_benchmark`, `ml_lifecycle`, `ml_contract`, `ml_data`, `ml_vectors`, `replication_audit`, `import_index` (outside production import path; see `analysis/experiments/README.md`) |
| `benchmarks/` | `import_latency` standalone import-pipeline benchmark (not part of app path) |
| `tests/` | All synthetic unit, regression, and package boundary tests (`just test-python`) |

Production code under `amstats/` never imports from `experiments/`.
