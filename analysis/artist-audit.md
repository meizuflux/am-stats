# Independent Artist Metadata Audit

**Scope:** Local, read-only, offline audit of the Apple Music export under `temp/` explaining unattributed listening (`Unknown artist`) under `analysis/dashboard.py` conventions, evaluating candidate local metadata joins for recovery and precision, and recommending safe, provenance-tagged improvements without modifying the shared pipeline.

**Privacy:** No raw rows, song/album/artist titles, identifiers, or personal metadata are included in this document or in git. Full private ranked drilldowns and reproducible audit scripts live strictly under ignored `analysis/local/artist-audit/`. No online lookups or external data transmissions were performed.

---

## 1. Baseline Reproduction (`dashboard.py` Conventions)

Using `analysis/dashboard.py` and `analysis/library.py` unchanged (streaming `AUDIO` `PLAY_END` rows with finite positive integer `Play Duration Milliseconds`, local date from `Event Start Timestamp` + `UTC Offset In Seconds`, exact normalized `(Song Name, Album Name)` match against `Apple Music Library Tracks.json.zip`):

- **Rows scanned:** `357,425` total (`174,352` `AUDIO` `PLAY_END`, `38` non-`AUDIO` `PLAY_END`, `183,035` other events)
- **Duration filter:** `172,949` positive integer (`13,280,322,659 ms`), `1,391` zero, `12` negative (`-206,159 ms`); `0` blank, non-integer, non-numeric, or non-finite
- **Local-time filter:** `0` excluded (`100%` of positive rows have valid UTC timestamp and offset within ±14h)
- **Exact millisecond conservation:** `11,155,912,635` attributed + `2,124,410,024` unknown artist = **`13,280,322,659 ms`**
- **End date:** `2026-10-30`; 30-day window = `2026-10-01` through `2026-10-30` (inclusive)

| Window | Total Events | Total Time | Unknown Artist Events | Unknown Artist Time | Unknown Share |
| --- | ---: | ---: | ---: | ---: | ---: |
| **All Time** | 172,949 | 3,688h59m (`13,280,322,659 ms`) | 25,123 (14.53%) | 590h07m (`2,124,410,024 ms`) | **16.00%** |
| **Last 30 Days** (`2026-10-01..30`) | 9,336 | 128h26m (`462,345,284 ms`) | 1,734 (18.57%) | 17h51m (`64,239,310 ms`) | **13.89%** (~13.9%) |

This reproduces the previously reported **17h51m (13.9%)** unknown artist in the last 30 days exactly (`64,239,310 ms` = `17h 50m 39s` -> `17h51m`; `64,239,310 / 462,345,284` = `13.894%` -> `13.9%`). Unknown genre equals unknown artist identically because no uniquely matched Play Activity row hits a blank-artist or blank-genre library entry.

### Root-Cause Decomposition of Unknown Artist

| Category | All Time Events | All Time Time | Share of Unk | Share of Total | 30d Events | 30d Time | Share of 30d Unk |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `unmatched:not_in_library` | 21,075 | 353h02m (`1,270,914,117 ms`) | 59.82% | 9.57% | 1,579 | 14h13m (`51,198,420 ms`) | 79.70% |
| `unmatched:missing_title_or_album` | 3,177 | 222h46m (`801,931,968 ms`) | 37.75% | 6.04% | 109 | 3h07m (`11,198,811 ms`) | 17.43% |
| — `both_blank` (`AGGREGATE_NON_CATALOG_PLAY_TIME`) | 3,155 | 175h55m (`633,285,086 ms`) | 29.81% | 4.77% | 109 | 3h07m (`11,198,811 ms`) | 17.43% |
| — `song_present_album_blank` (`STREAM` + other) | 22 | 46h51m (`168,646,882 ms`) | 7.94% | 1.27% | 0 | 0h00m | 0.00% |
| `ambiguous` (library key collision) | 871 | 14h19m (`51,563,939 ms`) | 2.43% | 0.39% | 46 | 0h31m (`1,842,079 ms`) | 2.87% |
| — artist consistent (genre conflict only) | 177 | 3h29m (`12,558,885 ms`) | 0.59% | 0.09% | 13 | 0h14m (`821,426 ms`) | 1.28% |
| — artist conflicting | 694 | 10h50m (`39,005,054 ms`) | 1.84% | 0.29% | 33 | 0h17m (`1,020,653 ms`) | 1.59% |
| **Total Unknown** | **25,123** | **590h07m (`2,124,410,024 ms`)** | **100.00%** | **16.00%** | **1,734** | **17h51m (`64,239,310 ms`)** | **100.00%** |

