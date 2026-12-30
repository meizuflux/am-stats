# Import, song identity and duplicate review

> **Historical note:** this roadmap records the v2 migration. Legacy standalone modules/CLIs referenced below (`dashboard`, `reconcile`, `replay`, `eras`, `insights`, `statistics_export`, `song_explorer`, `song_behavior`, `topography`, `discovery`, `weekly_profile`, `identity_audit`, `song_audit`, etc.) have been removed. The current Python entrypoints are `amstats.import_pipeline`, the artwork helpers, `amstats.storage.demo`, and `experiments/`.

**Next Python task — review newly promoted recording groups and publish snapshot.** Spot-check the cross-release groups created by pre-grouping supplement promotion alongside playlist-context and duration-drift recoveries before relaxing any further matching thresholds.

## Python roadmap · 2026-12-30

| Area | Progress | Next evidence |
| --- | --- | --- |
| 1. Source audit | Migrated to v2. Synthetic parity and drift tests pass. | Compare equivalent private inputs when available. Record supplement differences before interpreting attribution changes. |
| 2. Fact ingestion | Implemented locally | Maintain exact milliseconds, UTC instants, recorded local times and missing counters through reimports. |
| 3. Identity | Automatic grouping, source credit recovery and purchase reconciliation implemented. Precision remains unmeasured. | Review accepted and unlinked pairs separately. Record denominators and undecided cases before changing thresholds. |
| 4. Reports | Song queries, coverage, report views and behavior implemented locally | Ingest Repeat Play before treating repeat segment counts as measured. Verify the seven extended Library chart families. |
| 5. Python cutover | Core pipeline and demo use v2. Legacy standalone callers remain. | Migrate callers and tests before deleting writers. Keep the Library Extended pair. |
| 6. Automatic reconciliation | Album-edition detection and recording safeguards are active. | Measure residual errors by rule. Keep the import deterministic and free of per-user overrides. |

### Automatic grouping and reconciliation

- Each release keeps its own `tracks` row, album and playlist positions. Multiple tracks can point to one `recordings` row. The Songs view counts that recording once and includes standalone tracks separately.
- The isolated rebuild preserved the full play, skip, reported time and activity balances, plus every playlist position. The high-play regular and deluxe example now has a single recording and both release tracks. The published snapshot remains unchanged.
- The v2 audit reports `played_credit_gaps`. The new pass recovered every played Daily ID with a nonblank description in this export. The remaining blank row shares a playback hour with many titles. Keep its play in the totals without guessing a credit.
- Repeated playback restored the two disputed purchase links and the masked-title link. Source-only credits remain eligible for later review. Independent precision and recall remain unknown.
- The private edition rebuild grouped all five reviewed examples. The follow-up rebuild recovered every playback event lost to the strict same-album rule. The release totals and playlist positions stayed identical. Spotify import codes are supplemental evidence. Compare the prior and current reports by rule before changing thresholds.

### Integration review

- Cleanup commit `5d0dc166` and the preceding local changes were synchronized with GitHub at `5ad76667`. #21 merged at `734bd9dc`. #19, #20, #22 and #23 closed as superseded.
- After the v2 audit migration, `just test-python` ran 885 tests with 884 passing and one skipped. An isolated synthetic run of `identity_audit --compare` followed by `song_audit --compare --utc-end` passed. The prototype tests ran separately.
- The pipeline now uses shared ingestion columns and Library Insights uses the shared timestamp parser. Removed unused staging wrappers, candidate state and unused command arguments. The active transaction and connection validation remain in the import path.

The first end-to-end question is “For one song, how much did I listen, how many plays did Apple report, which releases did I hear and which playlists contain it?” Every screen should use the same facts and accepted relationships. Grouping recordings must preserve original tracks, releases, playlist occurrences and totals.

## What the review changed

The findings below describe one private export. Keep exact counts, file paths and diagnostic output local. Use synthetic data for regression tests.

| Finding | Design consequence |
| --- | --- |
| The isolated import reproduced the catalog, monthly song facts, Home daily totals and library summaries. Artist and genre attribution changed on some activity rows. The temporary Music bridge input was unavailable for comparison. | Record which optional inputs were present. Compare attribution separately from conserved totals. The cause of the metadata differences remains open. |
| On selected unique title and duration pairs crossing an hour boundary, Daily Tracks hours overwhelmingly agreed with UTC event **end**. Every selected UTC midnight crossing agreed with the end date. | Test UTC end first for this export. Preserve start, end and recorded offset. Keep activity listening time on the local start day. |
| Some Daily Tracks rows list multiple hours. Even strong date matches can span two local days. | Preserve the whole list. A list supplies matching evidence but gives no play count per hour. Keep ambiguous counters unallocated locally. |
| Some apparent matches use artists that [dashboard.py](analysis/amstats/reports/dashboard.py) recovered from Daily Tracks itself. | Distinguish candidate coverage from independently verified accuracy. Never use a recovered field to corroborate its own source. |
| The current confirmed recording keys were all unique. Most same-artist, same-title groups lacked ISRC evidence. Some have different versions or conflicting lengths. | Measure duplicate candidates separately from accepted groups. Test duration and release evidence without making label equality a merge rule. |
| Most apparent zero-play days had no eligible Daily Tracks row. | Require positive evidence of day coverage before displaying zero. Represent gaps inside a range. |
| A synthetic DuckDB trial handled representative fact volumes. It excluded full evidence generation, resolution and Swift rendering. | Benchmark the simplified schema before adding indexes or materialized reports. |

## Delivery order and acceptance gates

### 1. Audit the source contracts

- [x] Add a read-only offline audit in `validation/identity_audit.py`. Inventory the allowlisted fields, units, null markers, identifier namespaces, date conventions, source grain and optional dependencies of each input. Count dropped, malformed, repeated and conflicting rows by reason. Never output names, individual rows, external IDs or device identifiers.
- [x] Compare the published database with an isolated core import using the working tree. Record cache, bridge and source availability. Compare multiset differences, totals, coverage, artist and genre attribution, grouping and eligibility. Preserve existing resolver changes and keep the current generation intact.
- [x] Select pairs unique on both sides by normalized title and exact positive reported duration, independently of time. For single-hour daily rows, compare UTC and local start and end against the reported date and hour. Report hour and midnight crossings, mismatches, missing ends, offset changes and multi-hour rows separately. This is a timing diagnostic only.
- [x] Measure exact source counters before parsing descriptions or excluding ambiguous labels. Reconcile each source to Home, Songs and Day Detail. Count duplicated contributions by source row. Test whether observed gaps have evidence of coverage.
- [ ] Report candidate, unique, ambiguous and unmatched shares by rule, source rows, plays and milliseconds. Sample accepted and unlinked pairs independently for false merges and missed matches. Report reviewed correct, incorrect and undecided counts with denominators. Keep accuracy unknown where no independent review is available.

#### Phase 1 audit record

Run from the repository root against the extracted export in `temp/` and the generation selected by `current.json`.

```sh
env UV_OFFLINE=1 PYTHONPATH=analysis uv run --project analysis --frozen python -m amstats.validation.identity_audit --compare
```

Use `--input` and `--database` to select another matching extracted export and v2 snapshot. Omit `--compare` to skip the isolated import. The owner-only aggregate report at `analysis/local/identity-audit.json` is replaced on each run. The comparison uses the existing offline iTunes cache if present, disables stage caches and omits the temporary Music bridge. The published database does not establish which supplements were present originally.

| Input and grain | Contract supported by this audit |
| --- | --- |
| Play Activity event | Eligible audio play ends contribute positive listening milliseconds on the local start date. Interpret timestamps as UTC and offset as seconds. Media duration is a separate field. A missing end cannot support end-time matching. |
| Daily Tracks source row | Keep integer plays, skips and reported milliseconds independently. Interpret YYYYMMDD and the list of 0–23 hours as UTC end evidence for this export. Require uniqueness on both sides **before** excluding multi-hour rows from the timing diagnostic. Preserve the unlabeled track ID separately from Track Reference. |
| Library track and imported track | Keep media length in milliseconds, Apple Music and purchase IDs distinct. Imported matched IDs require service match and library-state checks. Conflicting observations exist. Record missing keys, blank values and N/A separately from zero. |
| Artist and album rows | Use Artist Name and Title respectively. Keep local Artist Identifier and Album ID separate from their catalog identifier lists. |
| Playlist and imported playlist rows | Preserve ordered item references including repeats. Imported playlist IDs and track counts alone do not establish membership. |
| Library transaction and favorite rows | Dates describe curation history only. Keep transaction type, child references and favorite type independent of play counts. |

