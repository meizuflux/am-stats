# Independent Forensic Audit: `AGGREGATE_NON_CATALOG_PLAY_TIME`

**Scope:** Local, read-only, offline forensic audit of positive integer `AUDIO` `PLAY_END` rows with `Item Type == AGGREGATE_NON_CATALOG_PLAY_TIME` in `Apple Music Play Activity.csv`, comparing `Media Duration In Milliseconds` against `Track Duration` across ALL `Apple Music Library Tracks.json.zip` entries (`8,633` tracks; `8,632` positive; `7,497` unique durations), weighted by `Play Duration Milliseconds`.

**Privacy:** Zero personal names, song/album/artist titles, raw device IDs, IPs, or raw rows appear in stdout, logs, Git, or this document. Private drilldowns live solely under ignored `analysis/local/noncatalog-audit/` (`summary.json`, `private_drilldown.json`, `private_drilldown.md`). No external lookups were performed; dashboard and inference pipelines were left untouched.

---

## 1. Exact Reproduction & Headline Split

- **Target population:** `3,155` positive integer rows / **`633,285,086 ms` (`175.9125h`)** (`3` zero-duration rows excluded; `0` rows have non-empty `Song Name` or `Album Name`; `0` duplicate event signatures).
- **Exact (`0 ms`) match vs ALL Library Tracks:**
  - **Exact match:** `2,496` rows (`79.11%`) / `267,967,119 ms` (**`74.4353h`, `42.31%`**)
    - Single track: `2,085` rows (`60.0704h`); multi-track collision: `411` rows (`14.3649h`).
    - **`Apple Music Track Identifier` proxy** (*absence is a proxy only, not proof of upload*): `no_am_id_proxy` `2,383` rows (`71.5064h`, `96.07%` of exact ms), `mixed_am_id` `95` rows (`2.3234h`), `has_am_id` `18` rows (`0.6055h`).
    - Matched track `Audio File Extension`: `m4a` `1,291` rows (`36.5003h`, `49.04%`), `mp3` `1,082` rows (`32.6771h`, `43.90%`), `mixed` `123` rows (`5.2580h`, `7.06%`).
    - Negative control validation at `0 ms` (5 prime-shifted offsets `±7333, ±13777, +29123 ms`): observed `79.11%` events (`42.31%` ms) vs control mean **`3.32%` events (`1.55%` ms)** — **`+75.79 pp` event lift (`+40.76 pp` ms lift)**. The `2,496` exact matches are overwhelmingly real.
  - **No exact match:** **`659` rows (`20.89%`) / `365,317,967 ms` (`101.4772h`, `57.69%`)** — exact reproduction of `659 rows ~101.477h`.

---

## 2. What Drives the `659` No-Exact Rows (`101.477h`)?

### Evidence (Directly Observed)
1. **Heavily right-skewed `Media Duration` far beyond single songs:**
   - **No-exact (`659` rows):** min `450 ms`, p25 `231s`, **median `451s` (`7.5 min`)**, p75 `902s` (`15.0 min`), p90 `2,201s` (`36.7 min`), p95 `3,387s` (`56.4 min`), p99 `5,556s` (`92.6 min`), **max `11,361s` (`3.16h`)**.
   - **Exact-match (`2,496` rows, contrast):** median `224s` (`3.7 min`), p90 `309s` (`5.2 min`), p99 `421s` (`7.0 min`), **max `505s` (`8.4 min`)**.
   - **`81.5%` of no-exact hours (`82.75h`, `249` rows)** come from `Media Duration >= 10 minutes`: `10m-30m` `163` rows (`28.43h`), `30m-1h` `60` rows (`28.48h`), `1h-2h` `24` rows (`24.15h`), `2h-24h` `2` rows (`1.69h`).
   - Among the top 100 heaviest unmatched `Media Duration` values (`63.98h` = `63.05%` of no-exact ms), **`97 / 100` are `>= 10 minutes`** and **`26 / 100` are `>= 1 hour`**.
