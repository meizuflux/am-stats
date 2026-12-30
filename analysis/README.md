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
3. Enrich Daily Tracks by catalog ID with matching title and primary credit. A bridge row alone cannot establish that ID. Allocate local days only after playback links are fixed. For unlinked anonymous `AGGREGATE_NON_CATALOG_PLAY_TIME` events, `amstats.identity.local_music.resolve(stage.db)` matches exact positive `observations.duration_ms` (full media length, zero tolerance) to either a unique eligible noncatalog saved `library_items` track (no catalog/purchase/playlist-only evidence, no same-length library collisions, no conflicting `music_library` bridge rows including `cloud_only` uploads, and event title/artist/explicitness agreement when present), a duplicate-duration group where every same-length library track is eligible, all are titled with the same normalized title, artist, version label, and explicitness are compatible, no candidate pair is rejected in `duplicate_candidates`, no `music_library` bridge row conflicts with known group metadata, and event metadata agrees, or a narrow catalog-to-`tag_matched` replacement pair where deleted `apple_music` track(s) and exactly one `tag_matched` replacement share one confirmed `recording_id`, agree on a single typed Apple ID, have exact full media length on both observation and track with zero competing library candidates or bridge conflicts, compatible metadata, confirmed `deleteItems` before replacement `added_at` (with events strictly after deletion and at/after replacement start and before any replacement deletion), and zero overlapping named playback of the same song during the replacement window. Duplicate groups sharing one confirmed recording (including accepted catalog-to-`tag_matched` replacements) link via `direct_recording_id` only (`track_id` stays `NULL`); distinct unconfirmed tracks link to a single separate inferred song anchor (`tracks.recording_status='unresolved'`, `recording_reason='local_duration_inferred'`, `album_id=NULL`, `recording_id=NULL`) carrying only consensus metadata (leaving `artist`, `artist_id`, `genre`, and `explicit_flag` `NULL` whenever missing on any copy or disagreeing, never borrowing an artist from another/deleted copy) without picking an arbitrary release, modifying existing tracks/recordings, or claiming library membership. All matches record `match_reason='local_duration_inferred'` with selected `field_evidence` (including `transactions` lifecycle rows for replacements), keep raw observations and listened durations (including over-duration events) immutable with no clamping, invent no plays or daily links, and leave conflicting groups unattributed with unselected conflict evidence. Validate and checkpoint the database.

Import storage keeps schema v2 unchanged while retaining source provenance: comma-separated `Catalog Identifiers` fields are split into `library_items.catalog_refs`; Import Tracks `Track Rating` maps `explicit`/`not explicit` (including `notexplicit`) to `observations.explicit_flag` and leaves unknown values NULL; Import Tracks `Track Positions` populate imported `playlist_items` only through a unique Import Playlists `Exported Playlist ID`, converting 0-based source positions to 1-based storage positions, marking accepted playlists `items_available=true`, and recording excluded child rows for missing, ambiguous, duplicate, malformed, or explicitly sourced positions. Imported `playlist_items` retain their source `item_id` even when no canonical `track_id` resolves (`match_reason='unlinked_import_item'`), while native playlists keep their `Playlist Item Identifiers` behavior and native-only song counts/position lists; imported facts remain stored. Play Activity `Container Name` values that look like library refs are not stored as `container_title`/`playlist_title`, but are kept in `container_ref` (and used as the playlist-context `playlist_ref` fallback) when no container ID exists. Track Play History emits no reference identifier because the CSV has no `Track Reference` column.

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

`analysis/amstats/reports/library_insights.py` computes the offline Library Insights snapshot from v2 DuckDB tables and exposes `build_insights(connection)` and `write_library_staged(connection)`. The import pipeline's `library_insights` stage calls `write_library_staged` during the build phase; it builds the payload from v2 facts and writes the staged `library_*` tables directly into `listening.duckdb` through `duckdb_library.write_library`. No standalone JSON payload or cache entry is produced for imports.