**Interpreting v2 results.** Compare source counters against Home and against Songs plus unattributed counts. Compare allocated detail plus unallocated counts separately. The input label partition (`home_partition`) is a historical diagnostic only. Counters use source-row identity. Missing measures stay unknown. The multiset comparison preserves repeated rows and compares fact links by source position, so use the same export order on both sides. No personal rows are written to the report. Proxy samples cannot establish precision or recall.

**Historical v1 baseline.** Songs conserved the eligible source counters. Home excluded ambiguous and unsplit keys. Day Detail lost unmatched counters and repeated others. Home and Day Detail both conserved activity time. The isolated import retained the main totals but changed some attribution and detail counters. The cause remains unresolved without identical optional inputs. Note that [replay_reconciliation.py](analysis/amstats/validation/replay_reconciliation.py) intentionally keys Play Activity by **UTC start** date (with local-date sensitivity), which is separate from the audited UTC-end Daily Tracks clock check.

An explicit zero is an observed value. An absent day requires independent evidence of complete reporting for the measure and date basis before filling zero. This export alone does not establish that guarantee. Preserve unsupported gaps as unknown and totals with incomplete attribution as partial. Retain all valid source counts even when no local day can be established.

The report samples accepted identifier links and unlinked same-label pairs separately. Library label agreement and duration conflicts are diagnostic only. Independent recording labels remain unavailable, so precision and recall are unknown. Keep this review item open and retain conservative thresholds.

**Gate** — document the timing rule per supported source, the evidence required to claim complete coverage and the baseline for each metric. Attribute differences to rules or explicitly mark unresolved causes. Approve the field inventory before freezing the schema.

### 2. Build the shared database in isolation

- [x] Parse each input once into private staging tables or batches. Keep allowlisted observations, identifier provenance, separate facts, library state, ordered occurrences and transaction history. Keep unresolved values available to the resolver.
- [x] Reconcile top-level and nested rows separately. Enforce exact conservation of eligible activity milliseconds and valid daily counters even with missing labels, identity conflicts or absent optional sources.

**Gate** — a synthetic import and a private comparison can both account for every contributing source row before enrichment. No publication or production reader change yet.

#### Phase 2 verification

```sh
env UV_OFFLINE=1 PYTHONPATH=analysis uv run --project analysis --frozen python -m amstats.storage.facts --compare
```

Run after the phase 1 audit on the same export. The command builds a disposable DuckDB under the private local directory, checkpoints it and removes it on exit. Only a successful run replaces the owner-only aggregate report in `analysis/local/facts-audit.json`. Omit `--compare` for internal reconciliation alone. Play Activity is required for this isolated harness. Production preflight also requires library tracks. Daily Tracks is optional. Missing or unreadable daily inputs leave counts null. A partially read CSV retains its valid prefix with partial availability. Baseline comparison requires a corresponding phase 1 audit. This prototype covers the ten audited export inputs before enrichment. It uses a temporary generation ID, bypasses caches and never opens the published database.

All top-level input counts, eligible listening row counts, activity milliseconds, plays, skips and reported milliseconds matched the baseline. Nested checks separately compare child counts and contiguous positions per source ordinal against the input. The phase 1 report does not independently enumerate every child. Synthetic tests cover missing sources, repeated positions, invalid measures, unavailable metadata, conflicting IDs and the staging copy.

Transaction history includes both a singular `Playlist` object and a `Playlists` array. Both can carry ordered items. Use `parent_subrow` zero for direct transaction children and the historical playlist subrow for its items. Restart positions for each historical playlist. These snapshots must never inflate current playlist membership or growth. Keep imported match state and the original ID count before deduplicating identifiers. A repeated ID cannot turn a multi-ID observation into a single match.

The phase 2 control checks fact conservation. With resolution enabled, `Stage.finish` resolves staged rows before copying and validating them. Coverage is populated later when `songs.install` executes `views.sql`. Empty strings and the literal `N/A` become `NULL` in `facts.text`; missing measures provide no coverage evidence. Timestamp parsing is shared via `ingestion/timestamps.py` (naive UTC `TIMESTAMP` for instants, civil `TIMESTAMP` for local wall times). Inverted Play Activity timestamps (`end_utc < start_utc`) record `source_rows.reason = 'end_before_start'` (preserving `'end_' + reason` when `end_utc` is missing) and are excluded from `allocate_days`.

**Input contracts checked against the export.** Album rows use `Album ID` and transaction children use `Album Identifier`. Album observations use `album` and `album_key`. Preserve scalar or array artist and album catalog identifiers in `catalog_refs`, projecting a scalar only for one distinct value. `library_transactions` maps user agents exclusively to privacy-safe derived categories (`Unknown` for empty UA, `Internal` for `Internal*`, structured regex model/OS family+version when present, `Other` for unmatched non-empty UA — never raw tokens); `library_extended.py` shares the same `"Other"` fallback. Non-imported `playlists.modified_at` falls back to `Name or Description Modified Date` when `Playlist Items Modified Date` is absent or invalid. Retain approved container references and titles separately from playlist context. Container Details here lacks a joinable ID. Never convert a container name match into a playlist link. Rows with no valid daily measures are invalid in both audits.

**Evidence-only sources.** The build registers Track Play History, Recently Played Tracks, album Container Details, an optional local MusicLibraryBridge snapshot and the offline US iTunes cache. Explicit paths in `supplements` resolve relative to CWD (default `EVIDENCE_FILES` still resolve under the export `root`), and non-existent paths remain `availability='missing'`. `SUPPLEMENT_HEADERS` validates CSV headers for `track_play_history`, `recently_played_tracks`, and `container_details_album`, marking schema mismatches `availability='unsupported'` with `rows_seen=None`. Each source gets `date_rule='evidence_only'`. Track Play History uses the `track_play_history_reference` namespace (replacing `recent_track_reference`), while `recently_played_tracks` and `itunes_lookup_us` emit no `track_identifiers`. Reconcile one observation per included evidence position and zero listening or membership facts. Never feed a Daily Tracks recovery back into activity matching.

### 3. Resolve each relationship once

- [x] Resolve local identifier namespaces, artists, release tracks and credits. Resolve recording groups separately. Link facts and library membership, evaluate day candidates and persist effective links and reasons.
- [x] Finalize accepted relationships in staging. Insert the resolved rows once into the constrained tables in dependency order. Reconcile staging against the final tables by source reference before discarding staging.
- [x] Validate group-wide compatibility, conflict handling and source independence. Keep field-level provenance and unresolved observations available for inspection. Require independently supported examples before broadening album, duration or explicitness rules.

**Gate** — each accepted link has evidence. Changing a recording group leaves source quantities and release membership unchanged. Alternative matches cannot multiply a fact.

#### Phase 3 verification

```sh
env UV_OFFLINE=1 PYTHONPATH=analysis uv run --project analysis --frozen python -m amstats.storage.facts --compare --resolve --utc-end
```

Use the UTC end option only for the export convention verified in phase 1. Omitting it leaves local counts unsupported. The temporary build runs [groups.py](analysis/amstats/identity/groups.py), [attribution.py](analysis/amstats/identity/attribution.py) and [snapshot.py](analysis/amstats/validation/snapshot.py). It writes aggregates to owner-only `analysis/local/resolution-audit.json`. Omit `--resolve` and `--utc-end` to reproduce the phase 2 control.

