# Analysis — Local Dashboard Data Handoff

`analysis/amstats/reports/dashboard.py` builds the private, grouped dashboard data handoff from an extracted Apple Music Activity export. It is local and read-only, uses the Python standard library plus the local DuckDB/Polars project dependencies (`analysis/pyproject.toml`) for offline analysis and optional DuckDB output, and makes no network requests.

`analysis/local/` is ignored by git. The handoff contains personal listening history; do not commit it or paste its rows into logs or messages. The CLI prints aggregate counts only.

## Run

From the repository root, using `uv`:

```sh
# Build analysis/local/dashboard.json from the default --input temp
env PYTHONPATH=analysis uv run --project analysis python -m amstats.reports.dashboard

# Explicit input and output (defaults shown); sidecar defaults to
# analysis/local/dashboard-report.json next to --output
env PYTHONPATH=analysis uv run --project analysis python -m amstats.reports.dashboard \
    --input temp \
    --output analysis/local/dashboard.json

# Exact-library baseline mode (disables conservative artist recovery)
env PYTHONPATH=analysis uv run --project analysis python -m amstats.reports.dashboard --baseline

# Run the synthetic-fixture unit tests
uv run --project analysis python analysis/tests/test_dashboard.py
```

## Synthetic demo dataset (`just demo`)

For a try-it-now dataset without waiting for a real Apple Music export, run:

```sh
just demo
# or with explicit options:
env PYTHONPATH=analysis uv run --project analysis --extra ml python -m amstats.storage.demo --clean
# export only, no pipeline:
env PYTHONPATH=analysis uv run --project analysis python -m amstats.storage.demo --no-pipeline
```

`analysis/amstats/storage/demo.py` deterministically generates a fictional Apple Music Activity export under the
git-ignored `analysis/local/demo/export/` and then runs the existing offline pipeline into
`analysis/local/demo/data/` (`dashboard.json`, `days.json`, `dashboard-report.json`,
`replay.json`, `insights.json`, `statistics.json`, `songs.json`, `song_behavior.json`, `eras.json`/`eras.md`,
`library_insights.json`, and `discovery.json` when the `ml` extra is installed). It includes ~268 fictional library rows,
~150 songs, 34 invented artists, 15 genres, 12 playlists (folders, nested, shared, favorite,
smart, subscribed), imports with ISRCs, albums/artists/activity archives, favorites, a multi-year
Play Activity history with an over-24-hour anomaly, pause/scrub/crossfade segments, aggregate
non-catalog and stream rows, unknown metadata, and listening gaps between three eras. Same seed
gives identical bytes.

Everything is synthetic and stays under `analysis/local/demo/`; the script refuses to write into
`temp/` or real `analysis/local/` outputs. `--skip-discovery` is available for environments
without `numpy`/`scipy`; `--scale small` creates a quick fixture for tests. `amstats.reports.eras` validates
input-to-output conservation for any export by default, so the demo invokes the same
unmodified `eras.main` entry point. Historical frozen totals are checked only with the
explicit opt-in `--strict-baseline` flag. Output is aggregate counts and timings only, followed
by launch instructions:

```sh
macos/run.command "$PWD/analysis/local/demo/data/dashboard.json"
macos/run.command --verify "$PWD/analysis/local/demo/data/dashboard.json"
```

`--input`/`--data-dir` importing is supported by the app (see `macos/README.md`); the demo snapshot can also be passed
directly. Tests live in `analysis/tests/test_demo.py`.

`--input` may point at the extracted export root or directly at an `Apple Music Activity` folder; matching folders are discovered recursively. Output directories are created as needed. Both the dashboard JSON and its aggregate sidecar are written atomically: JSON is written to a temporary file in the destination directory, flushed, then moved into place with `os.replace`, and the temporary file is removed on failure. `--report` overrides the sidecar path; otherwise the sidecar is written as `<output-stem>-report.json` beside `--output`.

## Method