`library_extended.py` is pure analytics fed from the same v2-mapped rows; it does not re-read Play Activity CSV or other export files. Shared export filename constants live in `amstats.ingestion.library`, and `parse_datetime`, `iso_utc`, and `date_utc` live in `amstats.ingestion.timestamps`.

The internal payload (schemaVersion 1) includes `throughDate`, `summary`, `additions`, `playlists`, `favorites`, `activity`, `listening`, `extended`, and `limitations`:

- **summary/additions**: current track/album/artist/playlist/favorite/membership counts from v2 `library_items`, `observations`, and `playlists`; additions by UTC year/month plus earliest/latest dates using stored `added_at` values (invalid dates omitted and noted).
- **playlists/favorites**: container counts by type, native playlist item references from non-imported `playlist_items` (resolved via Track Identifier / Apple Music Track Identifier / Purchased Track Identifier; duplicates kept in raw totals), largest/recent playlists, favorite totals by type/year/month/preference from `favorites`. Imported playlist memberships are retained in `playlist_items` but excluded from native song counts, song position lists, and Library Insights playlist output.
- **activity/listening**: per-year/month library events and added/removed deltas with transaction-type counts from v2 `library_transactions`; listening reads v2 `activity_events` joined to `observations`, attributing to the current library via the event `library_match` state and normalized title + album keys. `inLibraryMs + notInLibraryMs == includedMs` is asserted; `topArtists` is capped (default 10) and sorted deterministically.
- Missing or partial sources from the v2 `sources` table degrade to zero/null counts plus explicit `limitations` notes; output is aggregate-only.

## Local-first artwork

The macOS app extracts local album, playlist, and artist artwork offline during import via `amstats.artwork.library_artwork`, `playlist_artwork`, and `artist_artwork`. `macos/MusicLibraryBridge --export-artwork` remains a standalone CLI for scanning `iTunesLibrary` and `~/Music/Music/Media.localized` (or `--media-dir <path>`) via AVFoundation metadata. Extracted artwork uses a private `schemaVersion` 1 manifest under `<data-dir>/artwork/` with hashed lookup keys (`albumArtist`, `titleArtist`, `catalogId`, `artwork-key-v1`); raw metadata never appears in filenames or manifests. Output is aggregate-only, offline, and skips symlinks.

## Package layout (`analysis/amstats/`, `analysis/tests/`, `analysis/experiments/`)

All Python code lives inside packages under `analysis/` — there are no bare `.py` scripts at the top level. Subpackage `__init__.py` files import lazily so `import amstats` never imports heavy modules or optional ML dependencies (`numpy`, `scipy`). Run modules with `PYTHONPATH=analysis`:

```sh
PYTHONPATH=analysis uv run --project analysis python -m amstats.import_pipeline --help
```

| Directory | Modules |
| --- | --- |
| `amstats/common.py` | Shared stdlib-only helpers |
| `amstats/storage/` | `file_io`, `demo`; DuckDB helpers (`duckdb_bulk`, `duckdb_library`, `duckdb_library_details`, `facts`, `songs`, `staged_reports`) and `schema.sql` / `views.sql` |
| `amstats/ingestion/` | `library`, `events`, `segments`, `recording_sources`, `daily_tracks`, `parsing`, `timestamps` |
| `amstats/identity/` | `recording_identity`, `groups`, `attribution`, `local_music`, `daily_credits`, `evidence`, `supplements` |
| `amstats/reports/` | `library_insights`, `library_extended` |
| `amstats/artwork/` | `library_artwork`, `playlist_artwork`, `artist_artwork` |
| `amstats/validation/` | `snapshot` |
| `experiments/` | `cooccurrence`, `event_cache`, `sessions`, `ml_baselines`, `ml_benchmark`, `ml_lifecycle`, `ml_contract`, `ml_data`, `ml_vectors`, `replication_audit`, `import_index` (outside production import path; see `analysis/experiments/README.md`) |
| `benchmarks/` | `import_latency` standalone import-pipeline benchmark (not part of app path) |
| `tests/` | All synthetic unit, regression, and package boundary tests (`just test-python`) |

Production code under `amstats/` never imports from `experiments/`.
