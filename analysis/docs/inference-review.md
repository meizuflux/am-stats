# Independent Design and Data-Feasibility Review: Time-of-Day Genre Shares

**Scope:** Pre-specification review for classical inference on local time-of-day
genre shares in one Apple Music export. This document is design and feasibility
only: no genre-share estimates, model fits, or outcome inspections were
performed. Evidence used is the committed methods/segment/artist audits and
aggregate-only checks of the local export (schema enums, mode flags, event
counts, calendar/weeks coverage, bins). No private names, IDs, or rows appear
here. Private outputs, if any later, belong under ignored `analysis/local/`.

---

## 1. Feasibility Findings That Must Constrain the Design

All figures below are aggregate counts over the `172,949` positive-duration
`AUDIO`/`PLAY_END` rows already reconciled by `amstats.ingestion.segments` and the
artist audit.

> **Status:** This frozen pre-specification is now implemented by
> `amstats.metrics.inference` and `amstats.metrics.diurnal`; paths below use the
> current package locations.

### 1.1 Mode flags are dominated by autoplay + shuffle, and strict manual is tiny

Raw `Auto Play` x `Shuffle Play` support among positive events:

| Raw combination | Events | Share |
| --- | ---: | ---: |
| `AUTO_ON` + `SHUFFLE_ON` | 124,579 | 72.0% |
| `AUTO_ON` + `SHUFFLE_OFF` | 19,290 | 11.2% |
| `AUTO_OFF` + `SHUFFLE_ON` | 16,919 | 9.8% |
| `AUTO_OFF` + `SHUFFLE_OFF` (strict manual) | 5,495 | 3.2% |
| `AUTO_ON_CONTENT_UNSUPPORTED` (shuffle off/on: 2,843 / 232) | 3,075 | 1.8% |
| `AUTO_UNKNOWN` + `SHUFFLE_UNKNOWN` | 3,169 | 1.8% |
| blank + blank | 422 | 0.2% |

Consequences:

- Pooling all plays is effectively analyzing Apple Music's autoplay/shuffle
  stream; mode must be an explicit stratum, never a covariate afterthought.
- Strict manual (`autoplay=False` and `shuffle=False`) has only **5,495 plays**,
  **196 local dates**, **73 local ISO weeks**, **27 months**, and begins in
  **2023-08**. Its four local 6-hour bins contain `[951, 549, 1700, 2295]`
  plays, and only 116 of 163 observed week-by-bin cells have at least 5 plays.
  A month-adjusted top-5-genre analysis in this stratum cannot meet normal
  cell-coverage gates and has essentially no 2023 or early-2024 training base.
  It is therefore pre-specified as **secondary descriptive**, not the primary
  confirmatory population.
- Two broader, still meaningful mode restrictions exist:
  - **Autoplay off** (`AUTO_OFF`, shuffle either way): **22,414 plays**,
    239 local dates, 80 weeks, 28 months, bins `[2770, 3467, 7469, 8708]`;
    only 6 plays in 2023, so its usable window starts 2024. This preserves
    user-queued listening (manual or user shuffle) while removing algorithmic
    autoplay insertion. **Selected as primary inferential mode.**
  - **Shuffle off** (`SHUFFLE_OFF`, autoplay either way): **27,628 plays**,
    753 local dates, 146 weeks, 38 months, bins `[5258, 2478, 8165, 11727]`;
    usable from 2023-03. It still contains autoplay (`19,290` plays), so it is
    a sensitivity stratum only.
- `AUTO_ON_CONTENT_UNSUPPORTED`, `AUTO_UNKNOWN`, `SHUFFLE_UNKNOWN`, and blank
  values have **unverified semantics**. They must not be coerced to `False`
  (which would silently enter "manual"); map them to unknown/`None` unless
  empirically validated and documented.

### 1.2 Event density is recent and structurally uneven