- Export discovery and library loading use `analysis/amstats/ingestion/library.py`: `locate_activity_dir` (with a tolerant fallback when Daily Tracks is absent), `load_json_zip`, `TRACKS_ZIP`, `PLAY_ACTIVITY_CSV`, `build_track_index`, `classify_match`, `parse_duration_ms`, `parse_utc_offset_seconds`, and `local_from_event`.
- Only `Media Type = AUDIO` and `Event Type = PLAY_END` rows are selected. The Play Activity CSV is streamed with `csv.reader`; it is never loaded into memory as a whole.
- Every finite positive integer `Play Duration Milliseconds` value is included without deduplication or caps, including durations flagged as anomalies. Zero, negative, blank, fractional, non-finite, and non-numeric durations are excluded from the handoff and counted separately.
- Local dates come from `Event Start Timestamp` (UTC) plus the recorded integer `UTC Offset In Seconds`, requiring an explicit UTC/offset timestamp and an offset within ±14 hours. Positive-duration rows with a missing/invalid timestamp or offset cannot be assigned an ISO date; they are excluded and reported by reason and milliseconds.
- Attribution uses conservative exact normalized `Song Name` + `Album Name` matching against Library Tracks. A unique normalized title+album key with a single consistent (artist, genre) metadata pair is attributed exactly as in the baseline.
- **Default enrich mode** adds conservative offline enrichment layers (artist-only recovery below, plus optional metadata normalization when `--music-library`, `--itunes-cache`, or `--catalog-metadata` are supplied):
  1. **Artist-consistent library resolution:** an ambiguous exact title+album key whose candidates all share one non-empty normalized artist resolves that artist even when genres conflict (`genre` stays `null`). Keys with conflicting artists or missing artists stay unresolved.
  2. **Daily Tracks UTC-date + normalized-title fallback:** rows still lacking an artist may use `Apple Music - Play History Daily Tracks.csv` only when the event's UTC date (from `Event Start Timestamp`) and normalized title map to one unambiguous normalized artist. `Track Description` is split only when `' - '` occurs exactly once and both sides are non-empty. Keys with conflicting artists/collisions are skipped; title-only matches are never used. A missing or malformed Daily Tracks file degrades gracefully with no recovery from that layer.
- `genre` is never inferred from an artist. Daily Tracks and artist-consistent resolution only recover an artist (an existing exact-match genre is preserved); unresolvable records remain null rather than guessed.
- **`--baseline` mode** disables both recovery layers and reproduces exact-library attribution only.
- Unmatched and ambiguous listening is retained in the handoff with `artist: null` and `genre: null` (or a single null field when a unique match itself lacks artist or genre). Playlist membership, playlist-only flags, play counts, and listening history are not used to build the library index or decide attribution.
- Values are grouped by `(date, artist, genre)`, summing milliseconds. Rows are sorted by date, then artist and genre, with null values last within a date. Schema version, dates, grouped totals, and total milliseconds are identical between baseline and enrich modes.

## Offline reconciliation and reconciled dashboard preview

`analysis/amstats/identity/reconcile.py` runs an offline recording-identity reconciliation over the dashboard pipeline and writes a private row-keyed overlay plus coverage report to `analysis/local/reconciliation.json` (aggregate-only stdout). It never changes the default app snapshot.

```sh
# Run reconciliation and emit the opt-in reconciled dashboard preview
# (auto-detects existing local supplemental caches; fully offline)
just reconcile

# Same with explicit paths/flags (optional offline supplements; no network)
env PYTHONPATH=analysis uv run --project analysis python -m amstats.identity.reconcile \
    --input temp \
    --output analysis/local/reconciliation.json \
    --auto-supplements \
    --dashboard-output analysis/local/reconciliation/dashboard.json \
    --dashboard-report analysis/local/reconciliation/dashboard-report.json
```

`--dashboard-output PATH` enables the reconciled schemaVersion 1 dashboard handoff; when the flag is given without a path it defaults to `analysis/local/reconciliation/dashboard.json`. The aggregate provenance sidecar defaults to `<dashboard-output>-report.json` next to the output (`analysis/local/reconciliation/dashboard-report.json`) and can be overridden with `--dashboard-report PATH`. Optional `--music-library PATH` and `--itunes-cache PATH` reuse cached local supplements; no network access occurs. `--auto-supplements` (used by `just reconcile`) detects existing local caches at `analysis/local/music-probe/library.json` and `analysis/local/itunes-lookup/cache.json`; explicit paths still take precedence, and absent or invalid auto-detected caches are skipped safely so reconciliation still runs without them.

### Conservative missing-artist inference tier

`recording_identity.Resolver` keeps its strict default contract (`Resolver(candidates).resolve(query)` never merges on title alone). Reconciliation opts into the explicit `infer_missing_artist=True` mechanism (default-on via `make_resolver`, `run_reconciliation`, and the CLI; disable with `--no-infer-artist`). It only applies to metadata-only queries with an absent artist, a present title, a catalog item type, and no query ISRC. Results are always status `probable` with `recording_key: null`, never `confirmed`.