Excluding `AGGREGATE_NON_CATALOG_PLAY_TIME` reduces baseline unknown artist from `16.00%` to `11.79%` all-time (`414.20h / 3,513.07h`) and from `13.89%` to `11.76%` in the last 30 days (`14.73h / 125.32h`). Excluding `STREAM` as well brings all-time baseline unknown to `10.61%` (`367.69h / 3,466.55h`).

---

## 2. Data Quality Audit: Library Conflicts, Duplicates, Anomalies, Coverage

### Library Snapshot (`Apple Music Library Tracks.json.zip`)
- `8,633` total tracks; `8,127` unique normalized `(Title, Album)` keys; `466` duplicate keys (`396` consistent, `45` same artist / different genre, `19` different artist / same genre, `6` different both, `1` artist missing vs known).
- Field gaps: `Album` missing on `31`, `Artist` missing on `21` (`20` also missing `Album Artist`; `1` has `Album Artist`), `Genre` missing on `38`, `Title` missing on `1`, `Track Duration` missing on `1`, `Apple Music Track Identifier` missing on `1,424`, `Purchased Track Identifier` missing on `1,463`.
- None of the blank-artist or blank-genre library tracks are uniquely hit by Play Activity. However, `150` unmatched events share a title with blank-artist library tracks.

### Structural Causes of `unmatched:not_in_library` (`21,075` events, `353.03h`)
| Structural Diagnosis | Events | Hours | Share of `not_in_library` |
| --- | ---: | ---: | ---: |
| Neither title nor album present in library snapshot | 9,675 | 147.46h | 41.77% |
| Album in library, song title absent | 5,608 | 95.80h | 27.14% |
| Song title in library, album name differs | 4,197 | 79.11h | 22.41% |
| Edition / `feat.` / `- Single` / `- EP` suffix diff only | 745 | 15.70h | 4.45% |
| Song title (suffix-stripped) in library, album differs | 850 | 14.96h | 4.24% |

Unknown `(song, album)` pairs are heavily concentrated:
- **All time** (`6,620` distinct pairs): top 10 = `251.10h` (`42.55%`, dominated by blank non-catalog aggregates and the 2021 `STREAM` outlier), top 100 = `341.11h` (`57.80%`), top 500 = `413.87h` (`70.13%`).
- **Last 30 days** (`682` distinct pairs): top 25 = `6.25h` (`35.00%`), top 100 = `10.92h` (`61.17%`), top 250 = `15.88h` (`89.00%`), top 500 = `17.65h` (`98.90%`).

### Duplicates, Boundary Shifts & Duration Anomalies
- **Exact duplicate rows:** `0`.
- **Duplicate `Event ID`s (positive `AUDIO` `PLAY_END`):** `5` keys with `6` extra rows (`1,783,405 ms`); all `5/5` share identical duration and UTC date.
- **Signature duplicates `(Event Start Timestamp, Song, Album, Duration)`:** `1` extra row (`75,417 ms`).
- **Start-date vs end-date crossing (local time):** `195` events total (`181,126,772 ms` unknown artist crosses midnight between start and end timestamps).
- **Over-24h duration anomaly:** `1` event — `2021-10-08`, `116,879,638 ms` (`32.47h`), `Item Type = STREAM`, `Container Type = RADIO`, song present, album blank (`unmatched:missing_title_or_album`).
- **Over-media-duration events:** `9,486` known (`29,456,892 ms` excess) and `803` unknown (`1,671,717 ms` excess) all-time; `721` known and `78` unknown in the last 30 days.

### Longitudinal Source Coverage & Structural Breaks
| Year | Events | Unknown Events | Total Hours | Unknown Hours | Unknown % | Missing Title/Album Hours |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 2017 | 1 | 1 (100.00%) | 0.00h | 0.00h | 100.00% | 0.00h |
| 2021 | 30 | 30 (100.00%) | 47.39h | 47.39h | 100.00% | 46.70h (`STREAM`: 46.45h) |
| 2023 | 3,650 | 1,360 (37.26%) | 100.39h | 29.60h | 29.48% | 3.13h (non-catalog: 3.12h) |
| 2024 | 12,622 | 2,448 (19.39%) | 374.24h | 53.21h | 14.22% | 2.30h (non-catalog: 2.26h) |
| 2025 | 70,318 | 9,345 (13.29%) | 1,664.29h | 252.71h | 15.18% | 105.85h (non-catalog: 105.84h) |
| 2026 | 86,328 | 11,939 (13.83%) | 1,502.67h | 207.21h | 13.79% | 64.78h (non-catalog: 64.69h) |