- Positive events span 2017-10 to 2026-10, but usable dense coverage is
  2023-03 onward. 2017 has 1 event; 2021 has 30 events including the single
  32.47-hour `STREAM` outlier; 2023 has 3,650 events and starts 2023-03.
- Per-year primary-mode counts: 2024 = 2,586; 2025 = 11,587; 2026 (Jan-Oct)
  = 8,137. The `AUTO_OFF` 2023 count is 6.
- Genre/artist joins are not missing at random: all-time unknown artist is
  16.00% of duration, with non-catalog `AGGREGATE_NON_CATALOG_PLAY_TIME`
  concentrated in 2025-2026 and recovering artist never restores genre.
- Duration-timing anomalies are material for end-hour/split weighting:
  2.47% global recorded-time overlap (crossfade-marked rows are 62,118 events),
  and the single >24 h event shifts the raw end-hour peak. Start-hour and
  split-hour methods already differ for 3,714 rows (2.15%).
- Device identity is incomplete: most events lack a usable `Device Identifier`
  and collapse into one unnamed group spanning multiple device types, so
  missing-device conflation must not be treated as one physical device.

---

## 2. Frozen Estimand and Confirming Scope

**Question:** Among catalog-known and unknown listening in a fixed mode, do
top-5 training genre **shares of total eligible play exposure** differ between
each fixed local six-hour bin and the remaining three bins, after adjusting for
calendar month, and do those differences replicate across chronological blocks
and under reconstruction, duration, missingness, and mode sensitivity checks?

**Estimand (associational only):** For primary mode `AUTO_OFF`, fold-specific
training top-5 genres `g`, local bin `b` in `{00-06, 06-12, 12-18, 18-24}`,
and calendar month `m`, estimate the month-stratified relative share
`RR(g,b;m) = share(g | b,m) / share(g | -b,m)`, where `-b` is the other three
bins in the same month and shares use **all eligible plays in the denominator**
(genre unresolved/unknown retained as an explicit non-top-5 category).
Absolute month-standardized share difference in percentage points is the
secondary effect size. No causal interpretation is permitted: clock time
covaries with sleep/work/commute, device, catalog drift, and client behavior.

**Primary mode:** `AUTO_OFF` (`autoplay=False`, shuffle either `True`/`False`).
**Never primary:** all-mode pooled, both-on pooled with manual, or strict
manual (underpowered).

---

## 3. Pre-Specified Definitions

### 3.1 Eligible event/play set

Start from the shared frozen `Event` table (`amstats.ingestion.events`) and
reconstructed `Play` objects (`amstats.metrics.sessions`). Apply, in order:

1. `Event` contract eligibility is already positive-duration `AUDIO`
   `PLAY_END` with valid UTC timestamp and offset within ±14 h. Do not
   re-read raw CSVs downstream.
2. Exclude the pre-specified structural anomaly strata from the primary
   eligible set: non-catalog aggregate rows (`AGGREGATE_NON_CATALOG_PLAY_TIME`),
   `STREAM`, and `TIMED_METADATA_PING`. These are not catalog plays and are
   concentrated by period; retain them in a separately reported total and in a
   sensitivity analysis. **Integration requirement:** `Event.context` (or an
   additive `item_type`-equivalent field) must deterministically encode this
   distinction; if it does not, the primary eligible set cannot be formed and
   inference is blocked.
3. Exclude plays with any segment duration `> 24 h` (one event) from primary;
   report their totals. Zero/negative durations are already excluded upstream.
4. Exclude plays with a missing/invalid local-time offset; report counts.
5. Only stitch-valid plays (see §6) where `play.mode` is defined consistently
   by all segments. Plays whose segments disagree on shuffle/autoplay or whose
   genre/artist metadata disagree are not silently assigned a mode or genre;
   count them as mixed/unknown and exclude from mode-specific cells.

### 3.2 Mode definitions from real field support