- Candidates must match exact safe-normalized title (all qualifiers such as live/remix/clean/explicit/acoustic are preserved) and be album compatible: exact normalized album is strongest; edition-delta albums (existing base-edition helper) require duration agreement within 1000 ms; album conflicts are rejected. Missing album on either side requires an explicit duration agreement plus a unique normalized artist across duration-compatible title candidates.
- Media duration must agree within 1000 ms whenever both sides are present; conflicts disqualify candidates. Missing duration on either side only resolves with an exact album/title match and a unique artist; otherwise it stays unresolved or ambiguous.
- All surviving compatible candidates must share one normalized artist. Multiple distinct artists are `ambiguous` and never guessed. Genre is filled only when absent and consistent (or preserved when known); genre conflicts leave genre null.
- Evidence records the basis (`title:exact`, `album:exact`/`album:edition_diff`/`album:missing`, `duration:within_1000ms`/`duration:unavailable`, `artist:unique_normalized`) and reason (`inferred_title_exact_album_duration`, `inferred_title_exact_album_unique_artist`, `inferred_title_edition_album_duration`, `inferred_title_missing_album_duration`). Aggregate coverage/report fields include `inferredArtist` (probable/ambiguous/unresolved and exact/edition/missing album basis) plus `ambiguousReasons` and `unresolvedReasons`; no private values are emitted.
- Non-catalog item types (`STREAM`, `AGGREGATE_NON_CATALOG_PLAY_TIME`, `TIMED_METADATA_PING`, etc.) stay unresolved.

#### Additional stored metadata extraction (offline, conservative)

`amstats.ingestion.recording_sources` also reads optional additional Apple export files when present; missing, malformed, or ambiguous duplicates degrade to no rows without failing reconciliation:

- `Apple Music - Track Play History.csv`, `Apple Music - Play History Daily Tracks.csv`, `Apple Music - Recently Played Tracks.csv`, and `Apple Music - Favorites.csv` are parsed only when their description contains exactly one `' - '` separator, yielding `Artist - Title` title+artist-only candidates with `album`/`duration_ms`/`genre`/`isrc`/`catalog_id` equal to `None`. Sources are recorded as `track_play_history`, `daily_tracks_history`, `recently_played_tracks`, and `favorites_history`. These history-only candidates are routed out of the strict catalog indexes and never change `Resolver(candidates)` strict behavior or known-artist resolution.
- `Apple Music - Container Details.csv` `ALBUM` containers are parsed with the first `' - '` delimiter as `Artist - Album`; the raw `Artists` field is retained and exposed separately via `recording_sources.load_album_metadata(root)` (source `container_details_album`), never as a fake title candidate. Multi-artist list mismatches, placeholder album artists (`Various Artists`, unknown), conflicting records for the same album, and containers whose artist conflicts with known exact-album candidates are rejected.
- Album-container `Genres` are multi-valued per album and are deliberately not used to synthesize a single track genre; no network or fuzzy matching is used.

#### Additional conservative missing-artist tiers

These tiers are evaluated only after the legacy missing-artist tier returns `unresolved` with reason `inferred_no_artist_candidate` or `noncatalog`, so existing duration conflicts, ambiguities, confirmed semantics, and non-catalog item types are never overridden. All applied results are `probable` with `recording_key: null`:

- **Stored album metadata** (`reason: inferred_album_metadata`, token `album:container_details_exact`): exact normalized query album must map to one unambiguous container album artist with no conflicting known exact-album candidate artist. High-confidence stored metadata only; multi-artist/compilation-shaped records stay unresolved.
- **Album artist consensus** (`reason: inferred_album_artist_consensus`, token `album:consensus_exact`): exact normalized query album must have at least two distinct normalized track titles from known catalog/supplement candidates, all sharing exactly one normalized artist with zero conflicting artists and no conflicted album-container metadata. Edition variants, missing albums, single-track albums, and multi-artist albums are rejected (no fuzzy/edition collapse).
- **Corroborated history title+artist** (`reason: inferred_title_history_artist`, token `title:history_exact`): exact normalized title, query album and media duration present, and one unique normalized artist across all history-only sources; requires at least two distinct history sources (or agreement with stronger album evidence). A single un-corroborated history source is ignored, conflicting history artists stay unresolved, and a strong history claim conflicting with album evidence returns `ambiguous` (`ambiguous_inferred_sources`, token `conflict:cross_source_artist`) without filling.

Aggregate reports extend `inferredArtist.byBasis` with `album_metadata`, `album_consensus`, and `title_history`; `provenance` adds `albumMetadataCount`, `albumMetadataDistinctAlbums`, and `albumMetadataSources`, and `candidateSources` includes any discovered history-only sources. `reconcile_dashboard` mirrors `inferredArtistBasis` in its private sidecar and CLI summary prints the new tier counts; no private values are emitted. Limitations: rows with missing/conflicting album metadata, edition mismatch, multi-artist/compilation albums, non-catalog item types, explicit duration conflicts, or titles without corroborated stored artist evidence remain unassigned.

Reconciled dashboard rules:

- `--days-output PATH` can be supplied with `--dashboard-output` to emit day details using the same reconciled artist and genre values. The app import uses these paired outputs with export-local evidence; optional supplemental caches are not automatically applied to imports.
- Only resolver results with status `confirmed` or `probable` fill fields missing from the observed dashboard row. Known observed artist/genre values are never overwritten.
- Ambiguous and unresolved rows stay unchanged with null attribution where observed is null.
- Rows are grouped and sorted deterministically exactly like `amstats.reports.dashboard` (date, then artist, then genre, with nulls last). Total milliseconds and per-date totals are conserved exactly and checked before writing.
- The private overlay remains at `--output`; provenance and conservation summaries appear only in aggregate form in stdout and the sidecar report, never names, titles, or identifiers.
- The reconciled dashboard is written only to the ignored `analysis/local/reconciliation/` path; it does not overwrite `analysis/local/dashboard.json`.
- Opt-in app preview: launch the app directly with the reconciled snapshot, for example `macos/run.command "$PWD/analysis/local/reconciliation/dashboard.json"` (or `just dev "$PWD/analysis/local/reconciliation/dashboard.json"`). The app reads whichever `dashboard.json` path it is given; `just reconcile` deliberately leaves the default `analysis/local/dashboard.json` untouched. To make reconciled attribution the default without an explicit path, either select/launch the preview snapshot as the persistent snapshot path in the app or replace the default snapshot with the reconciled one only after backing it up; full app auto-switching remains a separate follow-up.

Run the synthetic tests with `uv run --project analysis python analysis/tests/test_recording_identity.py`, `uv run --project analysis python analysis/tests/test_reconcile.py`, and `uv run --project analysis python analysis/tests/test_reconcile_dashboard.py`.

### Private output privacy and retention

All local report, JSON, cache, and overlay writers use `analysis/amstats/storage/private_io.py`: outputs are written atomically via a same-directory temporary file, flushed/fsynced, replaced with `os.replace`, and given owner-only permissions (files `0600`, newly created directories and the `analysis/local/` private tree `0700`). Pre-existing unrelated caller-supplied directories outside `analysis/local/` are not chmod'ed. The reconciliation overlay (`analysis/local/reconciliation.json`) persists row-keyed observed/query metadata needed for traceability, so treat it as private raw-metadata-like data: keep it under ignored `analysis/local/`, never paste it into logs/commits/issues, and delete it (plus `analysis/local/reconciliation/`) when no longer needed. A reduced raw-metadata overlay (row-keyed fill mapping only) is a possible future hardening option but is not required by default.

Run the privacy regression check with `just privacy` (or `env PYTHONPATH=analysis uv run --project analysis python -m amstats.validation.privacy_check`); its synthetic unit tests are part of `just test-python`.

## Shared handoff schema

`analysis/local/dashboard.json` is a UTF-8 JSON object:

```json
{
  "schemaVersion": 1,
  "endDate": "YYYY-MM-DD",
  "rows": [
    {
      "date": "YYYY-MM-DD",
      "artist": "string or null",
      "genre": "string or null",
      "milliseconds": 12345
    }
  ]
}
```

- `schemaVersion` is the integer `1`.
- `endDate` is the latest local date among included rows, formatted `YYYY-MM-DD`.
- `rows` contains only grouped rows with positive integer `milliseconds`; `artist` and `genre` are nullable strings and unknown attribution is never dropped.
- `--duckdb-output PATH` additionally writes the additive normalized `listening.duckdb` sibling used by the app's database-backed readers; `dashboard.json` remains the schemaVersion 1 handoff.

## Reports

The CLI prints aggregate diagnostics only (never song/album names, artist/genre strings, identifiers, or paths from the export):

- mode (`enrich` by default or `baseline` with `--baseline`);
- scanned rows, AUDIO `PLAY_END` rows, positive-duration rows, included rows, grouped rows, distinct dates, and `endDate`;
- excluded duration counts by category (zero, negative, non-integer, non-numeric, non-finite, blank) and negative duration milliseconds;
- excluded local-time counts by reason and milliseconds;
- included duration anomalies: over 24 hours, over 7 days, and play duration greater than positive-integer media duration with excess milliseconds;
- unique / ambiguous / unmatched match outcomes by events and milliseconds, unmatched reasons, and unknown-artist/unknown-genre attribution totals;
- included-row artist provenance (exact library, artist-consistent, Daily Tracks UTC-date+title, optional music-library/catalog metadata recovery, unresolved residual) for all time and the trailing 30-day window.

The ignored aggregate sidecar (`analysis/local/dashboard-report.json` by default) contains the detailed provenance/reason stats for both all time and the trailing 30-day window ending at `endDate` (inclusive, `endDate - 29 days` through `endDate`), with `AGGREGATE_NON_CATALOG_PLAY_TIME`, `STREAM`, and other rows separated as strata:

- `schemaVersion`, `mode`, `endDate`, and `last30DaysWindow`;
- `allTime` and `last30Days`, each with total events/milliseconds, baseline artist-resolved/unknown attribution, artist and genre provenance, residual totals by reason, Daily Tracks fallback outcomes (`matched`, `collision`, `no_match`, `unavailable`, `missing_key`), unknown totals, recovery relative to baseline, and the same provenance/residual breakdown per item-type stratum (`aggregate_non_catalog_play_time`, `stream`, `other`);
- `dailyTracksIndex`: aggregate Daily Tracks parse diagnostics (availability, rows scanned/parsed/skipped, unique/collision keys, unsplit descriptions, invalid dates) without any metadata values.

