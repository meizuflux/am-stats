# Conservative Local Recovery for Non-Catalog Aggregate Segments

`analysis/amstats/reports/local_recovery.py` implements a reusable, offline, read-only resolver and CLI for positive-integer `AUDIO` `PLAY_END` `AGGREGATE_NON_CATALOG_PLAY_TIME` segments. It is intentionally separate from `amstats.reports.dashboard`, `amstats.identity.enrichment`, and the inference pipeline: it does not mutate baseline outputs, does not make network requests, and keeps private outputs under ignored `analysis/local/`.

No personal names, titles, identifiers, or raw rows are committed or printed to stdout.

---

## 1. Method

### Target and core join
- Target rows: `Event Type == PLAY_END`, `Media Type == AUDIO`, positive integer `Play Duration Milliseconds`, and `Item Type == AGGREGATE_NON_CATALOG_PLAY_TIME` (blank Song/Album in this export). All exposure summaries are weighted by `Play Duration Milliseconds`.
- Core candidate join: exact positive integer equality of `Media Duration In Milliseconds` to `Track Duration` across **all** tracks in the current Library Tracks snapshot. No fuzzy duration tolerance, title/album rule, or membership rule is applied.
- Buckets preserve the exact outcome:
  - `unique_no_catalog_id`
  - `unique_catalog_id`
  - `duration_collision`
  - `no_duration_match`
  - `invalid_media_duration`

### Evidence and deterministic tiers
Each unique candidate records reason codes and checks, with no invented probabilities or numeric confidence scores:
- **Library/iCloud addition timing:** event start is compared with `Date Added To Library` and `Date Added To iCloud Music Library`. Addition after the event is contradictory; equal/differing addition dates are recorded separately.
- **Last-played corroboration:** `Last Played Date` corroborates only when it falls inside the event's half-open play interval `[start, start + play duration]`. A later last play is explicitly marked `last_played_after_event_not_used` and never promoted as evidence for an earlier event; a last play before the event is contradictory; missing last-played timestamps stay missing.
- **Supporting context only:** `Track Play Count`, historical Library Activity references, playlist item references, and `Playlist Only Track` are recorded as context. They never override ambiguity, missing timestamps, or timing contradictions and never imply membership or intent.
- **Catalog-ID proxy:** absence of both `Apple Music Track Identifier` and `Purchased Track Identifier` is recorded as `no_catalog_identifier_proxy`; presence is recorded as `catalog_identifier_present`. Absence is a proxy, not proof of upload or unreleased status.

Transparent tiers:
- `high_confidence_corroborated`: unique exact duration match without catalog identifier, valid event timestamp, both library/iCloud additions at or before the event, no contradiction, and last-played corroboration inside the event window. Not automatically assigned by the baseline.
- `candidate_uncorroborated`: unique match lacking promotion, including catalog-ID candidates, missing timestamps, later last-played dates, and missing last-played dates.
- `candidate_contradicted`: unique match with timing contradiction (added after event or last played before event).
- `ambiguous_collision`: multiple tracks share the exact duration; all candidates retained, none selected.
- `no_match` / `no_match_invalid_media_duration`: no duration match or missing/invalid media duration.

### Observed vs. inferred and private outputs
The private row-keyed overlay (`analysis/local/local-recovery/overlay.json`, written atomically) separates:
- `observed`: event CSV facts only (`startMs`, `endMs`, `playDurationMs`, `mediaDurationMs`, item/end/timestamp status, observed Song/Album cells).
- `inferred`: match bucket, confidence tier, reasons, candidate count, candidate metadata and provenance, per-candidate checks, and all collision candidates for ambiguity.

The CLI also writes private aggregate `coverage.json` / `coverage.md` and private `ranked-tracks.md` under `analysis/local/local-recovery/`. The ranked review is keyed by opaque library track keys and contains private candidate metadata for local review; stdout remains aggregate-only.

### Reusable interface
`amstats.reports.local_recovery` exposes:
- `build_library_index(tracks, playlists, library_activity) -> LibraryIndex`
- `select_target_rows(activity_dir) -> (list[TargetRow], stats)`
- `load_inputs(root) -> InputBundle`
- `resolve_row(row, index) -> observed/inferred overlay entry`
- `build_recovery(bundle) -> (overlay, coverage_report, ranked_tracks)`
- `tolerance_sensitivity`, `shift_controls`, `quantization_audit`
- CLI: `env PYTHONPATH=analysis uv run --project analysis python -m amstats.reports.local_recovery --input temp --output-dir analysis/local/local-recovery`

---

## 2. Real Offline Run (`temp/`)

Executed offline with `env PYTHONPATH=analysis uv run --project analysis python -m amstats.reports.local_recovery`:

| Reconciliation | Expected | Actual | Delta |
| --- | ---: | ---: | ---: |
| Target segments | 3,155 | 3,155 | 0 |
| Target play ms | 633,285,086 | 633,285,086 | 0 |
| Export positive `AUDIO` `PLAY_END` segments | 172,949 | 172,949 | 0 |
| Export positive `AUDIO` `PLAY_END` ms | 13,280,322,659 | 13,280,322,659 | 0 |
| `unique_no_catalog_id` events | 2,073 | 2,073 | 0 |
| `unique_catalog_id` events | 12 | 12 | 0 |
| `duration_collision` events | 411 | 411 | 0 |
| `no_duration_match` events | 659 | 659 | 0 |