| Analysis label | Condition | Role |
| --- | --- | --- |
| `AUTO_OFF` | `autoplay is False` | Primary population |
| `MANUAL_STRICT` | `autoplay is False and shuffle is False` | Secondary descriptive; not confirmatory due power |
| `SHUFFLE_OFF` | `shuffle is False` | Sensitivity |
| `BOTH_ON` | `autoplay is True and shuffle is True` | Sensitivity (algorithmic stream; no preference claim) |
| `ALL_KNOWN_MODE` | both flags not `None` | Sensitivity |
| `UNKNOWN_MODE` | either flag is `None` | Descriptive missing-mode audit; excluded from mode cells |

Mapping rules for the upstream `events.py` loader must be locked and tested:
`AUTO_OFF -> False`; `AUTO_ON -> True`; `AUTO_UNKNOWN`, `AUTO_ON_CONTENT_UNSUPPORTED`,
and blank -> `None` unless a documented validation supports otherwise; similarly
`SHUFFLE_OFF -> False`, `SHUFFLE_ON -> True`, `SHUFFLE_UNKNOWN` and blank ->
`None`. If a play's segments disagree, set a mixed flag and exclude from all
mode cells (report count). Do not infer mode from playlists, repeat flags, or
Siri fields.

### 3.3 Time bins and local-time assignment

- Primary bin = local start time of the reconstructed `Play`, computed as
  `(start_ms_of_first_segment + offset_s_of_first_segment*1000)` mod 24 h,
  into fixed half-open bins `[00,06), [06,12), [12,18), [18,24)`.
- Recorded UTC offset of the segment is used; no timezone database or DST
  inference.
- Pre-specified boundary sensitivity:
  1. duration-weighted split across clock bins for every play's segment
     intervals (conserves duration; end boundary belongs to next bin);
  2. end-bin assignment (local end of play);
  3. shifted 6-hour boundaries `[03,09), [09,15), [15,21), [21,03)` to test
     bin-edge artifacts.
- Report bin counts by mode and month; `00-06` is dominated by `00-02` because
  `03-05` is sparse. Do not interpret `00-06` as uniform night behavior.

### 3.4 Exposure: reconstructed play count vs duration

- **Primary exposure unit:** reconstructed `Play` count. Each eligible play
  contributes 1; shares are counts of top-5 genre plays divided by all eligible
  plays in that bin/month (including unknown-genre plays).
- **Duration sensitivity:** weight each play by total `duration_ms` of its
  segments (recorded time conservation). Report both recorded-sum and
  interval-union/de-overlapped duration variants; the latter addresses the
  2.47% overlap/crossfade double counting. Also report a sensitivity excluding
  crossfade-marked plays or marking them separately, because crossfade flags
  vary by client era.
- **Completion sensitivity:** primary includes all reconstructed plays
  (including skips); secondary restricts to plays whose terminal segment
  `end_reason` is `NATURAL_END_OF_TRACK`, and another excluding `SCRUB_BEGIN`
  or pause-only fragments. Do not choose between count and duration after
  seeing results; report both consistently.
- Raw end events (before stitching) are a sensitivity population only, never
  silently substituted for reconstructed plays.

### 3.5 Top-5 training genres and missingness

- For each chronological fold, rank genres by eligible **training-window
  plays in the primary `AUTO_OFF` population** with genre non-null and not a
  blank/sentinel unknown label. Take at most five genres that each have at
  least 1% of known-genre training plays and at least 30 training plays; ties
  broken lexicographically on normalized genre label. Never rank on validation
  or test data, never re-rank per sensitivity stratum, and if fewer than five
  qualify use fewer (do not substitute).
- Freeze the fold's top-5 set and reuse it across all sensitivity strata so
  mode/duration comparisons are like-for-like. Report whether the top-5 set is
  stable across folds.
- **Missing genre/artist:** `None` (unmatched, missing title/album, ambiguous,
  or blank) is a missing category, never imputed from artist, playlist,
  album, or Daily Tracks artist-only recovery. Primary denominator includes
  missing-genre plays as non-top-5 exposure. Secondary analysis uses the
  known-genre-only denominator and is reported alongside the unknown share by
  bin/month. A missingness check models `P(genre missing | bin, month,
  mode)` with the same month-stratified estimator and week-block intervals.
  Report the unknown share per bin and a tipping-point statement: how
  concentrated unknown plays would have to be to erase an observed share gap.