2. **Non-repeating, mostly singleton durations:**
   - `606` distinct `Media Duration` values across `659` rows.
   - `587` rows (**`97.63h`, `96.21%` of no-exact ms**) occur **exactly once**. Only `72` rows (`3.85h`) repeat (`2-4`: `2.30h`, `5-9`: `0.47h`, `10-24`: `1.08h`).
3. **NOT a monotonic running total across consecutive rows:**
   - Global chronological sequence (`658` consecutive pairs): `increasing=320`, `equal=18`, `decreasing=320`, **`exactRunningSum=0`**, `nearRunningSum1s=6`.
   - Grouped by `(device_bucket, local_date)` (`290` groups, `369` pairs): `increasing=183`, `equal=5`, `decreasing=181`, **`exactRunningSum=0`**, `nearRunningSum1s=3`.
   - **`Media Duration == Play Duration`** on **`317 / 659` rows (`48.1%`, `42.01h`)** (`320` within `±1s`); `play < media` on `342` rows (`59.47h`); **`0` rows have `play > media`**.
4. **Synthetic / aggregated client timestamps and blank metadata:**
   - **`wallClock == Play Duration` within ±1s:** `659 / 659` (`100.00%`) of no-exact rows AND `2,496 / 2,496` (`100.00%`) of exact rows.
   - **`Start Position == 0`:** `659 / 659` (`100.00%`) of no-exact rows AND `2,496 / 2,496` (`100.00%`) of exact rows.
   - **`pos_delta > play_ms + 1s` & `end_pos > media_ms + 1s`:** `96` no-exact rows (`10.72h`) vs only `18` exact rows (`1.04h`).
   - **`UTC Offset In Seconds == 0`:** **`650 / 659` (`101.434h`, `99.96%`)**; **`Device Identifier` blank:** `629 / 659` (`100.179h`, `98.72%`); `End Reason = NOT_APPLICABLE` (`100%`); `Ownership Type` blank (`100%`); `Container Type = UNKNOWN` (`99.96%`); `Auto Play = AUTO_UNKNOWN` (`99.96%`); `Shuffle Play = SHUFFLE_UNKNOWN` (`99.96%`); `Offline = false` (`99.88%`).
5. **Timeline overlaps occur in BOTH strata (so overlap alone is not diagnostic of aggregation):**
   - No-exact: `481 / 659` (`75.57h`, `74.5%`) overlap other `AUDIO` `PLAY_END` intervals; `6` (`1.17h`) overlap sibling non-catalog rows; `178` (`25.90h`) do not overlap.
   - Exact-match: `2,382 / 2,496` (`70.43h`, `94.6%`) ALSO overlap other `AUDIO` `PLAY_END` intervals.
6. **Strong year and platform concentration (massive Windows enrichment):**
   - **By year (no-exact):** `2025`: `357` rows (`72.87h`, `71.81%`), `2026`: `271` rows (`27.28h`, `26.88%`), `2023`: `26` rows (`1.23h`), `2024`: `5` rows (`0.10h`). Contrast exact-match: `2026`: `37.41h` (`50.26%`), `2025`: `32.98h` (`44.30%`).
   - **By month peak (no-exact):** `2025-06` (`19.02h`), `2025-05` (`16.77h`), `2026-04` (`8.31h`), `2025-09` (`7.51h`), `2025-03` (`7.16h`), `2025-11` (`6.27h`).
   - **By device type (no-exact vs exact):**
     - `IPHONE` (`iOS`, app `3.1`): `395` rows (`67.04h`, `66.06%`) vs exact `2,369` (`69.29h`, `93.09%`).
     - **`WINDOWS`** (apps `1.5.4`/`1.5.2`/`1.6.5` + Chromium): **`244` rows (`32.73h`, `32.26%`)** vs exact only **`5` rows (`0.22h`, `0.30%`)** — a **>100× share enrichment on Windows**.
     - `MACINTOSH`: `19` rows (`1.58h`); `WATCH`: `1` row (`0.12h`).