Two major logging regime shifts appear: (1) `STREAM` accounts for `46.45h` of `46.51h` in 2021 alone (including 2 events >1h); (2) `AGGREGATE_NON_CATALOG_PLAY_TIME` jumps from `3.12h` (2023) and `2.26h` (2024) to `105.84h` (2025) and `64.69h` (2026) (`96.9%` of all non-catalog hours).

---

## 3. Inspection of Other Exported Files (Local Schemas & Viability)

| Export File | Size / Rows | Date Coverage | Schema Findings for Artist Recovery | Verdict |
| --- | --- | --- | --- | --- |
| `Apple Music - Play History Daily Tracks.csv` | `102,024` rows | `2021-10-08`..`2026-10-25` (5-day lag vs Play Activity) | `101,946` rows have `Artist - Title` in `Track Description`; `11,315` unique `Track Identifier`s (`4,704` overlap Library AM ID, `4,678` overlap Purchased ID). | **Primary recovery source** (`99.88%`–`99.94%` validated) |
| `Apple Music - Track Play History.csv` | `21,299` rows | `2023-03-15`..`2026-10-26T04:55Z` | `21,207` rows have `Artist - Title` in `Track Name`. Bridges part of the 5-day Daily Tracks lag. | **Useful secondary source** (`99.95%` validated, title-only risk) |
| `Apple Music Library Activity.json.zip` | `8,367` txns (`42,915` track entries) | Historical library snapshots | Contains full track metadata (`Title`, `Album`, `Artist`, `Genre`, `Track Duration`, IDs) including `379` `(title, album)` pairs absent from current Library Tracks. | **Strong exact-match source** (`100.00%` validated) |
| `Apple Music - Recently Played Tracks.csv` | `200` rows | Recent tail | `17` `Album` rows with `Artist - Title` and `Artist - Album`. | **Tiny, clean** (`100.00%` validated, `0.24h` recovery) |
| `Apple Music Library Import Tracks.json.zip` | `1,284` rows | Import sessions | All metadata fields populated; `1,267` matched. Disagrees with Library `Artist` primarily on collab credit formatting (`175/281` `same_primary_diff_collab`, `99` different). | **Caution** (`94.94%` vs Library; do not override blindly) |
| `Apple Music - Container Details.csv` | `1,941` rows (`803` `ALBUM`) | Historical containers | `ALBUM` descriptions are `Artist - Album`; single-artist parsed map has `349` keys. | **Rejected for track-level artist** (`96.37%`; misattributes features) |
| `Identifier Information.json.zip` | `9,194` rows | Snapshot | Overlaps Library AM/Purchased IDs (`6,870`/`6,837`) and `674` Play Activity `Container ID`s, but `Title` is not reliably `Artist - ...`. | **Rejected** (`0.81%` precision on Container IDs) |
| `Apple Music Click Activity.csv` | `384,578` rows (`878 MB`) | `2024-10-13`..`2026-10-26` | `Artist Name` populated on only `9` rows (`0.00%`, copied from `Container Artist Name`); `Album Metadata Artists` = `0`; `Item Descriptions` = `0`; `Event ID` overlap with Play Activity `AUDIO` `PLAY_END` = **`0`**. | **Dead end** (`58.77%` precision on `(title, album)`) |
| `Favorites.csv` / `Top Content.csv` / `Library Albums` / `Library Artists` | `98` / `558` / `2,387` / `1,178` | Snapshot | `Favorites` has `91` `Artist - Song` rows (tiny); `Top Content` is plain text; `Library Albums`/`Artists` have only `11` catalog IDs each. | **Minimal / no general recovery value** |
| `Play Activity.csv` inline artist columns | `172,949` rows | Full range | `Container Artist Name` populated on `9` rows total (`1` unknown); `Matched Content` = `0`. | **Not usable** |

---

## 4. Candidate Join Validation, Collisions & Recovery Quantification