| Decision | Implemented rule and remaining uncertainty |
| --- | --- |
| Placement | Connect library aliases within typed namespaces. Check the entire component for consistent release metadata before collapsing aliases. Preserve original observations. Quarantine disputed identifiers. Assign the unique library artist matching an intact credit. A library album requires a unique exact title and consistent credit across its tracks, except compilation albums (`compilation=True` across all member tracks) retain `album_id` even when `album_artist` is blank. `albums.(release_year, release_date, compilation)` populate from the album item row, else unique non-null consensus across linked member tracks, leaving conflicts `NULL`. These local assignments still need independent review for namesakes. |
| Recording | The ISRC path requires a valid ISRC (plus single `ADDED`/`MATCHED_BY_SERVICE` match, `matched_id_count == 1`, exact artist/title/release corroboration). Release placement is independent of ISRC. Unmatched or blank-duration imports do not enter ISRC buckets; Spotify formatting-equivalent `ADDED`/`MATCHED_BY_SERVICE` rows emit non-corroborating `field_evidence` (`import_formatting_equivalent`, `direction='missing'`, `selected=false`, `origin='imports'`) instead of `import_conflict` while intentionally remaining in `observations[code]` to block cross-track ISRC collisions (matching `song_catalog.py`). Check all contributing lengths, including secondary aliases, against the full one-second range. Block conflicting versions and ISRC collisions. Different editions retain their release tracks. |
| Automatic library grouping | Require exact normalized title and intact artist credit. Repeated releases require a consistent album artist and matching disc and track numbers within each release. Allow a duration spread up to 1,000 ms within a single matching slot only. Block disputed IDs, inconsistent explicitness and version conflicts. A code on just one member stays with the source release and does not block a metadata match or become the group ISRC. |
| Album editions | Compare related titles for the same album artist. Require at least three distinct matching disc/track positions and 80% agreement among shared slots. Duplicate slots cannot vote. Require every pair in a group to align before allowing a missing explicitness value opposite a known one or a self-referential album version suffix. Known clean/explicit conflicts still veto. Keep both release tracks. |
| Duplicate review | Show same-credit title candidates even when only Daily Tracks identifies one side. Edition words explain possible deluxe, single, reissue and anniversary pairs. They never authorize a merge. Label-only pairs stay ambiguous. Report pair counts separately from recording groups and listening quantities. |
| Activity | Match title and album to library rows with compatible observed artist and media duration. Multiple possible tracks may support a shared recording or credit. A library item match alone does not prove saved status. Preserve playlist-only and missing flags. Keep historical playlist positions separate from current membership. |
| Daily Tracks | Require a typed ID with independent artist and title agreement. Normalized descriptions (`normalize_text`) govern conflict detection, and `daily_only` picks a non-blank description anchor first. An intact full description can corroborate a split failure. Purchased shadows require compatible credit, title and duration. Masked activity requires compatible known durations and no exact candidate. Offline US catalog flags can veto incompatible versions when both flags are known. Missing flags leave version identity uncertain. When Track Play History agrees with a disputed description, preserve the credit as source-only. A unique purchase can resolve a dispute with matching titles and compatible durations on at least two dates covering at least 90% of reported UTC end hours. Require one activity album and veto competing targets. Masked titles require the same album and artist. Changed artist credits require activity linked to the purchase. For multi-separator descriptions require a consistent unique split across every hour and preserve qualifiers. |
| Local day | Require a resolved placement on every reported UTC end hour, excluding inverted activity ends (`end_utc < start_utc`). Alternative compatible events can veto a unique day. Allocate the entire source row once or retain it in the unallocated balance. This stricter rule yields less coverage than the exploratory label-based estimate. |
| Curation links | `favorites` matches song targets across `apple_music`/`purchased`, filters playlists to `NOT imported` with `normalize_text` titles, and unnests `library_items.catalog_refs` (array) for unique album/artist hits. `playlist_items` and `transaction_items` resolve across `library_ref`, `catalog_ref`, and `purchased_ref` (requiring agreement across all matching paths; `playlist_items` allows direct `track_id` with `item_id=NULL` on shared aliases, and `field_evidence.rule_code` records the matched ref reason). |
| Integrity | Compare each constrained copy with staging. Validate selected evidence (including `daily_track_counts.direct_recording_id`), multi-part evidence origins, unselected `direction <> 'supports'`, `recording_id` member compatibility (`duration_ms`, `title_key`, `explicit_flag`, non-empty primary artist), pair consistency, namespace conflicts and playlist paths. Regression tests vary ISRC support while holding release placements and listening quantities constant. |

The isolated comparison conserved the phase 1 quantities. All current playlist positions linked on this export. The earlier ISRC-only resolver left most edition pairs ungrouped. The private report measures linkage coverage. Precision and recall still require independent review. Keep the thresholds unchanged pending human review.

**Conflict policy.** Evaluate the full ISRC bucket with every placement alias and eligible import observation before assigning any group. A placement with multiple corroborated ISRCs invalidates every touching bucket. Incompatible titles, credits, versions or a duration range above 1,000 ms leave the bucket standalone and ambiguous. Compare all within-bucket pairs for review. Never accept a greedy prefix. `edition_reason` and `recordings.(title, title_key, duration_ms)` are order-independent; remaining generation-key exceptions are `recordings.recording_id = first.row_id`, `tracks.track_id`/`source_row = min(row_id)`, `daily_keys.anchor = min(count_id)`, and `album_credits` `setdefault` casing/`evidence_row` tie-breaks on `row_id`-ordered tracks.

**Day allocation.** One event can support a listed hour even when three plays are reported. Require hour coverage and a single possible local start day. Event-count equality is unnecessary. All three plays stay together. No distribution to individual events or playlists follows.

### 4. Answer the song question, then rebuild reports

- [x] Start with one song across two releases and repeated playlist positions. Return reported counts by source date, activity time by local date, observed releases, membership and unresolved contributions. Verify the result before adding Home, Calendar and library charts.
- [x] Use shared SQL for rankings, artist filters, membership and coverage. Compare aggregate differences by cause and measure query cost on a private staged generation.

**Gate** — equal scope, measure, date basis and eligibility yield equal totals. A second album, credit or playlist position cannot duplicate a counter.

#### Phase 4 verification

```sh
env UV_OFFLINE=1 PYTHONPATH=analysis uv run --project analysis --frozen python -m amstats.validation.song_audit --compare --utc-end
```

Run with the same audited export as phase 1. Omit `--utc-end` when the clock convention is unverified. Supply `--music-library` only for a local bridge snapshot. The command checkpoints a disposable build, reopens it read-only and writes an owner-only aggregate report to `analysis/local/song-audit.json`. It never publishes. Phase 4 checks both sides of one high-activity pair per available review category. Confirmed members return the same song. Probable, rejected and label-only pairs keep distinct totals. Edition markers are review hints. These checks establish conservation and membership behavior, not independent accuracy.

The real run covered seven pair categories, including deluxe, single and anniversary candidates. Compare per-day and per-release sums with original facts, adding recording-only contributions once. Verify playlist occurrence counts independently. Reconcile rankings and monthly results plus unattributed quantities with source totals. Reconcile local allocations plus unallocated counters separately. Legacy Home omitted ambiguous and unsplit rows. Day Detail lost unmatched rows and multiplied some matched ones. Keep counts by source day, listening time by local start and an explicit unallocated balance in the UI.

- [x] Report-parity SQL views landed (`#6`, `b6dd0dde`). All 16 report-parity views (37 total views + 2 table macros in [views.sql](analysis/amstats/storage/views.sql)) run live in `3.55–66.94 ms` per family on the private export (`song_audit.py`), so no extra materialized rollups are needed. Python detail helpers (`storage/songs.py`) enforce explicit date basis (`rankings()` rejects date filters without `basis='source'|'local'`, propagates coverage state and `non_additive_across_artists`; `detail()` keeps `source` days separate from `local` `allocated_*`). Library Extended remains Python-computed staged tables owned exclusively by `duckdb_library.write_library` / `write_library_extended` (delegating to `duckdb_library_details`) covering all 7 chart families — never live Swift reconstruction. `song_behavior.py` v2 (`#12`, `ff32f218`) reads resolved v2 DuckDB snapshots (`--database`, `schemaVersion: 2`, `hoursBasis: "utc_end"`, canonical `recording:<id>`/`track:<id>` keys, partial counters matching `v_songs_through.daily_through_day`, non-circular `v_activity` segment linking; `repeatPlaySegments=0` until `Repeat Play` is stored on `activity_events`).

### 5. Switch Swift and publication together

