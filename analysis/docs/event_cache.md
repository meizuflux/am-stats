# Persistent Event Cache for ML Loads

`analysis/amstats/storage/event_cache.py` adds a versioned, atomic, private cache in front of
`events.load_events` for repeated `ml_data` loads. It stores only the exact,
unfiltered `events.Event` table returned by the validated event loader, before
session reconstruction, eligibility filtering, splitting, or any fitted ML
state or outcome-derived labels.

## Format and safety

- Safe stdlib serialization: gzip-compressed JSON (no pickle, no executable
  formats, no new dependencies).
- Envelope validation: `schemaVersion`, exact Event column/field order,
  `eventCount`, source content fingerprint, and relevant extraction-code +
  schema fingerprint. Any mismatch, corrupt/truncated gzip, invalid row types,
  or symlink cache path is treated as a miss.
- Source fingerprint hashes the actual content (size + SHA-256) of the Play
  Activity CSV, Library Tracks zip, and Daily Tracks CSV if present. Atomic
  source replacement invalidates even when size/mtime are unchanged.
- Code fingerprint hashes the Event schema plus `amstats.ingestion.events`,
  `amstats.reports.dashboard`, `amstats.metrics.history`, `amstats.ingestion.library`,
  `amstats.ingestion.segments`, and `amstats.ingestion.music_metadata`.
- Atomic writes: unique temp file in the destination directory, mode `0600`,
  fsync, `os.replace`, parent cache directory mode `0700`, cleanup on failure.
- Default location: ignored `analysis/local/event-cache/events.json.gz`.
- Graceful fallback: missing/unreadable/unwritable cache or source read errors
  never hide source behavior; the loader falls back to `events.load_events`
  (or propagates its exact error).

## Controls

- Opt out: `use_cache=False` / `refresh_cache=False` args (or
  `event_cache.load_events(..., use_cache=False)`) or `AM_STATS_EVENT_CACHE=off`.
- Refresh: `refresh_cache=True` or `AM_STATS_EVENT_CACHE_REFRESH=1`.
- Override path: `cache_path=...` or `AM_STATS_EVENT_CACHE=/path/to/cache.gz`.
- Diagnostics: `event_cache.cache_info(root, cache_path=...)` returns only
  fingerprints/counts/validity (no event content).

## ML wiring

`ml_data.load` and `ml_data.load_with_source` now load source Events through
`event_cache.load_events`, then always reconstruct sessions, validate
conservation, and apply eligibility filtering afresh. Existing callers
(`amstats.discovery.discovery`, `amstats.discovery.ml_data`,
`amstats.metrics.weekly_profile`, `amstats.reports.eras`, and the
`experiments.ml_lifecycle`/`experiments.ml_benchmark` scripts) receive caching
automatically.

Exact wiring for any future Python ML path:

1. Import `ml_data` and call `ml_data.load(root)` or
   `ml_data.load_with_source(root)`; optionally pass `use_cache`,
   `refresh_cache`, or `cache_path`.
2. Do not cache `Listen` objects, filtered datasets, split indices, fitted
   models, or labels. Only `event_cache.load_events` may be used for the raw
   Event table.
3. Direct callers of `events.load_events` outside ML are intentionally not
   rewired; if one later needs the cache, replace that call with
   `event_cache.load_events(root)` and keep its own downstream transformations.
4. A future Swift/controller or recipe integration requires no code change
   here: invoke the existing Python ML entry point unchanged, optionally with
   the environment controls above. Keep the cache in an ignored/private output
   location rather than next to raw exports.

## Measured on real export (read-only source, worktree-private cache)

Source: `temp/` (read-only export root), cache:
`analysis/local/event-cache/events.json.gz` (ignored, mode `0600`,
8,200,485 bytes). Python 3.13.18 via `uv --project analysis`; no new deps.

| Run | Elapsed | Peak RSS | Notes |
|---|---:|---:|---|
| Direct `events.load_events` | 7,223.61 ms | 248.19 MB | 172,949 events |
| Direct `ml_data.load_with_source(use_cache=False)` | 7,444.73 ms | 289.16 MB | 75,104 eligible listens |
| Cold cached `ml_data.load_with_source(refresh_cache=True)` | 8,317.18 ms | 397.70 MB | includes hash + atomic write |
| Warm cached `ml_data.load_with_source` | 1,420.62–1,636.60 ms | ~373.5 MB | includes source content hash |
| Warm cached `event_cache.load_events` | 793.51 ms | 340.20 MB | cache materialization |

Exact parity verified on real export: all 172,949 Event records byte-for-field
equal (including types), 75,104 eligible `Listen` records equal, source
activity timestamps equal, diagnostics report equal. Synthetic tests cover
cold/warm parity, atomic source replacement with preserved size/mtime,
corrupt/missing cache fallbacks, wrong fingerprints/schema/payload, write
failure, opt-out/refresh/env controls, stale derived-filter isolation, absent
source error propagation, no fitted/split state, private permissions, and
bounded warm-load memory. No real ML split or user data is used in tests.