- Target segments are 175.91 h; bucket events and milliseconds conserve the target exactly (events delta 0, ms delta 0).
- Library snapshot: 8,633 tracks (8,632 positive-duration, 1 missing duration), 7,497 distinct durations, 943 colliding durations.
- Target rows have 0 missing event timestamps, 0 missing media durations, and 0 populated observed Song/Album cells.

### Coverage: candidate vs. high confidence

| Coverage block | Events | Play ms | Share of target ms |
| --- | ---: | ---: | ---: |
| Unique exact-duration candidates (all) | 2,085 | 216,253,363 | 34.15% |
| — unique without catalog identifier | 2,073 | 214,642,234 | 33.89% |
| — unique with catalog identifier | 12 | 1,611,129 | 0.25% |
| High-confidence corroborated | 44 | 10,166,608 | 1.61% |
| Candidate-only total (unique minus high-confidence) | 2,041 | 206,086,755 | 32.54% |
| — candidate uncorroborated | 1,854 | 196,200,492 | 30.98% |
| — candidate contradicted | 187 | 9,886,263 | 1.56% |
| Ambiguous duration collision | 411 | 51,713,756 | 8.17% |
| No exact duration match | 659 | 365,317,967 | 57.69% |
| Invalid/missing media duration | 0 | 0 | 0.00% |

Only 44 events (2.82 h) reach high-confidence corroboration; the 2,041 other unique duration matches remain candidate-only and are not automatically assigned. Collision and no-match segments remain unresolved.

### Artist/genre provenance and context
- Unique candidates: artist present 2,049 / missing 36 events; genre present 2,005 / missing 80 events, sourced only from the current Library Tracks snapshot; missing values stay null and no genre is inferred.
- High-confidence subset: artist present 42 events (9,802,619 ms), genre present 42 events (9,854,750 ms).
- Addition timing among unique candidates: library/iCloud added before event 2,076 each; added after event 9 each. Library vs iCloud addition dates differ for 2,073 unique candidates and are equal for 12.
- Last Played Date: after event 1,831 events (not used to corroborate earlier events); inside event window 44; before event 178; missing 32.
- Supporting context: positive Track Play Count 2,053 events / zero 32; historical Library Activity references present 2,085; playlist reference present 1,800 / absent 285; Playlist Only Track false 2,073, true 10, missing 2.
- Collision sizes: 2 tracks sharing a duration 331 events; 3 tracks 76 events; 4 tracks 4 events.
- Ranked review contains 310 distinct candidate tracks (private file).

### False-match controls
- Tolerance sensitivity shows why exact matching is required: tolerance 0 gives 2,085 unique / 411 collision / 659 miss; ±1 ms drops to 1,874 unique / 645 collision; ±10 ms to 1,368 unique / 1,220 collision; ±100 ms to 115 unique; ±1,000 ms to 68 unique.
- Deterministic media-duration shifts produce only 8–144 unique events per shift (vs. 2,085 exact), and many misses, showing exact unique coverage is not a generic background artifact.
- Quantization: library durations are integer milliseconds (237 / 8,632 multiples of 1,000 ms; 1,728 multiples of 10 ms); target media durations are 27 / 3,155 multiples of 1,000 ms and 416 multiples of 10 ms, spanning 450–11,360,748 ms. No rounding or tolerance is used.

---

## 3. Tests

`uv run --project analysis python analysis/tests/test_local_recovery.py` passes 15 synthetic-fixture tests covering:
- library index construction, opaque track keys, target row selection and source row ordinals;
- observed/inferred overlay separation and frozen row keys;
- exact unique high-confidence corroboration, catalog-ID candidate-only handling;
- later last-played non-leakage, missing timestamps, addition timing contradictions, differing library/iCloud dates;
- collision preservation even when a candidate is corroborated, no-match and invalid-media buckets;
- supporting context (playlist/history/play-count) never overriding timing or ambiguity;
- duration conservation, bucket/tier reconciliation, artist/genre provenance;
- tolerance sensitivity, shifted-duration controls, and quantization audit;
- atomic writes without leftover temp files, aggregate-only stdout, safe failure on bad input.

---

## 4. Limitations

- The core join is duration-only; repeated durations across different tracks are common (943 colliding duration values), and exact unique duration matches remain candidates unless corroborated.
- The library snapshot is current rather than historical; addition/last-played/play-count/playlist state may reflect later edits, deletion, or sync lag. Library Activity provides historical references but is not a full dated event log.
- `Date Added To iCloud Music Library` and `Date Added To Library` differ on nearly all non-catalog candidates; these timestamps are availability proxies, not proof of playback at event time.
- `Last Played Date` is a single final snapshot timestamp; only matches inside the event play window are treated as corroboration, leaving most unique candidates uncorroborated.
- Absence of `Apple Music Track Identifier`/`Purchased Track Identifier` is only a proxy for unreleased/iCloud edits, not proof of upload, and catalog-ID matches are kept candidate-only.
- Playlist references and historical counts are context only; no membership, ownership, or intent assumptions are made, and no external metadata lookups are performed.
- Single-user observational data; no probabilities or causal claims are emitted.

*Signed: DeepSeek Flash High (OpenCode Go, offline local recovery)*