### 3.6 Chronological cutoffs and folds

Use calendar months and local ISO weeks (Monday-Sunday), with a purge buffer
at each boundary. No random splits, no leave-one-out, no future information.

| Fold | Training window | Held-out window | Notes |
| --- | --- | --- | --- |
| Primary training | 2024-01-01..2024-12-31 | - | Top-5 and all choices frozen here only |
| Validation | 2024-01-01..2024-12-31 | 2025-01-01..2025-12-31 | Expanding origin, top-5 re-fit on train only |
| Test | 2024-01-01..2025-12-31 | 2026-01-01..2026-10-30 | Expanding origin, top-5 re-fit on past only |

- **Purge:** drop any play whose interval crosses a fold boundary or whose ISO
  week straddles a boundary (weeks containing Dec 30-Jan 5 around
  2024/25 and 2025/26) from both sides of that split. Session ID is not used to
  link across splits; assign sessions/plays wholly by start time after purge.
- 2023 and earlier are excluded from primary folds because primary-mode 2023
  has only 6 plays and 2017/2021 are structural outliers. For the
  `SHUFFLE_OFF` sensitivity only, allow a supplementary training extension
  back to 2023-03-01 and label it separately; it must not change primary
  top-5 or cutoffs.
- Do not select cutoffs, purge widths, top-5 count, or mode after inspecting
  genre outcomes.

### 3.7 Month adjustment and estimator (stdlib-feasible)

For fold `f`, month `m`, genre `g`, bin `b`, let `a =` eligible `g` plays in
`(b,m)`, `b_count =` non-`g` eligible plays in `(b,m)`, `c =` eligible `g`
plays in the other three bins in month `m`, `d =` other eligible plays there,
and `T = a+b_count+c+d`. The Mantel-Haenszel month-stratified risk ratio is

`RR_MH(g,b) = sum_m (a_m * d_m / T_m) / sum_m (c_m * b_count_m / T_m)`

with each month acting as a stratum; months with zero exposure in either
comparison are skipped and counted (report how many). This absorbs arbitrary
month-level level shifts (including client/volume regime changes) and handles
sparse month cells without logistic separation. Use two-sided 95% intervals
from the week-block bootstrap below, not sparse-cell asymptotic formulas.
Report `RR_MH`, the month-standardized absolute share difference in percentage
points (`sum_m w_m(p_{g,b,m} - p_{g,-b,m})` with `w_m` proportional to month
total eligible exposure, fixed to training-month weights when comparing folds
and block-local weights as a sensitivity), the number of contributing month
strata, and zero-cell counts.

Sensitivity estimator: quasi-binomial logistic regression with month fixed
effects and week-cluster robust variance (IRLS in stdlib) to check that results
are not an artifact of the MH weighting; do not replace the primary estimator
if the two disagree—report both.

### 3.8 Week-block inference and multiplicity

- **Inference unit:** local ISO week block (all plays in a week retained
  together across bins and genres; never session- or event-level SEs as
  primary).
- **Interval/test uncertainty:** circular moving-block bootstrap over the
  ordered weekly series, block length `L = 4` weeks primary (sensitivity
  `L = 1` i.i.d. week clusters and `L = 8`), `B = 2,000`, fixed seed
  `20240101`, resampling weeks with replacement while retaining each week's
  month label and recomputing the month-stratified estimator. Report the
  number of distinct weeks contributing to each fold (`AUTO_OFF` and
  `MANUAL_STRICT` counts are modest, so intervals may be wide; that is a
  finding, not a failure). Provide a deterministic seed and save nothing
  private outside `analysis/local/`.