## Limitations

- The library is a single current snapshot; deleted tracks and later metadata edits can cause historical events to be unmatched or ambiguous. No fuzzy matching, edition stripping, duration tie-breaking, or cross-field library fallback is attempted.
- Daily Tracks is used only with an exact UTC date plus normalized title key and a single unambiguous artist; there is no title-only fallback, no genre inference from artist, and no duration tie-breaking. Daily Tracks also lags Play Activity by several days, so the newest window may remain partially unresolved.
- `PLAY_END` rows are raw end-event segments, not deduplicated plays; pause/scrub/repeat segments are all included by design.
- A positive-duration row without a usable local timestamp/offset cannot be placed in the date-keyed handoff; see the excluded local-time report.
- An export with no included rows fails with a safe error because `endDate` would be undefined.
- Single-user, local-only analysis: no network, no cross-user aggregation, and no personal data should be committed or logged.

## Replay album context

`analysis/amstats/reports/replay.py` keeps `schemaVersion: 1` and existing all-context album rankings (`albums[].name`, `milliseconds`, `plays: null`) unchanged. Each ranked album adds optional fields `albumContextMilliseconds` and `unknownContextMilliseconds`, computed from the same eligible catalog AUDIO `PLAY_END` rows, exact cleaned album label, and local year/month period boundaries as the all-context total.

Container Type is case-insensitive: `ALBUM` counts toward album context; blank and `UNKNOWN` count toward unknown context; other known contexts (for example playlists or radio) remain in the all-context total only. Album context plus unknown context never exceeds all-context milliseconds. These labels describe export playback containers, not user intent or verified container identity. When the optional `Container Type` column is absent, both fields are `null` (unavailable); when the column is present, an album with no matching rows in a context reports `0`.

## Replay insights and presentation schema

`analysis/amstats/reports/insights.py` writes `analysis/local/insights.json` from the private `replay.json` archive. The archive keeps `schemaVersion: 1`, `through`, and ranked `insights`. Every insight keeps its legacy fields unchanged (`id`, `kind`, `period`, `title`, `detail`, `evidence`, `score`, `comparison`) so deterministic IDs, ranking, filtering, and older readers continue to work.

Each insight also carries an optional additive `presentation` object (`presentation.version: 1`). Readers must treat it as optional: when it is missing, has an unsupported version, or is malformed, the Swift model falls back to the legacy fields. The payload is generated only from archive numbers and contains:

- `kicker`, `statement`, `context` — short editorial labels and period context;
- `delta` (`text`, `direction`: `up|down|flat`, `caption`) and `stat` (`value`, `label`, `caption`) — the at-a-glance hero;
- `comparison` (`unit`, `current`/`prior` with `label`, `value`, `valueText`) and `visual` (`comparison`, `bars`, `share`, `day_strip`, or `movement` with bounded fractions);
- up to 5 `metrics` (`label`, `value`, `caption`, `deltaText`, `direction`) and up to 3 factual `drivers`;
- optional `artists` (`title`, `subtitle`, `movers`, `comparedCount`, `capped`). Movers include `name`, `status` (`top`, `up`, `down`, `new`, `dropped`, `steady`), ranks, clamped `priorShare`/`currentShare`, `rankText`, `shareText`, `timeText`, and `deltaText`. Two-period artist movers are emitted only for strict matched windows: equal day count on both sides and the prior retained period ending exactly at the matched cutoff. Single-period artist mixes are emitted for dominance and top-five share; artist rank changes emit top-list movement rows.

Presentation never changes candidate scores, ordering, IDs, or the `evidence` string. The CLI still prints only aggregate counts (never artist names), and raw `key=value` evidence stays available for backwards compatibility while the card UI renders the structured fields and hides humanized technical details behind an optional "How this is derived" disclosure.

## Song explorer, day play counts and song behavior

`analysis/amstats/metrics/song_explorer.py` (or `just songs`, which now also runs `analysis/amstats/metrics/song_behavior.py`) writes the searchable `songs.json` archive from Daily Tracks monthly counters. `analysis/amstats/metrics/song_behavior.py` (`just song-behavior`) writes the additive sibling `analysis/local/song_behavior.json` (schemaVersion 1, private 0600, atomic, aggregate-only stdout, no network). `amstats.metrics.song_explorer` is unchanged and backward compatible; the behavior sibling is joined to songs by `id`, so archives without it continue to decode.

### Day Detail play counts in `days.json`