Every candidate rule was validated against the `147,826` **known** unique-match Play Activity events (measuring exact agreement vs disagreement with current Library `Artist`) and tested for recovery on unknown events (both standalone and in waterfalls).

| Candidate Rule | Map Unique Keys | Collision Keys | Known Agree | Known Disagree | Precision | All-Time Recovery (Standalone) | 30d Recovery (Standalone) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `lib_ambig_artist_consistent` (genre conflict only) | n/a | n/a | n/a | n/a | structural 100% | 177 ev / `3.49h` | 13 ev / `0.23h` |
| `lib_ambig_dur_tiebreak_1s` (within ±1s of `Media Duration`) | n/a | n/a | xcheck: 329 | xcheck: 0 | 100.00% vs Daily Tracks | 538 ev / `8.33h` (361 incr.) | 38 ev / `0.44h` (25 incr.) |
| `lib_ta_loose_punct` (smart quotes/dashes/zero-width) | 8,103 | 24 | 147,826 | 0 | 100.00% | 177 ev / `3.49h` | 13 ev / `0.23h` |
| `lib_ta_edition_strip` (strip `- Single`/`- EP`/`(Deluxe)`/`(feat.)`) | 8,032 | 27 | 147,611 | 0 | 100.00% | 922 ev / `19.19h` | 51 ev / `0.57h` |
| `la_ta_exact` (Library Activity exact title+album) | 1,404 | 2 | 773 | 0 | 100.00% | 242 ev / `4.42h` (all in `ambiguous`) | 3 ev / `0.03h` |
| `import_ta_exact` (Import Tracks exact title+album) | 836 | 0 | 5,272 | 281 | 94.94% | 14 ev / `0.31h` | 0 ev / `0.00h` |
| `daily_utc_date_title_dur` (Daily Tracks UTC date + title + exact ms) | — | — | 34,738 | 40 | 99.88% | 4,197 ev / `195.90h` | 173 ev / `6.49h` |
| `daily_utc_date_title` (Daily Tracks UTC date + title) | 101,103 | 156 | 142,334 | 160 | 99.89% | 18,461 ev / `304.72h` | 1,210 ev / `9.37h` |
| `daily_local_date_title` (Daily Tracks local date + title) | 101,103 | 156 | 112,766 | 169 | 99.85% | 12,875 ev / `221.28h` | 816 ev / `7.08h` |
| `daily_utc_date_hour_dur` (UTC date + hour + exact ms) | 52,189 | 10 | 30,405 | 52 | 99.83% | 4,392 ev / `207.68h` | 177 ev / `6.92h` |
| `daily_utc_date_dur_exact` (UTC date + exact ms) | 59,683 | 35 | 34,715 | 64 | 99.82% | 4,768 ev / `227.59h` | 185 ev / `7.28h` |
| `daily_title_only` (Daily Tracks unique title) | 9,353 | 444 | 132,433 | 80 | 99.94% | 17,720 ev / `296.89h` | 1,293 ev / `11.45h` |
| `tph_title_only` (Track Play History unique title) | 9,632 | 464 | 131,759 | 61 | 99.95% | 18,123 ev / `297.67h` | 1,369 ev / `11.69h` |
| `rpt_parsed_ta` (Recently Played parsed title+album) | 17 | 0 | 56 | 0 | 100.00% | 11 ev / `0.24h` | 0 ev / `0.00h` |
| `cd_album_parsed` (Container Details single-artist album) | 349 | 1 | 51,354 | 1,932 | 96.37% | 4,472 ev / `81.21h` | 471 ev / `5.35h` |
| `lib_album_noncomp` (Library single-artist non-comp album) | 2,188 | 13 | 132,029 | 10,559 | 92.59% | 7,858 ev / `141.11h` | 538 ev / `7.07h` |
| `lib_title_only` (Library unique title) | 7,038 | 308 | 135,593 | 0 | 100.00% | 4,361 ev / `87.02h` | 246 ev / `3.48h` |
| `ca_ta` / `ca_album` (Click Activity) | 9 / 5 | 0 | 181 / 1,658 | 127 / 127 | 58.77% / 92.89% | 1 ev (`0.00h`) / 74 ev (`2.30h`) | 0 ev / 1 ev (`0.00h`) |
| `id_info_container_id` (Identifier Info via `Container ID`) | 553 | 0 | 5 | 615 | 0.81% | 168 ev / `1.92h` | — |

