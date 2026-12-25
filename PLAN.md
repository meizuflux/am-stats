# Implementation plan: roadmap audit

## Active handoff · December 24, 20:03 EST

Orca run `run_dd9656e7a940` at d7f43a5. R1P dispatched in topo-python
(`ctx_81473fdd836e`), R1S in topo-swift (`ctx_d32c187cf1cd`). Await Swift.
R1P integrated 2daa2a2 as 11caabf (27 focused tests passed per worker).
README corrected in 3a023c9. In-memory rebuild from temp matched audited
Dashboard 13,280,322,659 ms. just privacy passed with zero findings.
Still need regenerated generation comparison, Helium review, gate and cleanup.
Active Antigravity refreshed at 20:04 EST to 0% session / 0% weekly,
Codex 11/44, Go 1/65 and 60% monthly. Stop all starts at 70%.
Preserve dirty AGENTS.md and agent-evals/. Calendar and artwork edits landed
separately in 293257e during R1. Review that baseline in R3.
For R1G run the headless executable with --input "$PWD/temp" --import-only
and --data-dir pointing to a private temporary directory. Resolve current.json
there under snapshots/<id>, require manifest.reports.topography and compare
topography.totalMs to the sum of dashboard.rows[].milliseconds. Leave the
active pointer untouched. Record elapsed import time for R7.
Eras, reset, atomic generations, Library/Discovery publication and artist,
album and song browsing landed. Calendar is partial. The sequence below
supersedes the historical order. Split each later gate into bounded tasks
before dispatch. Astra integrates, Helium reviews, Flash implements.

| Orca task | Depends on | Owner and acceptance |
|---|---|---|
| R1P task_e801f14a692c | quota | Flash Python shared audio play eligibility and mixed-event regression |
| R1S task_094943384b23 | quota | Flash Swift optional Topography validation, cleanup, tamper and legacy tests |
| R1G task_4cccc3258fdc | P + S | Helium diff review, Astra README and isolated regenerated Dashboard parity, bounded check and verify |
| R2 task_806c68dadabd | R1G | Helium validates daily common cutoff, exclusions and unexplained remainder in Python report |
| R3 task_6a63a26c34b9 | R2 | One Swift UI owner tests keyboard, VoiceOver, leap and partial months, back and compact layouts |
| R4 task_289eff252caf | R3 | Swift controller and loader owner measures cold visits, tests rapid switching and stale results |
| R5 task_536957a41d6a | R4 | Analysis then UI owners test equal windows, gaps, contributor drilldown, forgotten favorites and Discovery reasons |
| R6 task_e9cff5dd4328 | R5 | Helium validates retention, milestones and session boundaries before T6 implementation |
| R7 task_e19bd8107c44 | R6 | Astra decides T7/T8 from measured performance and user value, require rebuild equivalence |

## Historical audit

The main checkout contains substantial uncommitted work;
preserve it and establish ownership before edits. Estimates and feature scope are
not commitments. Keep private exports and generated records local.

Checkpoint, 2026-12-24: T1 implemented and independently reviewed in run
`run_aa1542300d04`; expanded Eras tests passed 23/23. The integration gate
`timeout 600 just check` exited 0: 591 Python tests (1 skipped), 486 Swift tests
(17 skipped), 21 bridge tests, and privacy check passed. T2 inventory is next.
Antigravity was last reported at 74% of its five-hour window: keep it paused
until its reported 19:46 EST reset and recheck quotas. Preserve the mixed
uncommitted checkout; no cleanup or reset.

T2 inventory completed: T1 was isolated in SSH-signed commit `35e1b3f`; the
remaining Swift, snapshot, artwork and UI work overlaps across shared files and
needs further review before grouping. Default-on artwork was explicitly requested
by the user in the earlier session. The removed chart preview was opt-in; its
loss was previously disclosed. T3 session-data validation starts next.

## Execution rules

- Check provider quotas before a wave. Stop at the repository's 70–75% limit;
  reserve smart-model capacity for integration and review.
- At most one UI stream at a time. Use independent file ownership for parallel
  Python work; no overlapping edits to shared models, controllers or tests.
- Batch focused checks, use timeouts and watch memory. Run `just check` once at
  a meaningful integration gate; launch the app or capture visuals only when
  needed. Keep comprehensive analysis and data-integrity coverage.
- Track work in small Orca tasks, review high-risk changes, and checkpoint before
  another wave. Preserve uncommitted changes; no pushes without permission.

## T1 — Make Eras validation work for new exports

**Owner:** analysis worker; `analysis/eras.py`, its tests and related docs.
**Depends on:** none. **Priority:** first.

Replace the fixed-export production gate with conservation checks derived from
the actual input and each transformation. Preserve the historical totals as an
explicit opt-in regression fixture or baseline check; do not silently weaken
validation. Verify how import failure is surfaced before changing behavior.
Test changed and synthetic exports above and below 1,000 segments, corruption,
duration conservation, and the explicit historical baseline. Update stale demo
and import documentation. **Gate:** independent review of semantics and focused
Python tests. **Risk:** a self-derived input total alone cannot detect a truncated
source; report source limitations rather than claim otherwise.

