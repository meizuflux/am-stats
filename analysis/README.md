# Analysis — Local Dashboard Data Handoff

`analysis/dashboard.py` builds the private, grouped dashboard data handoff from an extracted Apple Music Activity export. It is local and read-only, uses only the Python standard library (plus the repository's `analysis/library.py` helpers), and makes no network requests.

`analysis/local/` is ignored by git. The handoff contains personal listening history; do not commit it or paste its rows into logs or messages. The CLI prints aggregate counts only.

## Run

From the repository root, using `uv`:

```sh
# Build analysis/local/dashboard.json from the default --input temp
uv run --project analysis python analysis/dashboard.py

# Explicit input and output (defaults shown); sidecar defaults to
# analysis/local/dashboard-report.json next to --output
uv run --project analysis python analysis/dashboard.py \
    --input temp \
    --output analysis/local/dashboard.json

# Exact-library baseline mode (disables conservative artist recovery)
uv run --project analysis python analysis/dashboard.py --baseline

# Run the synthetic-fixture unit tests
uv run --project analysis python analysis/test_dashboard.py
```

`--input` may point at the extracted export root or directly at an `Apple Music Activity` folder; matching folders are discovered recursively. Output directories are created as needed. Both the dashboard JSON and its aggregate sidecar are written atomically: JSON is written to a temporary file in the destination directory, flushed, then moved into place with `os.replace`, and the temporary file is removed on failure. `--report` overrides the sidecar path; otherwise the sidecar is written as `<output-stem>-report.json` beside `--output`.

## Method

- Export discovery and library loading use `analysis/library.py`: `locate_activity_dir` (with a tolerant fallback when Daily Tracks is absent), `load_json_zip`, `TRACKS_ZIP`, `PLAY_ACTIVITY_CSV`, `build_track_index`, `classify_match`, `parse_duration_ms`, `parse_utc_offset_seconds`, and `local_from_event`.
- Only `Media Type = AUDIO` and `Event Type = PLAY_END` rows are selected. The Play Activity CSV is streamed with `csv.reader`; it is never loaded into memory as a whole.
- Every finite positive integer `Play Duration Milliseconds` value is included without deduplication or caps, including durations flagged as anomalies. Zero, negative, blank, fractional, non-finite, and non-numeric durations are excluded from the handoff and counted separately.
- Local dates come from `Event Start Timestamp` (UTC) plus the recorded integer `UTC Offset In Seconds`, requiring an explicit UTC/offset timestamp and an offset within ±14 hours. Positive-duration rows with a missing/invalid timestamp or offset cannot be assigned an ISO date; they are excluded and reported by reason and milliseconds.
- Attribution uses conservative exact normalized `Song Name` + `Album Name` matching against Library Tracks. A unique normalized title+album key with a single consistent (artist, genre) metadata pair is attributed exactly as in the baseline.
- **Default enrich mode** adds only two conservative artist-only recovery layers:
  1. **Artist-consistent library resolution:** an ambiguous exact title+album key whose candidates all share one non-empty normalized artist resolves that artist even when genres conflict (`genre` stays `null`). Keys with conflicting artists or missing artists stay unresolved.
  2. **Daily Tracks UTC-date + normalized-title fallback:** rows still lacking an artist may use `Apple Music - Play History Daily Tracks.csv` only when the event's UTC date (from `Event Start Timestamp`) and normalized title map to one unambiguous normalized artist. `Track Description` is split only when `' - '` occurs exactly once and both sides are non-empty. Keys with conflicting artists/collisions are skipped; title-only matches are never used. A missing or malformed Daily Tracks file degrades gracefully with no recovery from that layer.
- `genre` is never inferred from an artist. Daily Tracks and artist-consistent resolution only recover an artist (an existing exact-match genre is preserved); unresolvable records remain null rather than guessed.
- **`--baseline` mode** disables both recovery layers and reproduces exact-library attribution only.
- Unmatched and ambiguous listening is retained in the handoff with `artist: null` and `genre: null` (or a single null field when a unique match itself lacks artist or genre). Playlist membership, playlist-only flags, play counts, and listening history are not used to build the library index or decide attribution.
- Values are grouped by `(date, artist, genre)`, summing milliseconds. Rows are sorted by date, then artist and genre, with null values last within a date. Schema version, dates, grouped totals, and total milliseconds are identical between baseline and enrich modes.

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

## Reports

The CLI prints aggregate diagnostics only (never song/album names, artist/genre strings, identifiers, or paths from the export):

- mode (`enrich` by default or `baseline` with `--baseline`);
- scanned rows, AUDIO `PLAY_END` rows, positive-duration rows, included rows, grouped rows, distinct dates, and `endDate`;
- excluded duration counts by category (zero, negative, non-integer, non-numeric, non-finite, blank) and negative duration milliseconds;
- excluded local-time counts by reason and milliseconds;
- included duration anomalies: over 24 hours, over 7 days, and play duration greater than positive-integer media duration with excess milliseconds;
- unique / ambiguous / unmatched match outcomes by events and milliseconds, unmatched reasons, and unknown-artist/unknown-genre attribution totals;
- included-row artist provenance (exact library, artist-consistent, Daily Tracks UTC-date+title, unresolved residual) for all time and the trailing 30-day window.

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