### Why Disagreements Happen
- `daily_utc_date_title` (`160` disagreements): `143` completely different artists (true same-title collisions across different songs played the same UTC day), `12` overlapping collab credits, `3` substring, `2` same primary / diff collab.
- `daily_utc_date_hour_dur` / `daily_utc_date_dur` on unknown rows: `100%` hit `ITUNES_STORE_CONTENT` (`0` hit `AGGREGATE_NON_CATALOG_PLAY_TIME`), and cross-checking against `daily_utc_date_title` yields **`3,865` agree / `1` disagree** (`date+hour+dur`) and **`4,177` agree / `1` disagree** (`date+dur`).
- `import_ta_exact` (`281` disagreements): `175` `same_primary_diff_collab`, `99` completely different, `7` substring.

### Waterfall Recovery & Residuals

1. **Strict High-Confidence Waterfall** (Tier 1 library artist-consistent / ±1s duration tie-break / loose punct + Library Activity exact + Import exact + Daily Tracks UTC/local `(date, title)` + Recently Played):
   - **All time:** recovers **`306.30h` (`51.91%` of `590.11h` unknown)**, leaving **`283.81h` (`7.69%` of total `3,688.98h`)** residual — of which `222.76h` lacks title/album (`175.91h` non-catalog + `46.85h` `STREAM`/other).
   - **Last 30 days:** recovers **`9.60h` (`53.80%` of `17.84h` unknown)**, leaving **`8.24h` (`6.42%` of total `128.43h`)** residual (`3.11h` non-catalog + `5.13h` catalog).
   - Adding `lib_ta_edition_strip` (`100.00%` validated) and `la_ta_exact` before tie-break yields **`310.50h` recovered all-time**, leaving **`279.62h` (`7.58%` of total)** residual (`55.72h` `ITUNES_STORE_CONTENT`, `175.91h` non-catalog, `46.44h` `STREAM`, `1.55h` other), and **`8.17h` (`6.36%` of total)** residual in the last 30 days (`5.06h` `ITUNES_STORE_CONTENT` + `3.11h` non-catalog).

2. **Full Waterfall** (adds `daily_utc_date_hour_dur`, `daily_utc_date_dur_exact`, `daily_title_only`, `tph_title_only`):
   - **All time:** recovers **`352.13h` (`59.67%` of `590.11h` unknown)**, leaving **`237.98h` (`6.45%` of total)** — almost entirely `AGGREGATE_NON_CATALOG_PLAY_TIME` (`175.91h`) and `STREAM` (`46.44h`), with only **`~15.6h` (`0.42%` of total)** cataloged audio still unresolved.
   - **Last 30 days:** recovers **`13.07h` (`73.22%` of `17.84h` unknown)**, leaving **`4.78h` (`3.72%` of total)** — `3.11h` non-catalog + **`~1.67h` (`1.30%` of total)** cataloged audio.

### The 5-Day Export Lag Drives Most of the 30-Day Catalog Residual
`Apple Music - Play History Daily Tracks.csv` ends on **`2026-10-25`**, while `Play Activity.csv` continues through **`2026-10-30`**:
- `2026-10-01..25`: `14.01h` unknown (`13.53%` of `103.57h`), `2.71h` non-catalog, Daily Tracks recovers `9.37h`; strict residual = `4.51h` (`1.80h` cataloged).
- `2026-10-26..30`: `3.83h` unknown (`15.41%` of `24.86h`), `0.40h` non-catalog, Daily Tracks recovers **`0.00h`** (date gap), `Track Play History.csv` recovers `1.74h`; strict residual = `3.66h` (**`3.26h` of the `5.06h` 30-day catalog residual is solely in this 5-day lag window**).

---

## 5. Actionable Recommendations (Do Not Modify Baseline Silently)