- [x] Switched `ArtworkCatalogIndex.swift` to `v_artwork_catalog_ids` (`apple_music`, `purchased`, `service_matched`, `match_status='confirmed'`), preserving offline cache fallback and testing `ArtworkKeyHasher` parity against `playlist_artwork.py`. Flags inside `STRUCT` queries are cast to `INTEGER` and all `SUM(BIGINT)`/`COUNT` columns are cast to `BIGINT` (`Int64`).
- [x] Replaced legacy table checks in `ImportService.swift`, `SnapshotGeneration.swift`, `SnapshotValidator.swift`, `SnapshotResolver.swift`, `MockImportDriver.swift`, `SettingsDiagnostics.swift`, and `App/main.swift` (`--snapshot-id <UUID>`, `metadata.schema_version='2'`, manifest version `3`, 23 `REQUIRED_V2_TABLES`, 37 `REQUIRED_V2_VIEWS`, 12 forbidden v1 objects, and `v_songs_through.daily_through_day` shared with `song_behavior.through`).
- [x] Migrated Songs, Music Detail, Home, Scoped Browse, Calendar (`CalendarDayTimeline.swift` canonical keys, `nil` vs `0`, `d30f4220` cache invalidation + `ArtistFilter`; `CalendarJournalModel` gap honesty), Day Detail (`v_day_detail_events` + `v_day_play_coverage`, no lossy play replication), and Library (`LibraryDatabaseReader` consuming staged Library Extended tables). Zero live v1 SQL readers remain in `macos/Sources/ListeningHistory/`.
- [x] Replaced Swift contiguous coverage assumptions (`HomeCoveragePolicy` `DayState` + `Comparison.matched(IndexSet)`), killed Swift `"scoped:..."` IDs (`MusicRoute` typed IDs), skipped redundant `groupedByRecording` for `metadataSource == "v2"` rows, and bumped `SongsArchive` to `schemaVersion == 2` with fail-closed `HandoffContract`.

**Gate** — Python v2 pipeline (see current suite results above), bridge tests, and `400/401` Swift tests pass with zero v1 fallbacks. Reversible UX defaults for morning review: Home/Calendar rank songs by `source_day` plays when Daily Tracks covers the range (falling back to `local_day` duration), artists rank by `local_day` duration, `HomeMetricsBuilder` appends `" · gaps"` and uses `observed_days`, `SongsArchive` allows activity-only months past `daily_through_day` when `plays == 0 && skips == 0`, and `DashboardSectionLoader.unattributedSummary()` maps v2 buckets into existing labels. `ImportRevealTests.testReadyWindowGrowsToDashboardWithoutResizingCharts` remains environment-blocked under `IOConsoleLocked: true` (re-verify on an unlocked display). Lazy SQL rewrite for `MusicDetailLoader`/`MusicDetailIndex` and legacy v1 module retirement remain follow-ups.

### 6. Automatic reconciliation

- [x] Detect album editions before final recording assignment. Retain the per-pair rule and supporting source rows. Validate shared release positions and independent group ISRC evidence during the build.
- [x] Materialize a unified read-only staging evidence index (`identity/evidence.py`) from lossless single-pass supplement ingestion (`itunes_lookup_us` explicitness/positions/release dates and `music_library` cloud/local provenance). Enrich saved library placements from verified `ev_itunes_by_id` metadata before edition detection.
- [x] Promote unique non-library supplement tracks in `identity/supplements.py` before recording reconciliation (`groups.prepare_catalog` / `groups.reconcile_recordings`), so catalog tracks participate in automatic recording groups, duplicate review, unified `activity_links`, and `daily_links` without adding `library_items`. Track true source origins (`tracks`, `itunes_lookup_us`, `music_library`) in `field_evidence` and `snapshot.validate()`.
- [x] Recover uniquely corroborated playlist-context plays (`playlist_context_match`, `playlist_tie_break`) and exact-album 1–5s duration drift on unique library tracks (`release_match_duration_drift`), plus shared `artist_id` on `supplement_credit_only` when all conflicting saved copies agree on one non-null `artist_id`.
- [ ] Review accepted cross-release supplement groups and playlist/drift recoveries by rule; publish a fresh snapshot generation so the app reflects the updated attribution.

The current release and recording tables support this work. Consider an edition evidence table only if consumers need shared-position counts or provenance beyond the existing pair reasons and field evidence. The manual corrections prototype was removed as outside the deterministic import roadmap.

## Legacy identity paths to check during migration

- Python links Daily Tracks identifiers to candidate metadata in [song_catalog.py](analysis/amstats/identity/song_catalog.py). [recording_identity.py](analysis/amstats/identity/recording_identity.py) checks independent corroboration, ISRC, title, artist, release and duration. Only confirmed rows get a recording key. Preserve the in-progress resolver work and measure it on a fresh import before changing thresholds.
- [SongExplorerIndex.swift](macos/Sources/ListeningHistory/Core/SongExplorerIndex.swift) calls [SongRecord.groupedByRecording](macos/Sources/ListeningHistory/Core/SongRecord.swift). Swift groups confirmed keys with matching normalized artist and title, compatible ISRC, album and duration, and safeguards for overlapping members. It folds monthly counters and retains member IDs in memory. This decision does not become a shared database relationship.
- [MusicDetailIndex.swift](macos/Sources/ListeningHistory/Features/MusicDetail/MusicDetailIndex.swift) builds its own artist, title and album associations. [library_insights.py](analysis/amstats/reports/library_insights.py) makes separate title and album matches. There is no durable user correction workflow.
- [duckdb_snapshot.py](analysis/amstats/storage/duckdb_snapshot.py) reduces Daily Tracks to unambiguous date, artist and title keys. [dashboard.py](analysis/amstats/reports/dashboard.py) attaches those counters to finer detail rows. This loses some counts and repeats others.

## What counts as a duplicate?

| Situation | Treatment |
| --- | --- |
| One source row processed twice | Prevent a second contribution using source provenance. Preserve legitimate repeated events and playlist positions. |
| Two identifiers for the same release track | Keep both identifiers and link them to one track when the alias is established. |
| One recording on a single and an album | Group recording totals once while retaining separate tracks and releases. |
| Similar labels on a live version, remix, edit or remaster | Preserve qualifiers. Keep separate unless the recording relationship is verified. |
| One source ID with conflicting descriptions | Preserve its facts, quarantine the disputed link and explain the conflict. |
| Matching artist names or album titles | Require independent entity evidence. Never merge artists or releases as a side effect of grouping songs. |

## Proposed DuckDB v2 schema

[schema.sql](analysis/amstats/storage/schema.sql) defines the phase 2 tables. [views.sql](analysis/amstats/storage/views.sql) installs the phase 4 projections and coverage after fact loading. Build a fresh snapshot. Keep the current manifest format and require a reimport at cutover. Replay and Eras remain optional extensions. Do not add JSON fallbacks.

Accepted relationships use typed foreign keys. A song groups tracks by `tracks.recording_id` when verified. Otherwise it stays a specific track. A fact can identify a recording without identifying a release. Keep recording and track keys in different columns so equal numeric IDs cannot collide.

UTC instants use naive UTC `TIMESTAMP` values. Local timestamps retain the recorded wall time. The SQL files are authoritative over the design examples below.

**Build order matters.** A synthetic check on DuckDB 1.1.3 raised a duplicate primary key error when updating a recording foreign key on an existing daily row. Resolve in unconstrained staging, then bulk-insert sources and observations, artists and releases, recordings, tracks and credits, library and playlist rows, facts, evidence and coverage. Build a fresh generation for later changes. Include the staging-to-final copy in regression tests.

### Sources and observations

Use snapshot-local BIGINT keys, exact integer counters and string external IDs including leading zeroes. Unmarked columns permit NULL. Metadata requires `schema_version` set to `2`, `snapshot_id` supplied by Swift, `resolver_version` and `normalization_version`. Record optional source presence and date rules explicitly. Persist only the allowlisted evidence needed for the views and explanations.

```sql
SET TimeZone = 'UTC';
CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL);
CREATE TABLE sources (
  source_id BIGINT PRIMARY KEY, source_kind VARCHAR NOT NULL,
  part INTEGER NOT NULL CHECK (part >= 0),
  availability VARCHAR NOT NULL CHECK (availability IN
    ('available','partial','missing','unreadable','unsupported')),
  date_rule VARCHAR NOT NULL, first_day DATE, last_day DATE,
  rows_seen BIGINT CHECK (rows_seen >= 0),
  UNIQUE (source_kind, part), CHECK (first_day <= last_day)
);
CREATE TABLE source_rows (
  row_id BIGINT PRIMARY KEY, source_id BIGINT NOT NULL REFERENCES sources(source_id),
  ordinal BIGINT NOT NULL CHECK (ordinal >= 1), subrow INTEGER NOT NULL DEFAULT 0,
  disposition VARCHAR NOT NULL CHECK (disposition IN ('included','excluded','invalid')),
  reason VARCHAR, UNIQUE (source_id, ordinal, subrow),
  CHECK (subrow >= 0 AND (disposition = 'included' OR reason IS NOT NULL))
);
CREATE TABLE observations (
  row_id BIGINT PRIMARY KEY REFERENCES source_rows(row_id),
  description VARCHAR, title VARCHAR, artist VARCHAR, album VARCHAR,
  album_artist VARCHAR, genre VARCHAR, version_label VARCHAR, isrc VARCHAR,
  duration_ms BIGINT CHECK (duration_ms >= 0), explicit_flag BOOLEAN,
  disc_no INTEGER, track_no INTEGER, release_date DATE,
  title_key VARCHAR, artist_key VARCHAR, album_key VARCHAR
);
```