When `amstats.reports.dashboard` is run with `--days-output`, it also streams `Apple Music - Play History Daily Tracks.csv` and enriches matching day rows conservatively. A day row matches only when its exact ISO date, normalized title and normalized artist equal a non-radio AUDIO Daily Tracks row description (`Artist - Title`) and that key maps to exactly one `Track Identifier`. Ambiguous keys (multiple identifiers for the same date/title/artist) and unmatched rows are left unenriched. Matched rows gain optional `plays`, `skips` and `playSource: "daily_tracks_exact"`; the payload gains an optional top-level `playCoverage` object (`available`, `through`, `matchedDayRows`, `unmatchedDayRows`, `ambiguousKeys`, reason counters). Existing row fields, time totals, conservation and schemaVersion remain unchanged. Dates after the Daily Tracks cutoff simply have no play fields, and the app falls back to time ordering with an honest caption instead of treating PLAY_END segments as plays. Daily Tracks `Date Played` is matched to the local day used by dashboard rows; timezone-boundary cases can remain unmatched rather than guessed.

### `song_behavior.json` schema (schemaVersion 1)

```json
{
  "schemaVersion": 1,
  "through": "YYYY-MM-DD",
  "dailyTracksThrough": "YYYY-MM-DD",
  "playActivity": {
    "available": true,
    "rowsScanned": 0, "playEndAudioRows": 0, "matchedRows": 0,
    "unmatchedRows": 0, "unavailableReason": null
  },
  "thresholds": {
    "minOutlierAttempts": 10, "minOutlierSkips": 3,
    "minReplayPlays": 10, "minReplayRepeatPlays": 2,
    "minCompletionSegments": 10, "minSkipBackSegments": 5,
    "minSkipBackCount": 2, "minRecentAttemptsPerWindow": 5,
    "recentWindowDays": 30, "minSkipRateShift": 0.25,
    "maxMonthsPerSong": 240, "maxOutliersPerCategory": 8,
    "confidenceLowAttempts": 10, "confidenceMediumAttempts": 30
  },
  "definitions": { "...documented label definitions..." },
  "outliers": {
    "mostSkipped": [{"id": "song-id", "value": 0.4, "skipRate": 0.4, "skips": 8, "plays": 12, "attempts": 20}],
    "mostReplayed": [], "heldToEnd": [], "skipBacks": [], "recentShifts": []
  },
  "songs": [{
    "id": "song-id",
    "summary": {
      "totalPlays": 12, "totalSkips": 8, "attempts": 20, "skipRate": 0.4,
      "repeatPlays": 2, "repeatDays": 1, "repeatRate": 0.166667,
      "naturalEndDays": 4, "completionEvidenceDays": 6, "naturalEndDayRate": 0.666667,
      "milliseconds": 2400000, "avgPlayDurationMs": 200000,
      "activeDays": 7, "firstDay": "YYYY-MM-DD", "lastDay": "YYYY-MM-DD",
      "confidence": "medium",
      "playActivity": {
        "segments": 40, "naturalEndSegments": 34, "completionRate": 0.85,
        "skippedForwardSegments": 3, "skippedBackwardSegments": 3,
        "repeatPlaySegments": 8, "averageListenShare": 0.91
      }
    },
    "months": [{"month": "YYYY-MM", "plays": 3, "skips": 1, "milliseconds": 600000,
                 "repeatPlays": 1, "naturalEndDays": 1}],
    "hours": {"8": 2, "9": 1},
    "monthsTruncated": false
  }]
}
```

Definitions and honest limitations:

- **Counters**: Daily Tracks `Play Count` and `Skip Count` are Apple's separate daily counters (not PLAY_END segments). `attempts = plays + skips`; `skipRate = skips / attempts` (null when attempts is 0). No dislikes or abandonment are inferred.
- **Repeats/restarts**: `repeatPlays` sums `max(plays - 1, 0)` per song-day (extra same-day plays beyond the first); `repeatDays` counts days with `plays >= 2`; `repeatRate = repeatPlays / plays`. This is a same-day repetition signal, not proof of consecutive-track looping. `repeatPlaySegments` and `skippedBackwardSegments` come only from matched Play Activity `PLAY_END` rows and are kept separate from Daily Tracks counters.
- **Completion**: Daily Tracks `End Reason Type` is a row-level dominant reason, so `naturalEndDayRate` is a day-level signal (`naturalEndDays / completionEvidenceDays`), not per-play completion. `completionRate` is `NATURAL_END_OF_TRACK` matched PLAY_END segments divided by all matched PLAY_END segments and is explicitly labeled as segment-based. If Play Activity is missing/unreadable or a song cannot be matched unambiguously, `playActivity` is `null` and `heldToEnd`/`skipBacks` are omitted rather than zero-filled.
- **Play Activity matching**: only `AUDIO` `PLAY_END` rows with positive integer play duration and a valid UTC timestamp are streamed. A row resolves only when an unambiguous Daily Tracks (UTC date, normalized title) artist and a unique (normalized title, normalized artist) Track Identifier agree; ambiguous or unmatched rows are counted and never guessed. `averageListenShare` uses matched segments with positive integer media duration. These remain segments, not distinct plays.
- **Heatmap data**: `months` is sparse (only active `YYYY-MM` cells; at most 240 per song, with `monthsTruncated` when capped). Months absent from the source have no data, which the app draws distinctly from recorded zero. `hours` counts Daily Tracks rows per parsed local `Hours` value (0–23); invalid/missing hours are omitted. The compact payload avoids a dense per-song bin matrix.
- **Outliers**: deterministic, labeled, sorted by value then sample size then id, capped at 8 per category with minimum-sample thresholds embedded in `thresholds`: `mostSkipped` (≥10 attempts, ≥3 skips), `mostReplayed` (≥10 plays, ≥2 repeat plays), `heldToEnd` (≥10 matched segments), `skipBacks` (≥5 matched segments, ≥2 backward skips), `recentShifts` (last 30 days vs prior with ≥5 attempts each and ≥25-point skip-rate change). Every entry carries its sample sizes and metric values. These are exploratory thresholds, not judgments.
- **Confidence**: `confidence` is `none` (0 attempts), `low` (<10 attempts), `medium` (≥10), or `high` (≥30 attempts and ≥5 active days); it is surfaced as a sample note, not truth.
- **Privacy/perf**: streaming CSV parsing, standard library only, atomic 0600 writes, no identifiers/names printed to stdout or stderr; tests use synthetic fixtures only. Behavior entries align to `songs.json` ids (rows with empty/colliding identifiers excluded the same way). Real output regeneration requires a local `temp/` export; when absent, `amstats.storage.demo` produces synthetic outputs under ignored `analysis/local/demo/data/` for inspection.

## Library insights

`analysis/amstats/reports/library_insights.py` builds a broader offline snapshot of the current library, additions, playlists, favorites, library activity, and listening attribution. It reads the existing export files read-only with the Python standard library (plus `analysis/amstats/ingestion/library.py` helpers), never uses the network, and writes a private 0600 JSON file atomically (`analysis/local/library_insights.json` by default, ignored by git). Stdout contains only aggregate counts and conservation diagnostics; titles, artist names, identifiers, and rows are never printed.

```sh
# Regenerate analysis/local/library_insights.json from temp/
just library-insights

# Equivalent explicit invocation
env PYTHONPATH=analysis uv run --project analysis python -m amstats.reports.library_insights \
    --input temp \
    --output analysis/local/library_insights.json

# Run the synthetic-fixture tests
just test-library-insights
# or: uv run --project analysis python analysis/tests/test_library_insights.py
```

The schemaVersion 1 JSON contains `throughDate`, `summary`, `additions`, `playlists`, `favorites`, `activity`, `listening`, and `limitations`:

- **summary**: current snapshot row counts for tracks, albums, artists, playlists, imported tracks, favorite playlists, favorites, and playlist membership (`tracksInPlaylists`, `tracksInNoPlaylist`, `playlistOnlyTracks`, raw `playlistItemReferences`, `playlistsWithItems`).
- **additions**: track/album/artist/playlist additions by UTC year and month plus earliest/latest track and album dates, using `Date Added To Library`, `Date Created In Library`, and playlist `Added Date`. `playlistsByYear`/`playlistsByMonth` count the same all-container population as `summary.playlists` (including folders) and only valid dated containers are counted. Dates accept ISO-8601 (including fractional seconds and offsets), date-only/space-separated forms, and Unix epoch seconds/milliseconds/microseconds; missing or invalid dates are omitted and noted.
- **playlists**: container counts by `Container Type`, total/raw item references, average items per library playlist container, top five largest playlists (title, item count, added/last-played dates, favorite and shared flags), and five most recently added playlists. Playlist item references resolve against `Track Identifier`, `Apple Music Track Identifier`, or `Purchased Track Identifier`; duplicates remain in raw totals.
- **favorites**: totals from `Apple Music - Favorites.csv` by type, `Last Modified` year (`byYear`) and month (`byMonth`), and preference; invalid/missing dates are omitted from both timelines and noted.
- **activity**: per-year (`byYear`) and per-month (`byMonth`) library activity events plus added/removed track and playlist deltas, top-level totals (`addedTracks`, `removedTracks`, `addedPlaylists`, `removedPlaylists`), first/last transaction dates, and transaction-type counts. Month and year buckets use the same UTC transaction-date mapping; undated transactions still count in transaction types and top-level totals but are omitted from timelines and noted. `addItems` `Tracks` entries count as added tracks; `deleteItems` `Track Identifiers` count as removed tracks; `addContainer`, `addContainers` `Playlists` entries, and `subscribeToPlaylist` count as added playlists; `deleteContainer` counts as removed playlists. Other transaction types still count toward events and `transactionTypes`, with zero deltas.
- **listening**: streams `Apple Music Play Activity.csv` using the same inclusion rules as `amstats.reports.dashboard` (`Media Type = AUDIO`, `Event Type = PLAY_END`, positive integer duration, valid local timestamp/offset). Listening is attributed to the current library only through conservative unique exact normalized title + album matches (`library.classify_match`); ambiguous exact-key events and unmatched rows are counted in `notInLibraryMs` with separate diagnostic extras. `inLibraryMs + notInLibraryMs == includedMs` is asserted and matches the dashboard snapshot's total row milliseconds. `topArtists` is capped (default 10, `--top-artists`), sorted deterministically; track played/unplayed counts use tracks belonging to unique matched keys.
- **throughDate**: the latest included listening local date or library activity UTC transaction date, or null when unavailable.
- **limitations**: explicit notes for missing/unreadable/empty export files, unparseable dates, unresolved playlist references, activity mapping, snapshot scope, and attribution rules. Missing files degrade to zero/null counts and a note instead of failing.

