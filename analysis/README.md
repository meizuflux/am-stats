# Analysis — Local Dashboard Data Handoff

`analysis/amstats/reports/dashboard.py` builds the private, grouped dashboard data handoff from an extracted Apple Music Activity export. It is local and read-only, uses the Python standard library plus the project dependencies in `analysis/pyproject.toml` (DuckDB/Polars) for offline analysis and optional DuckDB output, and makes no network requests.

`analysis/local/` is ignored by git. The handoff contains personal listening history; do not commit it or paste its rows into logs or messages. CLI output is aggregate-only.

## Run

From the repository root, using `uv`:

```sh
# Build analysis/local/dashboard.json from the default --input temp
env PYTHONPATH=analysis uv run --project analysis python -m amstats.reports.dashboard

# Explicit input/output; sidecar defaults to analysis/local/dashboard-report.json
env PYTHONPATH=analysis uv run --project analysis python -m amstats.reports.dashboard \
    --input temp \
    --output analysis/local/dashboard.json

# Exact-library baseline mode (disables conservative artist recovery)
env PYTHONPATH=analysis uv run --project analysis python -m amstats.reports.dashboard --baseline

# Synthetic-fixture unit tests
uv run --project analysis python analysis/tests/test_dashboard.py
```

`--input` may point at the extracted export root or directly at an `Apple Music Activity` folder; matching folders are discovered recursively. Output directories are created as needed. JSON and its aggregate sidecar are written atomically (same-directory temp file, flush, `os.replace`); `--report` overrides the sidecar path. Missing or malformed optional files degrade safely.

## Synthetic demo dataset (`just demo`)

```sh
just demo
# or with explicit options:
env PYTHONPATH=analysis uv run --project analysis --extra ml python -m amstats.storage.demo --clean
# export only, no pipeline:
env PYTHONPATH=analysis uv run --project analysis python -m amstats.storage.demo --no-pipeline
```

`analysis/amstats/storage/demo.py` deterministically generates a fictional Apple Music Activity export under ignored `analysis/local/demo/export/` and runs the offline pipeline into `analysis/local/demo/data/` (`listening.duckdb` plus optional WIP sibling reports). It includes synthetic library rows, songs, artists, genres, playlists, imports, favorites, a multi-year Play Activity history, anomalies, pause/scrub/crossfade segments, unknown metadata, and listening gaps; the same seed produces identical bytes.

Everything is synthetic and stays under `analysis/local/demo/`; the script refuses to write into `temp/` or real `analysis/local/` outputs. `--skip-discovery` works without `numpy`/`scipy`; `--scale small` creates a quick fixture for tests. `amstats.reports.eras` validates input-to-output conservation by default; historical frozen totals require explicit `--strict-baseline`. Launch instructions are printed after generation:

```sh
macos/run.command "$PWD/analysis/local/demo/data/listening.duckdb"
macos/run.command --verify "$PWD/analysis/local/demo/data/listening.duckdb"
```

Tests live in `analysis/tests/test_demo.py`.

## Method

- Export discovery/library loading live in `analysis/amstats/ingestion/library.py` (`locate_activity_dir`, `load_json_zip`, `TRACKS_ZIP`, `PLAY_ACTIVITY_CSV`, `build_track_index`, `classify_match`, duration/offset parsing, local-date mapping).
- Only `Media Type = AUDIO` and `Event Type = PLAY_END` rows are selected. The Play Activity CSV is streamed with `csv.reader`, never loaded whole. Every finite positive integer `Play Duration Milliseconds` value is included without deduplication or caps; zero, negative, blank, fractional, non-finite, and non-numeric durations are excluded and counted.
- Local dates come from `Event Start Timestamp` (UTC) plus the recorded integer `UTC Offset In Seconds`; missing/invalid timestamps or offsets outside ±14 hours are excluded and reported.
- Attribution uses conservative exact normalized `Song Name` + `Album Name` matching against Library Tracks. Default enrich mode adds:
  1. **Artist-consistent library resolution:** ambiguous exact title+album keys whose candidates share one non-empty normalized artist resolve that artist (`genre` stays `null`); conflicting/missing artists stay unresolved.
  2. **Daily Tracks UTC-date + normalized-title fallback:** rows still lacking an artist may use `Apple Music - Play History Daily Tracks.csv` only when event UTC date + normalized title map to one unambiguous normalized artist. `Track Description` splits only when `' - '` occurs exactly once with non-empty sides; collisions/title-only matches are skipped.