Treat `part` as a logical shard. Use subrow zero for a top-level source row and deterministic positive subrows for children. Reusing an input position cannot add another contribution. Preserve distinct identical-looking events. An excluded row retains its reason. An included row with one invalid counter keeps the other valid measures and a diagnostic reason.

`observations.duration_ms` is media length. Keep it separate from activity time and daily reported listening time. Retain original approved labels and version qualifiers for evidence. Never retain raw payloads, paths, account or device identifiers, IP addresses, location data or raw user agents.

### Music relationships

```sql
CREATE TABLE artists (
  artist_id BIGINT PRIMARY KEY, source_row BIGINT NOT NULL REFERENCES source_rows(row_id),
  catalog_artist_id VARCHAR, name VARCHAR NOT NULL, name_key VARCHAR NOT NULL
);
CREATE TABLE albums (
  album_id BIGINT PRIMARY KEY, source_row BIGINT NOT NULL REFERENCES source_rows(row_id),
  catalog_album_id VARCHAR, title VARCHAR NOT NULL, title_key VARCHAR NOT NULL,
  edition VARCHAR, release_year INTEGER, release_date DATE, compilation BOOLEAN
);
CREATE TABLE recordings (
  recording_id BIGINT PRIMARY KEY, title VARCHAR NOT NULL, title_key VARCHAR NOT NULL,
  isrc VARCHAR, duration_ms BIGINT CHECK (duration_ms >= 0)
);
CREATE TABLE tracks (
  track_id BIGINT PRIMARY KEY, source_row BIGINT NOT NULL REFERENCES source_rows(row_id),
  album_id BIGINT REFERENCES albums(album_id),
  recording_id BIGINT REFERENCES recordings(recording_id),
  title VARCHAR, title_key VARCHAR, version_label VARCHAR, genre VARCHAR,
  disc_no INTEGER, track_no INTEGER, duration_ms BIGINT CHECK (duration_ms >= 0),
  explicit_flag BOOLEAN, recording_status VARCHAR NOT NULL CHECK
    (recording_status IN ('confirmed','probable','ambiguous','unresolved')),
  recording_reason VARCHAR NOT NULL,
  CHECK ((recording_status = 'confirmed') = (recording_id IS NOT NULL))
);
CREATE TABLE track_artists (
  track_id BIGINT REFERENCES tracks(track_id), credit_no INTEGER,
  artist_id BIGINT REFERENCES artists(artist_id), credited_as VARCHAR,
  credit_role VARCHAR NOT NULL, PRIMARY KEY (track_id, credit_no),
  CHECK (artist_id IS NOT NULL OR credited_as IS NOT NULL)
);
CREATE TABLE album_artists (
  album_id BIGINT REFERENCES albums(album_id), credit_no INTEGER,
  artist_id BIGINT REFERENCES artists(artist_id), credited_as VARCHAR,
  credit_role VARCHAR NOT NULL, PRIMARY KEY (album_id, credit_no),
  CHECK (artist_id IS NOT NULL OR credited_as IS NOT NULL)
);
CREATE TABLE track_identifiers (
  row_id BIGINT REFERENCES source_rows(row_id), namespace VARCHAR,
  external_id VARCHAR CHECK (length(external_id) > 0),
  track_id BIGINT REFERENCES tracks(track_id),
  match_status VARCHAR NOT NULL CHECK (match_status IN ('confirmed','source_only','ambiguous','unresolved')),
  reason VARCHAR NOT NULL,
  CHECK ((track_id IS NOT NULL) = (match_status IN ('confirmed','source_only'))),
  PRIMARY KEY (row_id, namespace, external_id)
);
```

A track is a specific release placement or an unresolved standalone item. An album is one release. Names, normalized labels and ISRCs are non-unique. Keep composite credits intact unless a source supplies their components. The source row on a catalog object identifies the primary observation. Retain supporting and conflicting rows through the evidence tables below.

Use `daily_unknown` for a raw Daily Tracks ID. Preserve the original value when a typed alias is later established. Distinguish Apple Music catalog, purchased, service-matched and library identifiers. Require explicit cross-namespace evidence such as identifiers co-occurring on a trusted library row. Equal digits alone prove nothing. Preserve conflicting occurrences and leave disputed mappings null. Keep an unresolved track addressable even if it has no recording.

### Library state and curation

```sql
CREATE TABLE library_items (
  item_id BIGINT PRIMARY KEY,
  row_id BIGINT NOT NULL UNIQUE REFERENCES source_rows(row_id),
  item_kind VARCHAR NOT NULL CHECK (item_kind IN ('track','album','artist','import_track')),
  library_ref VARCHAR, catalog_ref VARCHAR, catalog_refs VARCHAR[], match_state VARCHAR, library_state VARCHAR,
  matched_id_count INTEGER CHECK (matched_id_count >= 0),
  track_id BIGINT REFERENCES tracks(track_id),
  artist_id BIGINT REFERENCES artists(artist_id), album_id BIGINT REFERENCES albums(album_id),
  added_at TIMESTAMP, added_day DATE, last_played_at TIMESTAMP,
  release_year INTEGER, file_format VARCHAR, purchased BOOLEAN,
  playlist_only BOOLEAN, compilation BOOLEAN, checked_flag BOOLEAN, favorite BOOLEAN,
  metadata_plays BIGINT CHECK (metadata_plays >= 0),
  metadata_skips BIGINT CHECK (metadata_skips >= 0),
  CHECK (track_id IS NULL OR item_kind IN ('track','import_track')),
  CHECK (album_id IS NULL OR item_kind='album'),
  CHECK (artist_id IS NULL OR item_kind='artist')
);
CREATE TABLE playlists (
  playlist_id BIGINT PRIMARY KEY,
  row_id BIGINT NOT NULL UNIQUE REFERENCES source_rows(row_id),
  playlist_ref VARCHAR, exported_ref VARCHAR, parent_ref VARCHAR, title VARCHAR, container_type VARCHAR, imported BOOLEAN NOT NULL,
  added_at TIMESTAMP, modified_at TIMESTAMP, last_played_at TIMESTAMP,
  favorite BOOLEAN, shared BOOLEAN, collaboration_type VARCHAR, items_available BOOLEAN
);
CREATE TABLE playlist_items (
  row_id BIGINT PRIMARY KEY REFERENCES source_rows(row_id),
  playlist_id BIGINT NOT NULL REFERENCES playlists(playlist_id),
  position INTEGER NOT NULL CHECK (position >= 1),
  item_ref VARCHAR, item_id BIGINT REFERENCES library_items(item_id),
  track_id BIGINT REFERENCES tracks(track_id), match_reason VARCHAR NOT NULL,
  UNIQUE (playlist_id, position)
);
CREATE TABLE favorites (
  row_id BIGINT PRIMARY KEY REFERENCES source_rows(row_id),
  target_ref VARCHAR, track_id BIGINT REFERENCES tracks(track_id),
  artist_id BIGINT REFERENCES artists(artist_id), album_id BIGINT REFERENCES albums(album_id),
  playlist_id BIGINT REFERENCES playlists(playlist_id),
  favorite_type VARCHAR NOT NULL, preference VARCHAR, modified_at TIMESTAMP, modified_day DATE,
  CHECK ((track_id IS NOT NULL)::INT + (artist_id IS NOT NULL)::INT +
         (album_id IS NOT NULL)::INT + (playlist_id IS NOT NULL)::INT <= 1)
);
CREATE TABLE library_transactions (
  row_id BIGINT PRIMARY KEY REFERENCES source_rows(row_id),
  playlist_id BIGINT REFERENCES playlists(playlist_id),
  playlist_ref VARCHAR, transaction_type VARCHAR NOT NULL, occurred_at TIMESTAMP, transaction_day DATE,
  device_model VARCHAR, os_family VARCHAR, os_version VARCHAR
);
CREATE TABLE transaction_items (
  row_id BIGINT PRIMARY KEY REFERENCES source_rows(row_id),
  transaction_id BIGINT NOT NULL REFERENCES library_transactions(row_id),
  operation VARCHAR NOT NULL, position INTEGER NOT NULL CHECK (position >= 1),
  parent_subrow INTEGER NOT NULL CHECK (parent_subrow >= 0),
  item_ref VARCHAR, item_id BIGINT REFERENCES library_items(item_id),
  UNIQUE (transaction_id, parent_subrow, operation, position)
);
```