The private JSON is written via a same-directory temporary file, fsynced, chmod 0600, and atomically replaced; the CLI prints aggregate counts only. Tests use synthetic fixtures only and never require or read the real export.

## Local-first artwork and opt-in network fallback

`just artwork` runs `macos/MusicLibraryBridge --export-artwork` offline. It reads
the local Music library through `iTunesLibrary` when available and also scans
local media files (default `~/Music/Music/Media.localized`, or explicit
`--media-dir <path>`) for embedded artwork via AVFoundation metadata. Extracted
artwork is downscaled to ~512 px JPEGs with SHA-256 content-hash filenames and
written to a private `schemaVersion` 1 manifest under ignored
`analysis/local/artwork/` (0700 dirs, 0600 files). Lookup keys are hashed
(`albumArtist`, `titleArtist`, `catalogId`, `artwork-key-v1`), so raw metadata
never appears in filenames or the manifest. If the Music library helper or
permission is unavailable, the local media fallback still runs when the media
directory exists; missing/unreadable sources print aggregate counts and a
generic message and exit non-zero. An existing manifest is merged deterministically
(existing entries and keys are preserved; new entries/keys fill gaps; corrupt
manifests are backed up to `manifest.json.corrupt`). The app's `ArtworkStore`
loads `analysis/local/artwork/manifest.json` beside `dashboard.json` when
present and otherwise renders placeholders. Only aggregate counts are printed;
the scan never uses the network and skips symlinks.

`analysis/amstats/discovery/artwork_fallback.py` is a separate, explicit opt-in fallback for
missing artwork:

```sh
just artwork-fetch
# or offline dry-run (no network, no writes):
env PYTHONPATH=analysis uv run --project analysis python -m amstats.discovery.artwork_fallback
```

It reuses the opt-in/no-network-by-default architecture of `amstats.identity.itunes_lookup`:
without `--enable-network` it makes no requests and writes nothing; with the flag
it reads numeric catalog IDs from the local export, asks the US iTunes Lookup
service for `artworkUrl100`/`artworkUrl60`, downloads only HTTPS `*.mzstatic.com`
images, and writes content-hash files plus a `schemaVersion` 1 manifest under
`analysis/local/artwork/itunes/` (0700/0600, atomic). Stdout is aggregate-only.
This sends numeric catalog IDs and the storefront to Apple and can reveal
listening interests; it is never run by `just artwork`, tests, or the app. Tests
use mock HTTP only (`just test-artwork-fallback` or
`uv run --project analysis python analysis/tests/test_artwork_fallback.py`).

## Package layout (`analysis/amstats/`, `analysis/tests/`, `analysis/experiments/`)

All Python code lives inside packages under `analysis/` — there are no bare
`.py` scripts at the top level of `analysis/`. Subpackage `__init__.py` files
import lazily so bare `import amstats` never imports heavy modules or optional
ML dependencies (`numpy`, `scipy`). Run modules with `PYTHONPATH=analysis`:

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
| `amstats/discovery/` | `discovery`, `ml_contract`, `ml_data`, `ml_vectors`, `artwork_fallback`, `playlist_artwork` |
| `amstats/validation/` | `privacy_check`, `recording_validation`, `era_check`, `noncatalog_audit`, internal `replay_reconciliation` |
| `experiments/` | `ml_baselines`, `ml_benchmark`, `ml_lifecycle`, `replication_audit`, `import_index` (outside the production `amstats` import path; see `analysis/experiments/README.md`) |
| `benchmarks/` | `import_latency` standalone import-pipeline benchmark (not part of the app path) |
| `tests/` | All synthetic unit, regression, and package boundary tests (`just test-python`) |

Production code under `amstats/` never imports from `experiments/`.