- `genre` is never inferred from an artist; unresolvable records stay null. `--baseline` disables both recovery layers. Unmatched/ambiguous listening is retained with null fields; playlist membership and play counts are not used for attribution.
- Values are grouped by `(date, artist, genre)` summing milliseconds, sorted by date then artist/genre with nulls last. Schema version, dates, grouped totals, and total milliseconds match between baseline and enrich modes.

## Offline reconciliation and reconciled dashboard preview

`analysis/amstats/identity/reconcile.py` runs an offline recording-identity reconciliation over the dashboard pipeline and writes a private row-keyed overlay plus coverage report to `analysis/local/reconciliation.json` (aggregate-only stdout). It never changes the default app snapshot.

```sh
# Run reconciliation and emit the opt-in reconciled dashboard preview
# (auto-detects existing local supplemental caches; fully offline)
env PYTHONPATH=analysis UV_OFFLINE=1 uv run --project analysis --frozen python -m amstats.identity.reconcile \
    --input temp \
    --output analysis/local/reconciliation.json \
    --auto-supplements \
    --dashboard-output analysis/local/reconciliation/dashboard.json \
    --dashboard-report analysis/local/reconciliation/dashboard-report.json
```

`--dashboard-output PATH` enables the reconciled schemaVersion 1 dashboard handoff (default `analysis/local/reconciliation/dashboard.json`); `--dashboard-report PATH` overrides its aggregate provenance sidecar. `--music-library PATH` and `--itunes-cache PATH` reuse cached local supplements offline. `--auto-supplements` detects existing `analysis/local/music-probe/library.json` and `analysis/local/itunes-lookup/cache.json`; explicit paths take precedence, and absent/invalid caches are skipped safely.

### Conservative missing-artist inference

`recording_identity.Resolver` keeps its strict contract (`Resolver(candidates).resolve(query)` never merges on title alone). Reconciliation opts into explicit `infer_missing_artist=True` (default-on via `make_resolver`, `run_reconciliation`, and CLI; disable with `--no-infer-artist`). It applies only to metadata-only queries with an absent artist, a present title, a catalog item type, and no query ISRC; results are always `probable` with `recording_key: null`.

- Candidates must match exact safe-normalized title (qualifiers such as live/remix/clean/explicit/acoustic preserved) and be album compatible: exact normalized album strongest; edition-delta albums require duration agreement within 1000 ms; album conflicts reject. Missing albums require explicit duration agreement plus a unique normalized artist across duration-compatible title candidates.
- Media duration must agree within 1000 ms whenever both sides are present; missing duration only resolves with exact album/title and a unique artist. All surviving compatible candidates must share one normalized artist; multiple artists stay `ambiguous`. Genre is filled only when absent and consistent.
- Evidence records basis/reason tokens and aggregate coverage; no private values are emitted. Non-catalog item types (`STREAM`, `AGGREGATE_NON_CATALOG_PLAY_TIME`, `TIMED_METADATA_PING`, etc.) stay unresolved.
- Optional stored metadata sources: `amstats.ingestion.recording_sources` reads Track Play History, Daily Tracks, Recently Played, Favorites, and Container Details `ALBUM` rows conservatively when present. History-only candidates never change strict resolver behavior or known-artist resolution; album-container genres are not used to synthesize a single track genre.
- Additional conservative tiers run only after the base tier stays unresolved: stored album metadata, album-artist consensus (at least two distinct known track titles sharing one artist, no conflicting album metadata), and corroborated history title+artist (exact title/album/duration plus one artist across at least two history sources or stronger album evidence). Conflicting evidence becomes `ambiguous` rather than filling.
- Reconciled dashboard rules: only `confirmed`/`probable` results fill missing observed fields (known values are never overwritten); ambiguous/unresolved rows stay unchanged; grouping/sorting/conservation match `amstats.reports.dashboard`; `--days-output` emits reconciled day details. The preview stays under ignored `analysis/local/reconciliation/` and never overwrites `analysis/local/dashboard.json`.