Validate the typed target against each item kind. Unresolved references are allowed. A playlist occurrence may resolve directly to a track without a saved item. If both paths exist, require agreement. Count repeated items at different positions independently and deduplicate only when computing set overlap. Separate folders, imported rows, playlist-only items and saved items. Neither a reported favorite nor a playlist appearance proves saved membership. Derive growth from transaction children. Library metadata counters never contribute to listening totals.

### Listening facts and day allocation

```sql
CREATE TABLE activity_events (
  event_id BIGINT PRIMARY KEY REFERENCES source_rows(row_id),
  start_utc TIMESTAMP NOT NULL, end_utc TIMESTAMP,
  offset_s INTEGER NOT NULL CHECK (offset_s BETWEEN -50400 AND 50400),
  local_start TIMESTAMP NOT NULL, local_end TIMESTAMP,
  duration_ms BIGINT NOT NULL CHECK (duration_ms > 0),
  event_type VARCHAR, media_type VARCHAR, item_type VARCHAR, end_reason VARCHAR,
  context_type VARCHAR, container_ref VARCHAR, container_title VARCHAR, playlist_ref VARCHAR, playlist_title VARCHAR, device_class VARCHAR,
  shuffle BOOLEAN, autoplay BOOLEAN, crossfade BOOLEAN,
  artist_id BIGINT REFERENCES artists(artist_id), resolved_artist VARCHAR, resolved_genre VARCHAR,
  track_id BIGINT REFERENCES tracks(track_id),
  direct_recording_id BIGINT REFERENCES recordings(recording_id),
  playlist_id BIGINT REFERENCES playlists(playlist_id),
  item_id BIGINT REFERENCES library_items(item_id),
  library_match VARCHAR NOT NULL CHECK (library_match IN
    ('unique','shared','ambiguous','unmatched','unavailable')),
  match_reason VARCHAR NOT NULL,
  CHECK (track_id IS NULL OR direct_recording_id IS NULL),
  CHECK ((library_match = 'unique') = (item_id IS NOT NULL)),
  CHECK ((end_utc IS NULL) = (local_end IS NULL))
);
CREATE TABLE daily_track_counts (
  count_id BIGINT PRIMARY KEY REFERENCES source_rows(row_id),
  source_day DATE NOT NULL, raw_track_id VARCHAR, track_reference VARCHAR,
  reported_hours UTINYINT[], end_reason VARCHAR, source_type VARCHAR,
  plays BIGINT CHECK (plays >= 0), skips BIGINT CHECK (skips >= 0),
  reported_ms BIGINT CHECK (reported_ms >= 0),
  artist_id BIGINT REFERENCES artists(artist_id),
  track_id BIGINT REFERENCES tracks(track_id),
  direct_recording_id BIGINT REFERENCES recordings(recording_id),
  match_reason VARCHAR NOT NULL,
  local_day DATE, day_status VARCHAR NOT NULL CHECK (day_status IN
    ('unique','ambiguous','unmatched','unsupported')),
  day_reason VARCHAR NOT NULL,
  CHECK ((day_status = 'unique') = (local_day IS NOT NULL)),
  CHECK (track_id IS NULL OR direct_recording_id IS NULL),
  CHECK (plays IS NOT NULL OR skips IS NOT NULL OR reported_ms IS NOT NULL)
);
```

Preserve UTC instants and compute both civil timestamps using the recorded offset. Keep missing ends null. Use the original local **start** day and hour for activity duration and the audited source convention for Daily Tracks. Keep undated or invalid source rows in the exclusion audit. Validate each listed hour in 0–23 and retain missing or malformed hour status in the diagnostic reason. Never invent per-hour plays, divide counts across events or derive them from milliseconds.

For a source verified to use UTC end, compare `source_day` and all reported hours against UTC ends of identity-compatible events. Require support for all listed hours. Missing ends, conflicting evidence or an unverified convention cannot silently fall back to UTC start. Allocate a whole counter to a local start day only when all viable matches establish one destination. Keep ambiguous or unsupported counters in the source totals. Store matching event references as evidence. No event-level, album or playlist credit follows from a day match alone.

An event may have a verified recording but unknown release. Use `direct_recording_id` only in that case. Otherwise follow its track. Keep a separately supported artist or album label visible even if the track is unknown. Credit a playlist only from activity context. A shared library match can establish membership without identifying an individual item. Report ambiguous, unmatched and unavailable time separately.

### Verification evidence

```sql
CREATE TABLE field_evidence (
  row_id BIGINT REFERENCES source_rows(row_id), field_name VARCHAR,
  evidence_row BIGINT REFERENCES source_rows(row_id), rule_code VARCHAR,
  direction VARCHAR CHECK (direction IN ('supports','conflicts','missing')),
  selected BOOLEAN NOT NULL, origin VARCHAR NOT NULL,
  external_id VARCHAR NOT NULL DEFAULT '',
  PRIMARY KEY (row_id, field_name, evidence_row, rule_code, direction, external_id),
  CHECK (NOT selected OR direction = 'supports')
);
CREATE TABLE duplicate_candidates (
  left_track BIGINT REFERENCES tracks(track_id), right_track BIGINT REFERENCES tracks(track_id),
  status VARCHAR NOT NULL CHECK (status IN ('confirmed','probable','ambiguous','rejected')),
  reason VARCHAR NOT NULL, duration_delta_ms BIGINT CHECK (duration_delta_ms >= 0),
  PRIMARY KEY (left_track, right_track), CHECK (left_track < right_track)
);
```

Use the primary observation row of a catalog object or the fact row as the evidence subject. Record the exact source field, origin, rule and contributing observation for artist, album, genre, identifier, track, release, recording, membership and date decisions. Preserve individual source references before candidate deduplication. For original values the observation can cite itself as the origin. It cannot serve as independent corroboration. For day matching, cite candidate event rows without duplicating the daily measures.

Keep four decisions separate.

| Decision | Acceptance rule |
| --- | --- |
| Identifier alias | Typed source evidence relates identifiers to the same release track. |
| Recording equivalence | Independently corroborated recording evidence, compatible credits, version and duration, with no conflicts anywhere in the group. |
| Release identity | Require release-specific evidence. A recording appearing on two releases preserves both tracks. |
| Artist identity | Require supported credits or artist IDs. Preserve unresolved display credits independently of entity counts. |

Only confirmed recording links group automatically in the initial implementation. Use exact media lengths across editions. The 1,000 ms compatibility limit applies to independently corroborated ISRC groups and matching positions within one release. A missing ISRC cannot be manufactured from similar labels. Preserve alternate editions and qualifiers. Check every member before joining groups, including conflicts between members connected indirectly. Pair status explains a proposal. The track foreign key alone controls effective recording membership.

### Coverage and reader queries

Materialize one coverage decision per day, measure and date basis across the required input parts (`v_measure_sources`: `daily` for `source/*`, `activity` for `local/activity_ms`, both for `local/{plays,skips,reported_ms}`). Use `source` for the original Daily Tracks day and `local` for activity and allocated counts. Callers query `day_measures(p_first_day, p_last_day)` and `month_coverage(p_first_month, p_last_month)` for arbitrary calendar spans including months with zero rows; `v_day_measures` / `v_month_coverage` cover the loaded span (including adjacent months touched by bounded `v_unallocated_local_days`). Observations yield partial subtotals. An explicit zero remains zero. Distinguish `observed_subtotal`, `unverified_gap`, `outside_observed_range`, `no_observations`, `incomplete_required_sources`, `invalid_coverage_evidence`, `unallocated_local_day`, `unallocated_unbounded`, and `observed_subtotal_with_unallocated`. `coverage.state='complete'` requires a `coverage_evidence` FK with `independent=true`, matching `(basis, measure, first_day..last_day)`, all required `sources.part` shards `'available'`, and no unallocated local impact before emitting `complete` or `0`. (DuckDB 1.1.3 rejects `UPDATE` on PK+FK `coverage` rows; replace rows via `DELETE` + `INSERT`.) Monthly completeness remains false on this export.