1. **Preserve Tier 0 baseline unchanged:** Keep `dashboard.py`'s exact normalized `(Song Name, Album Name)` library join as the conservative reference baseline and continue conserving full positive `AUDIO` `PLAY_END` milliseconds (`13,280,322,659 ms`), separating `AGGREGATE_NON_CATALOG_PLAY_TIME` and `STREAM` (>24h outlier) into explicit display strata rather than blending them into "Unknown artist" alongside missing catalog matches.
2. **Add an explicit provenance column/tier rather than overwriting `artist` silently:**
   - **Tier 1 (library-only, 0% observed error):**
     - Attribute **artist only** (leaving `genre: null`) on `ambiguous` rows where all library candidates share the exact same non-empty `Artist` (`177` ev / `3.49h` all-time, `13` ev / `0.23h` 30d).
     - Apply `Apple Music Library Activity.json.zip` exact normalized `(Title, Album)` match before heuristic fallbacks (recovers full metadata + genre on `242` ev / `4.42h` with `100.00%` precision).
     - Tie-break remaining `ambiguous` library keys with `Media Duration In Milliseconds` within ±1000 ms of `Track Duration` when unique (`361` incremental ev / `4.85h`; `329` agree / `0` disagree vs Daily Tracks).
     - Consider conservative edition/punctuation normalization (`lib_ta_loose_punct`, `lib_ta_edition_strip`) behind a provenance flag (`100.00%` precision on `147,611` known events).
   - **Tier 2 (corroborated Apple Music history, ≥99.8% validated):**
     - Parse unambiguous single `" - "` rows from `Play History Daily Tracks.csv` using `(UTC date, normalized title)` — ideally requiring duration agreement when multiple tracks share a title on the same day or flagging any title collision (`18,461` ev / `304.72h` all-time, `1,210` ev / `9.37h` 30d).
     - Optionally use `(UTC date, UTC hour, exact duration ms)` only for `ITUNES_STORE_CONTENT` events lacking a title match (`99.97%` agreement with Daily Tracks title join).
   - **Tier 3 (lag-bridge / title-only, explicit lower-provenance tag):**
     - Use `Track Play History.csv` and `Daily Tracks` unique-title maps only as an opt-in lag bridge (primarily covering the `2026-10-26..30` window where Daily Tracks stops) and keep them visually/analytically separable from Tier 0–2.
   - **Do NOT adopt:** `Click Activity.csv` artist joins, `Identifier Information.json.zip` via `Container ID`, `Container Details.csv` album-level artist, `lib_album_noncomp` album-only fallback, or unflagged `Import Tracks` artist overrides.
3. **Separate non-catalog & anomalous `STREAM` strata in UI and downstream inference:** Clearly label `AGGREGATE_NON_CATALOG_PLAY_TIME` (`175.91h` all-time, `3.11h` 30d; jumped sharply in 2025–2026) and the 2021 `STREAM` outlier (`32.47h` single event) so they do not distort unknown-artist rates or diurnal genre analyses.
4. **Keep `Event Start Timestamp` vs `Event End Timestamp` documented:** `195` events cross local midnight (`181.1M ms` unknown artist); lock one timestamp convention across Python and Swift before downstream statistical inference.
5. **Re-run the local audit on future exports:** Because `Library Tracks` is an unversioned snapshot and `Daily Tracks` lags `Play Activity` by ~5 days, re-running `analysis/local/artist-audit/audit_stage*.py` verifies whether future exports close the lag and tracks regression/drift.

---

## 6. Limitations

- **Single unversioned library snapshot:** Tracks deleted from the library or re-tagged after playback appear unmatched or conflicting relative to historical Play Activity rows.
- **No ground-truth labels for unmatched rows:** Validation precision (`99.8%`–`100.0%`) is measured on the `147,826` *known* library-matched events; out-of-library tracks (especially remixes, live versions, radio cuts, and international/collab credits) may exhibit slightly higher collision rates.
- **Unverified Apple Music enum semantics:** Field interpretations (e.g., `AGGREGATE_NON_CATALOG_PLAY_TIME`, `STREAM`, `Container ID` namespaces, `Play History Daily Tracks` UTC date assignment) are inferred empirically from this single export rather than an official schema dictionary.
- **5-day Daily Tracks export lag & missing artist/genre symmetry:** Even with Daily Tracks recovery, genre is absent from Daily Tracks/Track Play History descriptions; artist recovery does not recover genre.
- **No external metadata lookups:** This audit strictly uses local export files only (`temp/`), so genuinely absent catalog items and blank non-catalog aggregates remain unresolved locally.
- **Audit reproducibility location:** Scripts and private ranked drilldowns are stored under gitignored `analysis/local/artist-audit/` (`audit_stage1_baseline_and_schemas.py`, `audit_stage2_joins.py`, `audit_stage3_click_activity.py`, `audit_stage4_deep_checks.py`, `audit_stage5_extra_joins.py`, `private_drilldown.md`, `private_unresolved_*.json`).

---

*Signed: Gemini Helium (independent offline data audit)*