Run the synthetic tests with `uv run --project analysis python analysis/tests/test_recording_identity.py`, `.../test_reconcile.py`, and `.../test_reconcile_dashboard.py`.

### Private output privacy and retention

All local report, JSON, cache, and overlay writers use `analysis/amstats/storage/private_io.py`: atomic same-directory temp file, flush/fsync, `os.replace`, owner-only permissions (files `0600`, newly created directories and `analysis/local/` tree `0700`). Pre-existing unrelated caller-supplied directories outside `analysis/local/` are not chmod'ed. The reconciliation overlay persists row-keyed observed/query metadata needed for traceability, so treat it as private: keep it under ignored `analysis/local/`, never paste it into logs/commits/issues, and delete it when no longer needed.

Run `just privacy` (or `env PYTHONPATH=analysis uv run --project analysis python -m amstats.validation.privacy_check`); synthetic privacy tests are part of `just test-python`.

## Shared handoff schema

`analysis/local/dashboard.json` is a UTF-8 JSON object:

```json
{
  "schemaVersion": 1,
  "endDate": "YYYY-MM-DD",
  "rows": [
    {"date": "YYYY-MM-DD", "artist": "string or null", "genre": "string or null", "milliseconds": 12345}
  ]
}
```

- `schemaVersion` is integer `1`; `endDate` is the latest local date among included rows.
- `rows` contains only grouped rows with positive integer `milliseconds`; `artist` and `genre` are nullable and unknown attribution is never dropped.
- `--duckdb-output PATH` additionally writes the additive normalized `listening.duckdb` sibling used by the app's database-backed readers; `dashboard.json` remains the schemaVersion 1 handoff.

## Reports

CLI output is aggregate-only: mode (`enrich`/`baseline`), scanned/selected/positive/included/grouped row counts, distinct dates, `endDate`, excluded duration/local-time counts by reason, included duration anomalies, unique/ambiguous/unmatched outcomes by events/milliseconds, unknown attribution totals, and artist provenance for all time plus the trailing 30-day window.

The ignored sidecar (`analysis/local/dashboard-report.json` by default) contains detailed provenance/reason stats for all time and the trailing 30-day window (`endDate - 29 days` through `endDate`), with `AGGREGATE_NON_CATALOG_PLAY_TIME`, `STREAM`, and other rows separated as strata. It includes `schemaVersion`, `mode`, `endDate`, `last30DaysWindow`, `allTime`, `last30Days`, and `dailyTracksIndex` diagnostics (no metadata values).

## Limitations

- The library is a single current snapshot; deleted tracks and later metadata edits can leave historical events unmatched/ambiguous. No fuzzy matching, edition stripping, duration tie-breaking, or cross-field fallback is attempted.
- Daily Tracks requires an exact UTC date + normalized title key with one unambiguous artist; no title-only fallback, no genre inference from artist, no duration tie-breaking. Daily Tracks lags Play Activity by several days.
- `PLAY_END` rows are raw end-event segments, not deduplicated plays; pause/scrub/repeat segments are included by design.
- A positive-duration row without a usable local timestamp/offset cannot be placed in the date-keyed handoff; see excluded local-time reporting.
- An export with no included rows fails with a safe error because `endDate` would be undefined.
- Single-user, local-only analysis: no network, no cross-user aggregation, and no personal data should be committed or logged.

## Replay album context and insights

`analysis/amstats/reports/replay.py` keeps `schemaVersion: 1` and existing all-context album rankings unchanged. Ranked albums gain optional `albumContextMilliseconds` and `unknownContextMilliseconds`, computed from eligible catalog AUDIO `PLAY_END` rows, exact cleaned album label, and local year/month boundaries. `Container Type` is case-insensitive: `ALBUM` counts toward album context; blank/`UNKNOWN` counts toward unknown; other known contexts remain in all-context only. Album + unknown context never exceeds all-context milliseconds. Missing `Container Type` yields `null`; present with no matching rows yields `0`.