Recording-only facts retain explicitly supported artist IDs and inherit only artist and role pairs present on every member track. Keep edition-specific credits on the track. Use `v_fact_artists` as a semi-join to avoid multiplying measures, and `v_artist_credit_multiplicity` to flag `count(DISTINCT artist_id) > 1` as non-additive across artists. All `SUM(BIGINT)` / `COUNT(...)` columns in views and `songs.py` are cast to `BIGINT` (`Int64` in Swift), and `views.sql` is idempotently reinstallable (`CREATE OR REPLACE` + `DELETE FROM coverage WHERE evidence_id IS NULL` + `ON CONFLICT DO NOTHING`).

```sql
CREATE TABLE coverage_evidence (
  evidence_id BIGINT PRIMARY KEY,
  source_id BIGINT REFERENCES sources(source_id),
  origin VARCHAR NOT NULL CHECK (length(trim(origin)) > 0),
  rule_code VARCHAR NOT NULL CHECK (length(trim(rule_code)) > 0),
  basis VARCHAR NOT NULL CHECK (basis IN ('source','local')),
  measure VARCHAR NOT NULL CHECK (measure IN ('plays','skips','reported_ms','activity_ms')),
  first_day DATE NOT NULL,
  last_day DATE NOT NULL,
  independent BOOLEAN NOT NULL CHECK (independent),
  CHECK (basis = 'local' OR measure <> 'activity_ms'),
  CHECK (first_day <= last_day)
);
CREATE TABLE coverage (
  day DATE, basis VARCHAR CHECK (basis IN ('source','local')),
  measure VARCHAR CHECK (measure IN ('plays','skips','reported_ms','activity_ms')),
  CHECK (basis IS NOT NULL AND measure IS NOT NULL AND (basis='local' OR measure<>'activity_ms')),
  state VARCHAR NOT NULL CHECK (state IN ('complete','partial','unknown')),
  reason VARCHAR NOT NULL,
  evidence_id BIGINT REFERENCES coverage_evidence(evidence_id),
  CHECK (state <> 'complete' OR evidence_id IS NOT NULL),
  PRIMARY KEY (day, basis, measure)
);
```

[views.sql](analysis/amstats/storage/views.sql) is the authoritative definition of all **37 v2 views** and **2 table macros** validated by both `import_pipeline.py` (`REQUIRED_V2_TABLES` = 23, `REQUIRED_V2_VIEWS` = 37, `FORBIDDEN_V1_TABLES` = 12) and `SnapshotValidator.swift`:

| Family | Views / macros | Notes |
| --- | --- | --- |
| Core facts & totals | `v_activity`, `v_counts`, `v_song_facts`, `v_local_song_facts`, `v_song_totals`, `v_release_totals`, `v_unallocated`, `v_unattributed` | `v_local_song_facts` includes only activity + uniquely allocated daily counts; `local_day IS NULL` stays in `v_unallocated`. |
| Artists & multiplicity | `v_recording_artists`, `v_fact_artists`, `v_artist_credit_multiplicity`, `v_song_artist_facts`, `v_fact_genres` | `v_fact_genres` is additive global grain (`NULL` genre kept); `v_song_artist_facts` and `v_home_artist_hourly` are non-additive across artists. |
| Library membership | `v_library_membership`, `v_library_track_activity`, `v_library_summary` | `v_library_membership.activity_ms` is strictly `library_match='unique'` (+ `has_shared_activity`); track-grain `v_library_track_activity` exposes `unique_activity_ms`, `shared_activity_ms`, and `matched_activity_ms` without double-counting. |
| Coverage & months | `v_observed`, `v_measure_sources`, `v_unallocated_local_measures`, `v_unallocated_local_days`, `day_measures(first, last)`, `month_coverage(first, last)`, `v_day_measures`, `v_month_coverage`, `v_song_months`, `v_song_activity_months` | Bounds exclude `NULL` measures; bounded unallocated rows (`ambiguous`/`unmatched`) mark `[source_day - (max_span + 1), source_day + 1]` (+ candidate `local_start::DATE`s) partial; `unsupported` rows mark all local days partial (`unallocated_unbounded`). |
| Bounds & through | `v_coverage_bounds`, `v_songs_through` | Replaces v1 date metadata keys and capability flags; `daily_through_day` = `max(source_day)` over partial-counter-eligible `daily_track_counts` (`NULL` when missing), shared with `song_behavior.through`. |
| Home | `v_home_daily_activity`, `v_home_daily_counts`, `v_home_daily_allocated`, `v_home_hourly`, `v_home_artist_hourly`, `v_home_top_playlists`, `v_home_unattributed_summary` | `playlist_key` uses `'id:'` / `'ref:'` so deleted/historical playlists never collapse; `v_home_unattributed_summary` replaces dead `dashboard-report.json`. |
| Calendar & Day Detail | `v_day_detail_events`, `v_day_play_coverage` | `v_day_detail_events` is 1:1 per `activity_events` row (no lossy play join); `v_day_play_coverage` carries `unallocated_*` sums on `'source'` only (`NULL` on `'local'`). |
| Songs & Artwork | `v_songs_catalog`, `v_artwork_catalog_ids` | 1 row per `(recording_id, standalone_track_id)` with coverage states and review flags; `v_artwork_catalog_ids` filters confirmed `apple_music` / `purchased` / `service_matched` IDs. |

`songs.rankings(db, *, first=None, last=None, artist_id=None, measure="activity_ms", basis=None)` returns `{"basis", "measure", "first", "last", "coverage", "unallocated", "rows"}`, rejects date filters without an explicit `basis` (`"source"` or `"local"`), rejects `activity_ms` on `basis="source"`, and propagates per-measure `*_state` and `non_additive_across_artists`. `songs.detail()` adds `totals[*_state]`, `coverage`, `non_additive_across_artists`, and keeps `source` day counts separate from `local` `allocated_*` counts.

The monthly flags describe the entire calendar month in the source. A missing day prevents a full-month claim. Keep attribution completeness separate from counter completeness. Unattributed rows stay in overall totals and an explicit residual, never a synthetic song. A missing song-month row has no implied value. For a selected partial month query the exact requested days.

- Mark all potentially affected local days partial for unallocated contributions. If affected dates cannot be bounded, do not claim complete local coverage. Sum allocated plus unallocated counts by original source day for reconciliation.
- Replace the contiguous range in [HomeCoveragePolicy.swift](macos/Sources/ListeningHistory/Core/HomeCoveragePolicy.swift) with per-measure day states. Compare only corresponding supported days. Carry partial flags through averages, rankings and detail. Do not silently mix source-day and local-day windows.
- Aggregate facts before joining credits or memberships. Filter artists with semi-joins and flag multi-credit totals as non-additive across artists. Use track IDs for release-specific totals. Count saved items played only from distinct unique item matches under one eligibility rule.
- Verify each view preserves the intended grain. Check sum ranges before conversion to Swift Int64. Start with constraint indexes and day-ordered loads. Profile exact-ID lookup, date filtering, all-history rankings and review queries before adding indexes or materialized aggregates.

## Python migration inventory

Paths are relative to `analysis/amstats/`. Each current module appears once. Keep retains a responsibility, adapt preserves algorithms with changed inputs or outputs, rewrite replaces a responsibility, and delete requires verified replacement. Preserve working-tree resolver changes. The classifications describe changes in responsibility.

### Keep