- **Multiplicity:** primary family = 5 genres x 4 bin-vs-rest contrasts = 20
  two-sided tests per primary population/fold reporting. Adjust with
  Benjamini-Hochberg at FDR 0.05 for the pooled primary-window family (and
  report BY as a dependence-robust check). Omnibus 4-bin heterogeneity per
  genre is a separate 5-test family; sensitivity strata are reported with
  unadjusted/bootstrap CIs and labeled exploratory, or BH-adjusted within
  their own pre-declared family. Do not select a favorable family after the
  fact. Because the four "bin vs rest" contrasts share plays, do not treat
  them as independent evidence; report effect sizes and intervals, not only
  p-values.
- **Chronological replication rule (pre-specified):**
  - A contrast has a consistent direction if the sign of `RR_MH - 1` is the
    same in training, validation, and test estimates.
  - A **confirmatory** claim requires (i) consistent direction in all three
    blocks, (ii) pooled 2024-2026 month-adjusted 95% week-block CI excluding
    null, (iii) the held-out test block point estimate has the same sign and
    its 95% CI excludes null, and (iv) BH q <= 0.05 in the pooled family.
  - If (i)-(iv) do not all hold, report only as descriptive/exploratory with
    effect sizes and CIs. Never upgrade a result because a subset of folds
    looks stronger.

### 3.9 Pre-specified sensitivity grid

Fix this grid now; do not add outcome-driven variants as primary evidence.

| Dimension | Primary | Sensitivity |
| --- | --- | --- |
| Mode | `AUTO_OFF` | `SHUFFLE_OFF`, `MANUAL_STRICT`, `BOTH_ON`, `ALL_KNOWN_MODE`, `UNKNOWN_MODE` audit |
| Exposure | Reconstructed play count | Duration (recorded sum; interval-union; crossfade-excluded); raw end events |
| Stitch/session | Shared defaults `gap_minutes=30`, `stitch_seconds=30` | `gap_minutes` 15 and 60; `stitch_seconds` 0 and 120; no-stitch raw segments |
| Completion | All plays | Completed-only (`NATURAL_END_OF_TRACK` terminal); exclude pause/scrub-only |
| Time bin | Play local start, fixed 6 h | Split-duration; play local end; shifted 3 h boundaries |
| Month adjustment | Month strata (MH) | Quasi-binomial with month FE and week-cluster SE |
| Bootstrap block | `L=4` | `L=1`, `L=8`; UTC-week block definition |
| Missing genre | Unknown retained in denominator | Known-genre-only denominator; exclusion of non-catalog/STREAM vs inclusion |
| Anomalies | Exclude >24 h and structural strata | Include >24 h; include non-catalog/STREAM; crossfade-marked excluded |

---

## 4. Validity Gates (Write Before Fitting; Failure Means Stop or Downgrade)

1. **Interface gate:** shared `Event`/`Play` contract tests pass; sorted order,
   unique source ordinal, exact duration conservation, deterministic session
   IDs, no raw IDs/names in stdout/logs/tests; `events.load_events` and
   `sessions.reconstruct` work on synthetic edge fixtures without waiting for
   other modules. No real fits until joint validation signs off.
2. **Definition gate:** mode field mapping documented; `AUTO_ON_CONTENT_UNSUPPORTED`
   and unknown/blank flags not coerced to manual; `context` (or additive field)
   separates non-catalog/aggregate/STREAM strata; baseline vs enriched genre
   provenance fixed; top-5 ranking protocol frozen. If `context` cannot
   separate structural strata, block primary inference and report totals only.
3. **Outcome-blind power/cell gate:** in the estimation window for each
   top-5 genre x bin, require at least 30 eligible plays and non-zero
   observations in at least 80% of calendar months; held-out blocks require at
   least 20 distinct week blocks. Computed from exposure counts only before
   estimating effects. Current facts already show `MANUAL_STRICT` fails the
   coverage condition; `AUTO_OFF` must be checked at run time and, if it fails
   for any top-5 x bin cell, the entire confirmatory tier is downgraded to
   descriptive intervals rather than silently changing top-5 or bins.