`analysis/amstats/reports/insights.py` writes `analysis/local/insights.json` from `replay.json`, keeping stable insight fields (`id`, `kind`, `period`, `title`, `detail`, `evidence`, `score`, `comparison`) intact. Each insight also carries optional additive `presentation` (version 1): kicker/statement/context, delta/stat, comparison/visual, up to 5 metrics, up to 3 drivers, and optional artist movers with strict matched-window rules. Readers treat `presentation` as optional and fall back to the stable fields; presentation never changes scores, ordering, IDs, or `evidence`. CLI output remains aggregate-only.

## Song explorer, day play counts and song behavior

`analysis/amstats/metrics/song_explorer.py` writes the searchable `songs.json` archive from Daily Tracks monthly counters. `analysis/amstats/metrics/song_behavior.py` writes the additive sibling `analysis/local/song_behavior.json` (schemaVersion 1, private 0600, atomic, aggregate-only stdout, no network); behavior joins to songs by `id`, so archives without it still decode.

When `amstats.reports.dashboard` runs with `--days-output`, it streams `Apple Music - Play History Daily Tracks.csv` and enriches matching day rows only when exact ISO date, normalized title, and normalized artist equal a non-radio AUDIO Daily Tracks description mapping to exactly one `Track Identifier`. Matched rows gain optional `plays`, `skips`, `playSource: "daily_tracks_exact"`; the payload gains optional `playCoverage` (`available`, `through`, matched/unmatched/ambiguous counts, reasons). Dates after the Daily Tracks cutoff have no play fields; the app falls back to time ordering with an honest caption.

`song_behavior.json` contains `schemaVersion`, `through`, `dailyTracksThrough`, `playActivity` availability counts, `thresholds`, `definitions`, `outliers`, and per-song `summary`, `months`, `hours`, and `monthsTruncated`:

- **Counters**: Daily Tracks `Play Count`/`Skip Count` are Apple daily counters (not PLAY_END segments); `attempts = plays + skips`; `skipRate = skips / attempts` (null at zero). No dislikes/abandonment inferred.
- **Repeats/completion**: `repeatPlays` sums `max(plays - 1, 0)` per song-day; `repeatRate = repeatPlays / plays`. `naturalEndDayRate` is day-level (`naturalEndDays / completionEvidenceDays`); `completionRate` is segment-based from matched `NATURAL_END_OF_TRACK` PLAY_END rows. Missing/unmatched Play Activity yields `null` playActivity and omits held-to-end/skip-back outliers rather than zero-filling.
- **Matching/heatmap**: Play Activity uses only positive-duration `AUDIO PLAY_END` rows with valid UTC timestamps, matched via unambiguous Daily Tracks artist + unique title/artist Track Identifier. `months` is sparse (max 240/song); `hours` counts parsed local hours. Missing months are distinct from recorded zero.
- **Outliers/confidence**: deterministic thresholds are embedded in `thresholds` (e.g. `mostSkipped` ≥10 attempts/≥3 skips; `mostReplayed` ≥10 plays/≥2 repeats; `heldToEnd` ≥10 segments; `skipBacks` ≥5 segments/≥2 backward skips; `recentShifts` 30-day vs prior ≥5 attempts each and ≥25-point skip-rate shift), capped at 8/category. Confidence is `none`/`low` (<10 attempts)/`medium` (≥10)/`high` (≥30 attempts and ≥5 active days), surfaced as a sample note.

## Library insights

`analysis/amstats/reports/library_insights.py` builds an offline snapshot of library additions, playlists, favorites, activity, and listening attribution from export files using stdlib plus `analysis/amstats/ingestion/library.py`, writing private 0600 JSON atomically (`analysis/local/library_insights.json` by default).

```sh
env PYTHONPATH=analysis UV_OFFLINE=1 uv run --project analysis --frozen python -m amstats.reports.library_insights \
    --input temp \
    --output analysis/local/library_insights.json

uv run --project analysis python analysis/tests/test_library_insights.py
```

SchemaVersion 1 includes `throughDate`, `summary`, `additions`, `playlists`, `favorites`, `activity`, `listening`, and `limitations`:

- **summary/additions**: current track/album/artist/playlist/favorite/membership counts; additions by UTC year/month plus earliest/latest dates using `Date Added To Library`, `Date Created In Library`, and playlist `Added Date` (valid ISO-8601/date-only/epoch forms; invalid dates omitted and noted).
- **playlists/favorites**: container counts by type, item references (resolved via Track Identifier / Apple Music Track Identifier / Purchased Track Identifier; duplicates kept in raw totals), largest/recent playlists, favorite totals by type/year/month/preference.
- **activity/listening**: per-year/month library events and added/removed deltas with transaction-type counts; listening streams `Apple Music Play Activity.csv` with the same inclusion rules as `dashboard.py`, attributing to the current library only via conservative unique exact normalized title + album matches. `inLibraryMs + notInLibraryMs == includedMs` is asserted; `topArtists` is capped (default 10) and sorted deterministically.
- Missing/unreadable/empty export files degrade to zero/null counts plus explicit `limitations` notes; CLI output is aggregate-only.

## Local-first artwork

The macOS app extracts local album, playlist, and artist artwork offline during import via `amstats.discovery.library_artwork`, `playlist_artwork`, and `artist_artwork`. `macos/MusicLibraryBridge --export-artwork` remains a standalone CLI for scanning `iTunesLibrary` and `~/Music/Music/Media.localized` (or `--media-dir <path>`) via AVFoundation metadata. Extracted artwork uses a private `schemaVersion` 1 manifest under `<data-dir>/artwork/` (0700 dirs, 0600 files) with hashed lookup keys (`albumArtist`, `titleArtist`, `catalogId`, `artwork-key-v1`); raw metadata never appears in filenames or manifests. Output is aggregate-only, offline, and skips symlinks.

## Package layout (`analysis/amstats/`, `analysis/tests/`, `analysis/experiments/`)

All Python code lives inside packages under `analysis/` — there are no bare `.py` scripts at the top level. Subpackage `__init__.py` files import lazily so `import amstats` never imports heavy modules or optional ML dependencies (`numpy`, `scipy`). Run modules with `PYTHONPATH=analysis`:

```sh
PYTHONPATH=analysis uv run --project analysis python -m amstats.reports.dashboard --help
```

| Directory | Modules |
| --- | --- |
| `amstats/common.py` | Shared stdlib-only helpers (dates, quantiles, formatting, percentages, `locate_activity_dir`) |
| `amstats/storage/` | `private_io`, `export_cache`, `event_cache`, `demo`; internal DuckDB helpers (`duckdb_snapshot`, `duckdb_eras`, `duckdb_library`, `duckdb_library_details`, `duckdb_replay`, `duckdb_songs`, `staged_reports`) |
| `amstats/ingestion/` | `library`, `events`, `segments`, `recording_sources`, `music_metadata`, `itunes_metadata`, `catalog_metadata` |
| `amstats/identity/` | `recording_identity`, `reconcile`, `reconcile_dashboard`, `enrichment`, `itunes_lookup` |
| `amstats/metrics/` | `history`, `statistics_export`, `song_explorer`, `song_behavior`, `sessions`, `diurnal`, `listening_cycles`, `weekly_profile`, `cooccurrence`, `topography`, `inference` |
| `amstats/reports/` | `dashboard`, `replay`, `insights`, `library_insights`, `library_extended`, `eras`, `local_recovery` |
| `amstats/discovery/` | `discovery`, `ml_contract`, `ml_data`, `ml_vectors`, `library_artwork`, `playlist_artwork`, `artist_artwork` |
| `amstats/validation/` | `privacy_check`, `recording_validation`, `era_check`, `noncatalog_audit`, internal `replay_reconciliation` |
| `experiments/` | `ml_baselines`, `ml_benchmark`, `ml_lifecycle`, `replication_audit`, `import_index` (outside production import path; see `analysis/experiments/README.md`) |
| `benchmarks/` | `import_latency` standalone import-pipeline benchmark (not part of app path) |
| `tests/` | All synthetic unit, regression, and package boundary tests (`just test-python`) |

Production code under `amstats/` never imports from `experiments/`.