### Hypotheses vs. Evidence
- **Supported hypothesis:** The majority of the `101.477h` in `no_exact` rows consists of **per-batch / per-session aggregated non-catalog rollups** (especially from `iOS 3.1` in mid-2025 and the `Windows` client in 2025–2026), where multiple non-catalog listens are collapsed into one row with `Play Duration <= Media Duration`, `Start Pos = 0`, `UTC Offset = 0`, and `Event Start = Event End - Play Duration`.
- **Supported minor hypothesis:** A small subset (`<10m`, especially `1m-5m` `158` rows / `5.98h` and repeated durations `72` rows / `3.85h`) likely includes individual unreleased/edited/deleted/re-encoded tracks that are no longer at the exact duration in the current library snapshot.
- **Refuted hypothesis (monotonic running total):** `exactRunningSum = 0` and symmetric `320` up / `320` down transitions rule out a monotonically accumulating counter across consecutive rows.
- **Refuted hypothesis (broad `±100 ms`–`±2000 ms` rounding recovery):** Negative controls prove near-matches at `≥50 ms` are indistinguishable from random birthday-paradox collisions.
- **Unproven (cannot distinguish from export alone):** Exact client-side flush trigger / window boundary rule, and whether any `no_am_id_proxy` track was uploaded vs matched vs ripped locally.

---

## 3. Tolerance Sweep, Encoding/Rounding & Alternative Joins (with Negative Controls)

Five deterministic non-aligned negative-control shifts (`+7333, -7333, +13777, -13777, +29123 ms`) were run against every reference duration set:

| Reference Set | Tol (ms) | Observed Ev (%) | Observed h (%) | Neg-Ctrl Mean Ev (%) | Neg-Ctrl Mean h (%) | Net Lift Ev (pp) | Net Lift h (pp) | Verdict |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| All non-cat vs ALL Library | `0` | 2,496 (79.11%) | 74.44h (42.31%) | 3.32% | 1.55% | **+75.79** | **+40.76** | **Strong real signal** |
| No-exact vs ALL Library | `1` | 23 (3.49%) | 0.70h (0.69%) | 2.12% | 0.51% | +1.37 | +0.18 | Tiny residual |
| No-exact vs ALL Library | `5` | 68 (10.32%) | 2.42h (2.39%) | 6.56% | 1.82% | +3.76 | +0.57 | Small residual (possible re-encode) |
| No-exact vs ALL Library | `10` | 92 (13.96%) | 3.49h (3.43%) | 11.08% | 3.00% | +2.88 | +0.43 | Small residual |
| No-exact vs ALL Library | `50` | 188 (28.53%) | 7.98h (7.86%) | 29.17% | 7.69% | -0.64 | +0.17 | Noise |
| No-exact vs ALL Library | `100` | 224 (33.99%) | 9.91h (9.77%) | 34.57% | 9.41% | -0.58 | +0.36 | Noise |
| No-exact vs ALL Library | `1000` | 369 (55.99%) | 18.89h (18.62%) | 56.24% | 17.73% | -0.25 | +0.89 | Pure birthday-paradox chance |
| No-exact vs ALL Library | `2000` | 401 (60.85%) | 21.45h (21.13%) | 61.46% | 20.46% | -0.61 | +0.67 | Pure chance |
| No-exact vs LA absent tracks | `0`–`1000` | 0 (0.00%) | 0.00h | 0.00% | 0.00% | 0.00 | 0.00 | No deleted-track durations in LA |
| No-exact vs Import Tracks (`1,284` str ms) | `0` | 0 (0.00%) | 0.00h | 0.09% | 0.03% | -0.09 | -0.03 | No exact matches |
| No-exact vs Import Tracks (`1,284` str ms) | `1000` | 195 (29.59%) | 7.81h (7.69%) | 29.23% | 7.84% | +0.36 | -0.15 | Pure chance |
| No-exact vs Catalog Play Activity | `0` | 28 (4.25%) | 0.66h (0.65%) | 1.52% | 0.41% | +2.73 | +0.24 | Tiny residual |
| No-exact vs Catalog Play Activity | `1000` | 384 (58.27%) | 20.31h (20.01%) | 59.42% | 19.68% | -1.15 | +0.33 | Pure chance |

**Rounding modulo check (`% 1000 == 0`):** `no_exact = 2.43%`, `exact = 0.44%`, `Library Tracks = 2.75%`. There is **no** mass second-level rounding artifact explaining the `659` no-exact rows.