| Modules | Boundary |
| --- | --- |
| `__init__.py`, `_lazy.py`, `common.py`, `eligibility.py` | Package helpers and eligibility rules. Update exports once retired modules disappear. |
| `ingestion/__init__.py`, `ingestion/catalog_metadata.py`, `ingestion/itunes_metadata.py`, `ingestion/music_metadata.py`, `ingestion/segments.py`, `ingestion/timestamps.py` | Keep local metadata parsing, segment algorithms, and shared timestamp parsing (`timestamps.py`). |
| `identity/__init__.py`, `identity/enrichment.py`, `identity/itunes_lookup.py` | Retain optional enrichment tools. No external requests in the import path. |
| `storage/__init__.py`, `storage/duckdb_bulk.py`, `storage/private_io.py`, `storage/event_cache.py` | Reuse bulk loading, private writes and source caches. Invalidate changed formats. Recompute recording links when source evidence or resolver rules change. |
| `storage/duckdb_eras.py`, `storage/duckdb_replay.py` | Preserve optional extension writers. |
| `metrics/__init__.py`, `metrics/history.py`, `metrics/inference.py`, `metrics/statistics_export.py`, `metrics/listening_cycles.py`, `metrics/sessions.py` | Preserve parsing, standalone tools and statistical methods. Do not let them define core attribution. |
| `metrics/cooccurrence.py`, `metrics/diurnal.py`, `metrics/topography.py`, `metrics/weekly_profile.py` | Leave optional analytics outside the core migration. Use shared inputs when connected to app readers. |
| `reports/__init__.py`, `reports/eras.py`, `reports/insights.py`, `reports/local_recovery.py`, `reports/replay.py` | Retain optional and standalone outputs. Test the full profile after staging changes. |
| `discovery/__init__.py`, `discovery/artist_artwork.py`, `discovery/library_artwork.py`, `discovery/playlist_artwork.py`, `discovery/discovery.py`, `discovery/ml_contract.py`, `discovery/ml_data.py`, `discovery/ml_vectors.py` | Keep discovery and artwork separate from identity authority. |
| `validation/__init__.py`, `validation/era_check.py`, `validation/noncatalog_audit.py`, `validation/recording_validation.py`, `validation/replay_reconciliation.py` | Preserve independent checks. Update imports and synthetic fixtures when callers change. |

### Adapt

| Module | Change |
| --- | --- |
| `pipeline_stages.py` | Updated to `SCHEMA_VERSION = 2`; `reconcile` emits `listening.duckdb` only, `songs` installs `views.sql` with `duckdb_writer=None`, and `library_insights` remains the core staged writer. |
| `ingestion/events.py` | Preserve eligibility and parsing; shares timestamp parsing with `ingestion/timestamps.py` (no `events.dashboard` dependency). |
| `ingestion/recording_sources.py` | Retain loaders. Capture original namespaces, row references and independent origin before deduplicating candidate values. |
| `identity/recording_identity.py` | Preserve conservative checks. Expose evidence, conflict reasons and group compatibility without conflating release and recording confidence. |
| `metrics/song_behavior.py` | Migrated to v2 (`#12`): reads resolved DuckDB via `--database`, emits `schemaVersion: 2`, `hoursBasis: "utc_end"`, canonical `recording:<id>`/`track:<id>` keys, paired `attempts`/`mostSkipped`, partial counters matching `v_songs_through.daily_through_day`, and non-circular `v_activity` links (`repeatPlaySegments=0` caveat until `Repeat Play` is stored). |
| `reports/library_extended.py` | Aligns unmatched UA fallback to `"Other"` matching `facts.py`; retains all 7 chart definitions (currently still fed raw export dicts behind `write_library` / `write_library_extended`). |
| `storage/export_cache.py` | Invalidate changed stage formats; `library_insights` still reuses cache entries while `reconcile`/`songs` build fresh v2 DBs. |
| `storage/staged_reports.py` | Updated schema guard to require `metadata.schema_version == '2'` (rejects `'1'`). |
| `validation/privacy_check.py` | Covers new writers and private audit destinations. |

### Rewrite (core pipeline done; legacy standalone callers pending retirement)

| Module | Current status |
| --- | --- |
| `import_pipeline.py` | Cut over to v2: accepts `--snapshot-id <UUID>`, builds atomically into `.listening-<hex>.duckdb` (`facts.build` -> `songs.install` -> `library_insights` -> optional `song_behavior --database`), validates 23 tables / 37 views / 12 forbidden v1 objects, chmods `0600`, and replaces `listening.duckdb`. |
| `ingestion/library.py` | Keep readers, canonical ID parsing and normalization. |
| `storage/demo.py` | Cut over to v2: invokes `song_behavior --database listening.duckdb` and reads v2 tables only in `summarize_outputs()`. |
| `identity/song_catalog.py` | Retained for standalone/legacy tests; keeps `metadataSource` as all ID-linked candidate sources (`test_song_catalog_identity`). |
| `metrics/song_explorer.py`, `identity/reconcile.py`, `reports/dashboard.py`, `storage/duckdb_snapshot.py` | **Legacy standalone callers — no longer called by `import_pipeline.py`.** Retire once remaining standalone CLIs and legacy unit tests are removed. |
| `reports/library_insights.py` | Still feeds `duckdb_library.write_library` for staged Library Extended tables; core membership and matched activity live in SQL views. |
| `validation/identity_audit.py` | Reads v2 facts, placement and recording evidence, local projections, source coverage and report views. Compares input coordinates within the same export. |

### Library Extended ownership

Retain `storage/duckdb_library.py` and `storage/duckdb_library_details.py` as the sole Library Extended Python-computed staged-table writer pair (no deletion). Core membership and activity live in `v_library_membership` and `v_library_track_activity`; all 7 extended chart families (historical playlist reconstruction, edit deltas, overlap matrices, age distributions, purge months, genre ratios, device timelines) are written by `duckdb_library.write_library` / `write_library_extended` (delegating to `duckdb_library_details`) — never live Swift reconstruction.

### Legacy v1 retirement list

| Module | Remaining callers / removal gate |
| --- | --- |
| `identity/reconcile_dashboard.py` | `reconcile.py`, `identity/__init__.py`, `test_reconcile_dashboard.py`, `test_amstats_package.py`. |
| `storage/duckdb_songs.py` | `song_explorer.py`, `test_duckdb_songs.py`, `test_staged_songs.py`, `test_duckdb_snapshot.py`. |
| `storage/duckdb_snapshot.py` | `reconcile.py`, `dashboard.py`, `test_duckdb_snapshot.py`, `test_duckdb_day_detail.py`. |
| `identity/reconcile.py`, `metrics/song_explorer.py`, `reports/dashboard.py` | Check CLI, enrichment, topography, recovery, privacy and audit dependencies before retirement. The core import uses `facts.py`, `songs.py` and `views.sql`. |

Before deleting any module, remove its imports, lazy exports, cache dependencies and script references, and migrate or retire its legacy tests.

### New files by phase

| Phase | Proposed files | Responsibility |
| --- | --- | --- |
| 1 | `validation/identity_audit.py` | Aggregate coverage, source contracts, timestamp diagnostics and private comparisons. |
| 2 | `storage/schema.sql`, `storage/facts.py`, `ingestion/daily_tracks.py` | Packaged core DDL, batched facts and one Daily Tracks parser. |
| 3 | `identity/groups.py`, `identity/attribution.py`, `validation/snapshot.py` | Recording groups, effective foreign keys, field evidence, day allocation and build checks. |
| 4 | `storage/views.sql`, `storage/songs.py`, `validation/song_audit.py` | Shared projections, song detail, completeness, private reconciliation and timings. |
| 6 | `identity/groups.py`, `identity/attribution.py`, `validation/snapshot.py` | Automatic edition matching, independent attribution and build-time safeguards. |

## Publication and integration

Python owns the unpublished database file. Swift owns generation identity, manifest creation and the atomic pointer swap. [ImportService.swift](macos/Sources/ListeningHistory/Import/ImportService.swift) passes the generation UUID and available supplements to Python. Python validates, checkpoints and closes before returning. [SnapshotGeneration.swift](macos/Sources/ListeningHistory/Import/SnapshotGeneration.swift) retains sole ownership of publishing immutable `snapshots/<UUID>/` and atomically replacing `current.json`.

- [x] Updated database schema checks and dependencies in `SnapshotValidator`, `ImportService`, `SnapshotGeneration`, `SnapshotResolver`, the read-only handle cache, and all required readers together (`7a88dfbb`). Manifest version remains `3`; `v_songs_through.daily_through_day` replaces the legacy Songs coverage lookup; `schema_version` is `'2'`. No compatibility readers or read-time validation loops were added.
- [x] Added failing-before-fix synthetic regressions for repeated input positions, valid repeated plays, missing source fields, bridge availability, conflicting IDs, independent evidence, distinct releases, transitive conflicts, duplicate credits, `coverage_evidence`, required `sources.part` shards, and shared library-match activity.
- [x] Covered UTC midnight, hour boundaries, travel, missing/inverted ends, daylight saving changes, multi-hour rows, ambiguous date allocations, partial counters, internal coverage gaps, covered zero, outside-range months, explicit basis separation, and exact conservation.
- [ ] Re-verify `ImportRevealTests.testReadyWindowGrowsToDashboardWithoutResizingCharts` on an unlocked display (currently blocked by `IOConsoleLocked: true`; 400/401 full `swift test` pass). Keep external lookups disabled and personal audit results outside Git.