4. **Missingness gate:** report genre-unknown share by mode, bin, and month.
   If a bin-vs-rest missingness contrast has a 95% week-block interval
   extending beyond ±5 percentage points, the known-only sensitivity is
   labeled unreliable and only unknown-inclusive shares are interpretable.
   If unknown > 20% in a primary bin/month, flag low precision.
5. **Temporal-leakage gate:** verify no top-5 label, threshold, cutoff, or
   month choice uses validation/test rows; boundary purges materialized;
   training-only top-5 sets match the recorded plan hash. Failure stops the
   run and resets the plan before any outcome review.
6. **Stability gate:** if top-5 training sets differ across folds, keep
   fold-specific sets and report overlap; do not average across incompatible
   sets to force a result. If any sensitivity changes the sign of a
   confirmatory contrast, demote it to descriptive.

---

## 5. Pitfalls Flagged Independently

1. **Mode is the dominant confounding axis.** 72% of plays are both
   autoplay+shuffle on; mode mix likely varies by hour and year. `AUTO_OFF` is
   the best feasible primary population, but it is still not pure manual
   intent (shuffle may be on) and is mostly 2024-2026. Do not call it
   "preference" or generalize to 2017-2023. `MANUAL_STRICT` is a separate,
   underpowered descriptive stratum.
2. **"Four bins vs rest" is not four independent groups.** Each contrast's
   "rest" contains the other three bins, so contrasts share plays and are
   negatively coupled through the composition constraint. Use the bootstrap
   and multiplicity control; report both RR and percentage-point shares.
3. **Month adjustment is necessary, not cosmetic.** Volume and client
   logging changed sharply (2024 to 2025/26), structural non-catalog rows jump
   in 2025-26, and 2023 is nearly empty for primary mode. Month strata absorb
   level drift but not within-month weekday/weekend or holiday schedules;
   week-block inference protects the error rate but does not remove
   calendar confounding. No causal claims about time of day.
4. **Local-time and bin-edge artifacts.** Start-hour is the frozen handoff
   convention, but 3,714 rows cross an hour and 195 cross local midnight;
   the one 32-hour event distorts raw end-hour totals. Fixed bins also hide
   the near-empty 03-05 hours inside 00-06. Always report start/split/end and
   shifted-boundary sensitivity; never present the raw end-hour peak as an
   effect.
5. **Duration overlap and crossfade era.** Recorded duration sums double
   count 2.47% overlap; crossfade flags are client-era dependent. Play-count
   shares can over-weight skips; duration shares can over-weight long tracks.
   Report count and duration side by side, with union/crossfade sensitivity;
   do not pick the more favorable denominator after inspecting results.
6. **Stitching hazards.** Do not stitch when `track`, `device`, or `context`
   is `None` or placeholder: unknown tracks could merge unrelated listens,
   and most events share a collapsed missing-device group. Repeated same-track
   plays after a short pause may merge into one play; pause/scrub segments must
   not inflate play counts. Stitch threshold sensitivity is mandatory; mixed
   mode/genre within a play must not be silently resolved.
7. **Snapshot metadata and missingness drift.** The library is one current
   snapshot; historical tracks may have been deleted or re-tagged. Artist
   recovery via Daily Tracks does not restore genre. Unknown/non-catalog is
   concentrated in later years and 2021 outlier rows, so complete-case
   analysis could manufacture genre time trends. Always report missing share
   by bin/month and run the inclusive-denominator analysis.
8. **Many sparse cells, few blocks.** `MANUAL_STRICT` has 5,495 plays over 73
   weeks and four bins; `AUTO_OFF` has 22,414 over 80 weeks. Week-block
   bootstrap resolution is limited (few dozen to ~150 week blocks), so avoid
   overinterpreting borderline CIs, avoid asymptotic normal p-values, and
   report month-strata count/skipped months. Multiple workflows/tests inflate
   false positives; BH/BY plus replication is required.