---

## 4. Disjoint Strata & Recoverability (Exact Conservation)

All `3,155` rows / `633,285,086 ms` (`175.9125h`) partition cleanly (`conservationExact = true`):

| Disjoint Stratum | Events | Milliseconds | Hours | % of Non-Catalog ms | Recoverability |
| --- | ---: | ---: | ---: | ---: | --- |
| `exact_lib_single_no_am_id_proxy` | 2,073 | 214,642,234 | 59.6228h | 33.89% | Duration-only proxy (`~3.3%` baseline chance); **not** unique track proof |
| `no_exact_singleton_le_1h` | 257 | 199,845,178 | 55.5125h | 31.56% | **Unrecoverable** locally (likely aggregated rollups + unique deleted/edited files) |
| `no_exact_extreme_media_gt_1h` | 26 | 93,051,696 | 25.8477h | 14.69% | **Unrecoverable** aggregated sessions / long-form audio |
| `no_exact_near_lib_1000ms` | 369 | 68,010,664 | 18.8919h | 10.74% | **Do not recover** (`-0.25 pp` vs negative control = chance) |
| `exact_lib_multi_collision` | 411 | 51,713,756 | 14.3649h | 8.17% | **Ambiguous** (multiple library tracks share exact duration) |
| `no_exact_repeated_media_2to4` | 7 | 4,410,429 | 1.2251h | 0.70% | Weak local candidate only; unidentifiable without title |
| `exact_lib_single_has_am_id` | 12 | 1,611,129 | 0.4475h | 0.25% | Proxy mismatch / ambiguous catalog overlap |
| **Total** | **3,155** | **633,285,086** | **175.9125h** | **100.00%** | — |

---

## 5. Conservative Recommendations

1. **Keep `AGGREGATE_NON_CATALOG_PLAY_TIME` completely out of artist/genre attribution** (retain in total listening time as its own explicit `non_catalog_aggregate` stratum). Do **not** attribute any of the `659` rows via `±100 ms`–`±2000 ms` duration proximity, `Library Activity`, `Import Tracks`, or catalog durations — negative controls show `~0` net lift beyond `10 ms`.
2. **Exclude `UTC Offset == 0` / blank-device `AGGREGATE_NON_CATALOG_PLAY_TIME` rows from local-hour diurnal inference:** `99.96%` of `no_exact` hours carry `UTC Offset = 0` and synthesized `start = end - play_ms`, which would inject UTC-shifted noise into local time-of-day analyses.
3. **Never treat absence of `Apple Music Track Identifier` as proof of upload** or treat exact duration match alone as artist attribution without independent confirmation (even `0 ms` has a `3.32%` event-level false-positive rate against `7,497` library durations, and `411` rows hit multiple library tracks).
4. **Stratify sensitivity checks by platform/year:** Because `no_exact` jumped sharply in 2025–2026 and is >100× enriched on `Windows` (`32.26%` vs `0.30%` exact), report non-catalog trends separately from `iOS` and catalog playback.
5. **Preserve current `analysis/dashboard.py` baseline unchanged:** Treat `2,073` `exact_lib_single_no_am_id_proxy` rows (`59.62h`) purely as diagnostic evidence explaining *why* `AGGREGATE_NON_CATALOG_PLAY_TIME` exists, not as an automated attribution rule.

---

## 6. Reproducibility & Limitations

- **Run:** `uv run --project analysis python analysis/noncatalog_audit.py --input temp --out-dir analysis/local/noncatalog-audit`
- **Synthetic test:** `uv run --project analysis python analysis/test_noncatalog_audit.py`
- **Limitations:** `Apple Music Library Activity.json.zip` contains `1,462` tracks with integer `Track Duration` out of `42,915` track records (none absent from current library); earlier deleted tracks lacking duration cannot be checked. Duration matching is inherently non-identifying without titles, audio fingerprints, or official Apple Music client telemetry docs. Exact Windows vs iOS aggregation logic is inferred empirically, not from Apple documentation.

---

*Signed: Gemini Helium (independent forensic audit)*