## T2 — Stabilize the current integration

**Owner:** coordinator/reviewer; current workspace and tests. **Depends on:** T1.

Inventory the existing changes and establish coherent boundaries for snapshot,
music-detail, UI and unrelated work without overwriting or staging by accident.
Review snapshot identity, cancellation, optional reports and the new detail flow;
run the full integration gate once after T1. Fix the check wrapper's exit-status
handling before reporting success. Record skipped checks and any UI interruption.
Prepare scoped signed commits only when changes can be separated safely.
**Risk:** the checkout mixes prior work and generated-looking untracked source;
never clean or reset it as a shortcut.

## T3 — Shared definitions for future analysis

**Owner:** analysis/methodology reviewer; `analysis/` methods and tests.
**Depends on:** T1; may be designed alongside T2 without shared-file edits.

Document sources, coverage, identities and time semantics for sessions,
milestones, loyalty and comparisons. Validate stitching, overlaps, missing data,
crossfades, scrubs and anomalously long events before downstream inference.
Define a versioned handoff contract and synthetic fixtures; separate observed
facts from inferred behavior. **Gate:** conservation, ambiguity and sensitivity
tests plus independent methodological review. **Risk:** duration segments are
not necessarily plays; missing activity is not proof of disinterest.

## T4 — Album browsing and calendar exploration

**Owner:** one UI worker; music-detail models/views, Replay/calendar and focused
tests. **Depends on:** T2; identity and coverage rules from T3 where needed.

Define a first version of album browsing using observed album/artist groupings,
then add browse/search/sort and links into existing album pages. Clearly label
observed coverage; do not merge ambiguous editions or uncredited artists. Add a
daily calendar with a coverage-aware scale, accessible navigation and day detail
links, reusing existing calendar components where appropriate. **Gate:** synthetic
identity-collision, missing-data, compact-layout and keyboard tests; one batched
visual check if needed. **Decision:** choose the initial calendar entry point and
whether album browsing is a dedicated destination before implementation.

## T5 — Explain Discovery and compare periods

**Owner:** analysis worker for payload, then one UI worker for presentation;
Discovery and Insights models/views and their focused tests. **Depends on:** T2;
shared source and coverage definitions from T3.

Design per-result explanations only from evidence the model actually provides;
fall back to the current general similarity explanation when unsupported. Scope
period comparison initially to explicitly selected, comparable periods and
well-defined metrics, showing source, cutoff and missingness. **Gate:** tests for
unsupported explanations, ambiguous identities, differing coverage and partial
periods, plus accessible compact UI. **Decision:** select comparison metrics and
period choices before building the interface.

## T6 — Sessions, milestones and artist retention

**Owner:** analysis/methodology worker, then one UI worker; sessions and new
versioned analysis outputs plus their consuming views. **Depends on:** T3 and T2.

First validate session gap/stitch parameters, overlaps, coverage gaps and anomaly
sensitivity; then expose a small descriptive sessions view with methodology.
Define milestones from observable events with provenance and unknown states.
Define artist retention and return windows with exposure denominators and avoid
claims about preference or intent. **Gate:** synthetic boundary, missingness,
conservation and sensitivity tests; review analytical definitions before UI.
**Decision:** agree on thresholds and minimum coverage after seeing validation.

## T7 — Replay card export

**Owner:** one UI worker; Replay presentation/export and focused tests.
**Depends on:** T2; schedule after the preceding UI stream.

Choose a small set of existing Replay cards and export formats; export only on
explicit user action. Preserve accessible alternatives, represent source and
coverage honestly, and write only to the user's chosen destination. **Gate:**
synthetic rendering/export tests, cancellation and error handling, and a single
batched visual check. **Decision:** choose format, content and sharing scope.

## T8 — Incremental imports, only after measurement

**Owner:** analysis/import worker and independent reviewer; `analysis/` caches,
import and snapshot code, and integrity tests. **Depends on:** T1, T2 and T3.

Measure cold and warm import time first. If the benefit warrants complexity,
design explicit input identity, change detection, dependent-report invalidation,
transactional publication and a safe full-rebuild fallback. Existing exact-input
cache hits are not incremental processing. **Gate:** equivalence to a clean full
rebuild for additions, edits, deletions, changed options and schema versions;
cancellation and stale-cache tests; measured time and memory. **Risk:** late or
modified export rows and global statistics can invalidate earlier results.

## Suggested order

T1 → T2 → T3 → T4/T5/T6 in product-priority order, one UI stream at a time;
T7 is independent after T2, and T8 requires measurement and a decision gate.
The user chooses feature order and unresolved product decisions before each
feature wave. No calendar dates or provider capacity are assumed.