9. **Outcome fishing controls.** Lock this protocol (hash it), compute all
   feasibility cells from exposure only, never inspect genre names/shares
   before lock, never change top-5/cutoffs/mode after seeing outcomes, and
   report all pre-specified contrasts including nulls. This review used only
   schema and aggregate counts, not genre shares.
10. **Structural-break and label ambiguity.** Even within 2024-2026, client
    updates and the autoplay feature can change what genre mix is surfaced;
    genre tags are coarse/overlapping and unverified against an official CSV
    schema. Findings describe one listener's logged playback under observed
    client state, not population preference or an effect of clock time.

---

## 6. Integration Recommendations

1. **`amstats.ingestion.events`:** Keep the frozen field order. Document exactly:
   `row` = unique source ordinal; `start_ms` = UTC epoch ms from `Event Start
   Timestamp`; `duration_ms` = positive integer `Play Duration Milliseconds`;
   `offset_s` = validated recorded offset; `device=None` for blank, never a
   fabricated alias; `track=None` when conservative identity is unresolved;
   `context` = documented structured provenance including `Item Type`,
   `Container Type`, and `Source Type` (or recommend an additive field if a
   single string is too lossy); `end_reason` normalized raw enum; `genre` and
   `artist` `None` for unresolved/missing (blank treated as `None`);
   `shuffle`/`autoplay` tri-state with the mapping in §3.2;
   `crossfade=True` only when either transition field case-insensitively
   contains `crossfade`. Do not include names/IDs in tests or logs.
2. **`amstats.metrics.sessions`:** Stitch only contiguous segments with the same
   non-`None` track, same non-`None` device/context, and gap within
   `stitch_seconds`; preserve segment order and sum durations. Do not stitch
   on `None`/placeholder identity. Session assignment by gap `<= gap_minutes`
   between play boundaries; deterministic globally unique `session_id`.
   Expose segment metadata on `Play` so mixed mode/genre/end-reason flags can
   be detected upstream. Provide synthetic fixtures for cross-midnight,
   pause/resume, scrub, crossfade overlap, missing track/device, mode toggle,
   and exact boundary gaps.
3. **Downstream inference module (future):** consume only duck-typed
   `Event`/`Play`; implement one pure, tested function for eligibility, one
   for local bin assignment, one for top-5 ranking, one for month-stratified
   MH + bootstrap, and one for fold/purge logic. All private artifacts under
   `analysis/local/`; stdout aggregate diagnostics only. Unit tests must use
   synthetic fixtures only (including null effects, zero cells, boundary
   intervals, shifted bins, missingness, and anti-leakage checks).
4. **Sequencing:** Jointly validate `events.py` and `sessions.py` first; then
   lock this protocol with a hash; then run descriptive tables and the
   confirmatory estimator. Publish descriptive results separately from
   inferential claims, with mode, missingness, and sensitivity tables.
5. **Minimum report back to coordinator:** mode counts, fold windows/purges,
   top-5 set stability (labels only in private output; aggregate overlap in
   committed docs), cell-coverage gate result, month-strata counts, bootstrap
   block counts, effect sizes with CIs, multiplicity-adjusted q-values, and
   an explicit list of every gate failed/downgraded.

---

## 7. Open Validation Items Before Any Real Fit

- Confirm `events.py` context construction actually separates
  non-catalog/aggregate/STREAM items; otherwise primary eligibility is blocked.
- Confirm how `AUTO_ON_CONTENT_UNSUPPORTED` behaves in the shared loader and
  document why it maps to `None`/unknown rather than manual.
- Confirm stitch identity behavior on repeated tracks and missing device IDs
  with synthetic fixtures and the joint validation sample; check whether
  raw segments vs plays materially change bin counts.
- Confirm top-5 training counts/missing rates at runtime from exposure only,
  and verify `AUTO_OFF` cell-coverage gate before estimating effects.

*This review performs no fits and draws no substantive listening conclusions.*
