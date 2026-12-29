# Import, song identity and duplicate review

**Next step — validate report parity before the Swift cutover.** The isolated v2 song query and coverage checks passed. Keep the published generation unchanged. Independent duplicate accuracy review and the extended Library migration remain open.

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

Use `--input` and `--database` to select another matching extracted export and v1 snapshot. Omit `--compare` to skip the isolated import. The owner-only aggregate report at `analysis/local/identity-audit.json` is replaced on each run. The comparison uses the existing offline iTunes cache if present, disables stage caches and omits the temporary Music bridge. The published database does not establish which supplements were present originally.

| Input and grain | Contract supported by this audit |
| --- | --- |
| Play Activity event | Eligible audio play ends contribute positive listening milliseconds on the local start date. Interpret timestamps as UTC and offset as seconds. Media duration is a separate field. A missing end cannot support end-time matching. |
| Daily Tracks source row | Keep integer plays, skips and reported milliseconds independently. Interpret YYYYMMDD and the list of 0–23 hours as UTC end evidence for this export. Require uniqueness on both sides **before** excluding multi-hour rows from the timing diagnostic. Preserve the unlabeled track ID separately from Track Reference. |
| Library track and imported track | Keep media length in milliseconds, Apple Music and purchase IDs distinct. Imported matched IDs require service match and library-state checks. Conflicting observations exist. Record missing keys, blank values and N/A separately from zero. |
| Artist and album rows | Use Artist Name and Title respectively. Keep local Artist Identifier and Album ID separate from their catalog identifier lists. |
| Playlist and imported playlist rows | Preserve ordered item references including repeats. Imported playlist IDs and track counts alone do not establish membership. |
| Library transaction and favorite rows | Dates describe curation history only. Keep transaction type, child references and favorite type independent of play counts. |

**Baseline decisions.** Songs conserved the eligible source counters. Home excluded ambiguous and unsplit keys. Day Detail lost unmatched counters and repeated others. Home and Day Detail both conserved activity time. The isolated import retained the main totals but changed some attribution and detail counters. The cause remains unresolved without identical optional inputs.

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

The phase 2 control leaves resolved entities, links, local count allocation and coverage empty or pending. Phase 3 runs between flushing the batches and copying the constrained tables in `Stage.finish`. Phase 2 establishes conservation only. It cannot establish match accuracy.

**Input contracts checked against the export.** Album rows use `Album ID` and transaction children use `Album Identifier`. Album observations use `album` and `album_key`. Preserve scalar or array artist and album catalog identifiers in `catalog_refs`, projecting a scalar only for one distinct value. Keep internal agents as the fixed Internal category. Retain approved container references and titles separately from playlist context. Container Details here lacks a joinable ID. Never convert a container name match into a playlist link. Rows with no valid daily measures are invalid in both audits.

**Evidence-only sources.** The phase 4 build registers Track Play History, Recently Played Tracks, album Container Details, an optional local MusicLibraryBridge snapshot and the offline US iTunes cache. Each gets a source with availability and `date_rule='evidence_only'`. CSV ordinals are input positions. JSON ordinals identify validated adapter outputs before deduplication. Reconcile one observation per included evidence position and zero listening or membership facts. Preserve available identifiers in separate namespaces. Evidence is inspectable through its source row. These adapters do not promote links automatically. Require a tested independent rule before selecting their fields for attribution. Never feed a Daily Tracks recovery back into activity matching. Phase 1 label-based date shares are optimistic diagnostics because v1 can contain such recoveries.

### 3. Resolve each relationship once

- [x] Resolve local identifier namespaces, artists, release tracks and credits. Resolve recording groups separately. Link facts and library membership, evaluate day candidates and persist effective links and reasons.
- [x] Finalize accepted relationships in staging. Insert the resolved rows once into the constrained tables in dependency order. Reconcile staging against the final tables by source reference before discarding staging.
- [x] Validate group-wide compatibility, conflict handling and source independence. Keep field-level provenance and unresolved observations available for inspection. Retain the current conservative automatic grouping threshold until reviewed evidence supports a change.

**Gate** — each accepted link has evidence. Changing a recording group leaves source quantities and release membership unchanged. Alternative matches cannot multiply a fact.

#### Phase 3 verification

```sh
env UV_OFFLINE=1 PYTHONPATH=analysis uv run --project analysis --frozen python -m amstats.storage.facts --compare --resolve --utc-end
```

Use the UTC end option only for the export convention verified in phase 1. Omitting it leaves local counts unsupported. The temporary build runs [groups.py](analysis/amstats/identity/groups.py), [attribution.py](analysis/amstats/identity/attribution.py) and [snapshot.py](analysis/amstats/validation/snapshot.py). It writes aggregates to owner-only `analysis/local/resolution-audit.json`. Omit `--resolve` and `--utc-end` to reproduce the phase 2 control.

| Decision | Implemented rule and remaining uncertainty |
| --- | --- |
| Placement | Connect library aliases within typed namespaces. Check the entire component for consistent release metadata before collapsing aliases. Preserve original observations. Quarantine disputed identifiers. Assign the unique library artist matching an intact credit. A library album requires a unique exact title and consistent credit across its tracks. These local assignments still need independent review for namesakes. |
| Recording | Each placement requires a single service match in added state, consistent IDs, exact artist, title and release corroboration and a valid ISRC. Check all contributing lengths, including secondary aliases, against the full one-second range. Block conflicting versions and ISRC collisions. Different editions retain their release tracks. |
| Duplicate review | Show same-credit title candidates even when only Daily Tracks identifies one side. Edition words explain possible deluxe, single, reissue and anniversary pairs. They never authorize a merge. Label-only pairs stay ambiguous. Report pair counts separately from recording groups and listening quantities. |
| Activity | Match title and album to library rows with compatible observed artist and media duration. Multiple possible tracks may support a shared recording or credit. A library item match alone does not prove saved status. Preserve playlist-only and missing flags. Keep historical playlist positions separate from current membership. |
| Daily Tracks | A raw ID must agree across matching catalog or purchase namespaces and have independent matching artist and title to link to a library track. Retain unknown IDs as source-only tracks. Keep disputed IDs unlinked. Never use a daily-derived artist to corroborate activity. |
| Local day | Require a resolved placement on every reported UTC end hour. Alternative compatible events can veto a unique day. Allocate the entire source row once or retain it in the unallocated balance. This stricter rule yields less coverage than the exploratory label-based estimate. |
| Integrity | Compare each constrained copy with staging. Validate selected evidence, pair consistency, namespace conflicts and playlist paths. Regression tests vary ISRC support while holding release placements and listening quantities constant. |

The isolated comparison conserved the phase 1 quantities. All current playlist positions linked on this export. Most plausible edition pairs lacked independent evidence for automatic grouping. The private report measures linkage coverage. Precision and recall still require independent review. Keep the thresholds unchanged while building the first song query.

**Conflict policy.** Evaluate the full ISRC bucket with every placement alias and import observation before assigning any group. A placement with multiple corroborated ISRCs invalidates every touching bucket. Incompatible titles, credits, versions or a duration range above 1,000 ms leave the bucket standalone and ambiguous. Compare all within-bucket pairs for review. Never accept a greedy prefix. The result is independent of input order apart from generation-local keys.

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

- [ ] Finish report parity before cutover. Use SQL views for Home, Calendar, song detail, rankings and simple membership. Keep Library Extended as Python-computed staged tables sourced from v2. Preserve the existing chart definitions for historical playlist reconstruction, edit deltas, overlap matrices, age distributions, purge months, genre ratios and device timelines. Benchmark and compare each family before retiring its old writer. Do not move reconstruction to live Swift queries.

### 5. Switch Swift and publication together

- [ ] Switch `ArtworkCatalogIndex.swift` to typed accepted Apple Music, purchased and service-matched IDs from tracks and track identifiers. Preserve offline cache fallback. Derive playlist artwork keys from the title with `ArtworkKeyHasher` and test parity against `playlist_artwork.py`. Cast flags in STRUCT results to INTEGER for duckdb-swift 1.1.3.
- [ ] Change `ImportService.swift` checks for songs_metadata, songs_catalog, songs_monthly, library_summary, library_playlist_summary and library_listening_summary alongside `SnapshotGeneration.swift`, `staged_reports.py` and all readers. Use the same last eligible Daily Tracks source day for song_behavior.through and Songs, including null when missing. Update the database schema stamp together.
- [ ] Update Songs and Music Detail first in development, then Home, scoped browsing, Calendar, Day Detail and Library. Switch schema acceptance only when all required readers, demo data, validators and progress stages are ready.
- [ ] Replace Swift recording regrouping, label joins and contiguous coverage assumptions. Preserve navigation, optional profiles, cancellation and atomic publication. Retire old writers only after their callers migrate.

**Gate** — open a new generation with database-only core data. A cancelled or failed import leaves the previous pointer untouched. Run the integration checks below.

### 6. Add manual corrections after measuring residual errors

- [ ] Prioritize remaining confirmed mistakes and high-impact ambiguous groups. Offer a comparison of source fields, conflicts, versions, releases, affected members and projected totals. Support group, separate, split, skip and undo. Preserve original releases.
- [ ] Design durable storage in this phase. Scope edits to an explicit library, never an export path or snapshot ID alone. Anchor every member to stable namespaced references and expected evidence. Disable persistent changes without a durable anchor. Activity-only rows without stable external IDs remain review-only. Never persist edits against a composite title, time or duration.
- [ ] Keep revisions outside immutable snapshots. Apply decisions separately from machine confidence. Replay all members together, defer missing or contradictory anchors, and enforce separation across transitive groups. Make retries idempotent. Undo recomputes remaining constraints. Include correction removal in local data controls.
- [ ] Preview against the current generation and decision revision. Rebuild through the same staging and Swift publication path. Show pending or failed edits without mixing generations. Never write to Apple Music.

**Gate** — a reviewed merge and split survive reordered reimports. Stale anchors cannot silently apply to another item. Undo and interrupted publication preserve original facts. No second database or review UI is required for phases 1–5.

## Where identity lives today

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
  added_at TIMESTAMPTZ, added_day DATE, last_played_at TIMESTAMPTZ,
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
  added_at TIMESTAMPTZ, modified_at TIMESTAMPTZ, last_played_at TIMESTAMPTZ,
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
  favorite_type VARCHAR NOT NULL, preference VARCHAR, modified_at TIMESTAMPTZ, modified_day DATE,
  CHECK ((track_id IS NOT NULL)::INT + (artist_id IS NOT NULL)::INT +
         (album_id IS NOT NULL)::INT + (playlist_id IS NOT NULL)::INT <= 1)
);
CREATE TABLE library_transactions (
  row_id BIGINT PRIMARY KEY REFERENCES source_rows(row_id),
  playlist_id BIGINT REFERENCES playlists(playlist_id),
  playlist_ref VARCHAR, transaction_type VARCHAR NOT NULL, occurred_at TIMESTAMPTZ, transaction_day DATE,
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
  start_utc TIMESTAMPTZ NOT NULL, end_utc TIMESTAMPTZ,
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
  PRIMARY KEY (row_id, field_name, evidence_row, rule_code, direction),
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

Only confirmed recording links group automatically in the initial implementation. Keep the current 1,000 ms tolerance for known media lengths. A missing ISRC cannot be manufactured from similar labels. Preserve alternate editions and qualifiers. Check every member before joining groups, including conflicts between members connected indirectly. Pair status explains a proposal. The track foreign key alone controls effective recording membership.

### Coverage and reader queries

Materialize one coverage decision per day, measure and date basis across the required input parts. Use `source` for the original Daily Tracks day and `local` for activity and allocated counts. Emit the entire requested calendar range including holes. Unknown coverage remains unknown even between two observed dates. This export supplies no independent day-completeness guarantee. Observations yield partial subtotals. An explicit zero remains zero. Distinguish unverified internal gaps, dates outside observed bounds and entirely unavailable measures. Only independent evidence of complete reporting for the day and measure may authorize a silent zero. Monthly completeness therefore remains false on this export. Show observed, unknown and gap days from `v_month_coverage` alongside totals. Unknown days include calendar days beyond the loaded span.

Recording-only facts retain explicitly supported artist IDs and inherit only artist and role pairs present on every member track. Keep edition-specific credits on the track. Use `v_fact_artists` as a semi-join to avoid multiplying measures.

```sql
CREATE TABLE coverage (
  day DATE, basis VARCHAR CHECK (basis IN ('source','local')),
  measure VARCHAR CHECK (measure IN ('plays','skips','reported_ms','activity_ms')),
  CHECK (basis IS NOT NULL AND measure IS NOT NULL AND (basis='local' OR measure<>'activity_ms')),
  state VARCHAR NOT NULL CHECK (state IN ('complete','partial','unknown')),
  reason VARCHAR NOT NULL, PRIMARY KEY (day, basis, measure)
);
CREATE VIEW v_activity AS
SELECT a.*, a.local_start::DATE AS local_day, t.album_id,
       coalesce(t.recording_id, a.direct_recording_id) AS recording_id
FROM activity_events a LEFT JOIN tracks t ON t.track_id = a.track_id;
CREATE VIEW v_counts AS
SELECT d.*, t.album_id, coalesce(t.recording_id, d.direct_recording_id) AS recording_id
FROM daily_track_counts d LEFT JOIN tracks t ON t.track_id = d.track_id;

-- Exactly one row per contributing observation. The two day bases stay separate.
CREATE VIEW v_song_facts AS
SELECT event_id AS row_id, track_id, recording_id,
       CASE WHEN recording_id IS NULL THEN track_id END AS standalone_track_id,
       artist_id, local_day AS day, 'local' AS basis, duration_ms AS activity_ms,
       NULL::BIGINT AS plays, NULL::BIGINT AS skips, NULL::BIGINT AS reported_ms,
       NULL::VARCHAR AS day_status, match_reason
FROM v_activity
UNION ALL
SELECT count_id, track_id, recording_id,
       CASE WHEN recording_id IS NULL THEN track_id END,
       artist_id, source_day, 'source', NULL, plays, skips, reported_ms, day_status, match_reason
FROM v_counts;

CREATE VIEW v_song_totals AS
SELECT recording_id, standalone_track_id, sum(plays) AS plays, sum(skips) AS skips,
       sum(reported_ms) AS reported_ms, sum(activity_ms) AS activity_ms
FROM v_song_facts WHERE recording_id IS NOT NULL OR standalone_track_id IS NOT NULL
GROUP BY recording_id, standalone_track_id;

CREATE VIEW v_release_totals AS
SELECT track_id, sum(plays) AS plays, sum(skips) AS skips, sum(reported_ms) AS reported_ms,
       sum(activity_ms) AS activity_ms
FROM v_song_facts WHERE track_id IS NOT NULL GROUP BY track_id;

CREATE VIEW v_library_membership AS
SELECT i.item_id, i.track_id, i.added_day,
       CASE WHEN i.playlist_only THEN 'playlist_only'
            WHEN NOT i.playlist_only THEN 'saved' ELSE 'unknown' END AS membership,
       a.activity_ms
FROM library_items i LEFT JOIN (
  SELECT item_id, sum(duration_ms) AS activity_ms FROM activity_events
  WHERE library_match='unique' GROUP BY item_id
) a USING(item_id) WHERE i.item_kind='track';

CREATE VIEW v_observed AS
WITH observations_by_day AS (
  SELECT local_start::DATE AS day, 'local' AS basis, 'activity_ms' AS measure,
         duration_ms AS amount FROM activity_events
  UNION ALL
  SELECT source_day, 'source', 'plays', plays FROM daily_track_counts
  UNION ALL
  SELECT source_day, 'source', 'skips', skips FROM daily_track_counts
  UNION ALL
  SELECT source_day, 'source', 'reported_ms', reported_ms FROM daily_track_counts
  UNION ALL
  SELECT local_day, 'local', 'plays', plays FROM daily_track_counts WHERE local_day IS NOT NULL
  UNION ALL
  SELECT local_day, 'local', 'skips', skips FROM daily_track_counts WHERE local_day IS NOT NULL
  UNION ALL
  SELECT local_day, 'local', 'reported_ms', reported_ms FROM daily_track_counts WHERE local_day IS NOT NULL
)
SELECT * FROM observations_by_day;

-- An observation proves a subtotal only. No export source currently certifies silence.
INSERT INTO coverage
WITH bounds AS (
  SELECT basis, measure, min(day) AS lo, max(day) AS hi FROM v_observed GROUP BY ALL
), span AS (
  SELECT unnest(generate_series(min(day),max(day),INTERVAL 1 DAY))::DATE AS day FROM v_observed
), pairs(basis,measure) AS (VALUES ('source','plays'),('source','skips'),('source','reported_ms'),
  ('local','plays'),('local','skips'),('local','reported_ms'),('local','activity_ms')),
seen AS (SELECT DISTINCT day,basis,measure FROM v_observed)
SELECT day,basis,measure,CASE WHEN seen.day IS NOT NULL THEN 'partial' ELSE 'unknown' END,
  CASE WHEN seen.day IS NOT NULL THEN 'observed_subtotal'
       WHEN lo IS NULL THEN 'no_observations'
       WHEN day BETWEEN lo AND hi THEN 'unverified_gap' ELSE 'outside_observed_range' END
FROM span CROSS JOIN pairs LEFT JOIN bounds USING(basis,measure)
LEFT JOIN seen USING(day,basis,measure);

CREATE VIEW v_day_measures AS
WITH totals AS (
  SELECT day, basis, measure, sum(amount) AS subtotal,
         count(*) - count(amount) AS missing
  FROM v_observed GROUP BY day, basis, measure
)
SELECT day, basis, measure,
       CASE WHEN c.state = 'complete' AND t.missing IS NULL THEN 0
            ELSE t.subtotal END AS amount,
       CASE WHEN t.missing > 0 THEN 'partial'
            WHEN t.subtotal IS NOT NULL AND coalesce(c.state,'unknown') = 'unknown'
              THEN 'partial'
            ELSE coalesce(c.state,'unknown') END AS state,
       c.reason
FROM coverage c FULL JOIN totals t USING (day, basis, measure);
CREATE VIEW v_unallocated AS
SELECT count_id, source_day, day_status, day_reason, plays, skips, reported_ms
FROM v_counts WHERE local_day IS NULL;
CREATE VIEW v_month_coverage AS
SELECT date_trunc('month',day)::DATE AS month_start, basis, measure,
       count(amount) AS observed_days,
       day(last_day(min(day))) - count(*) FILTER (WHERE state <> 'unknown') AS unknown_days,
       count(*) FILTER (WHERE reason='unverified_gap') AS gap_days,
       count(*) FILTER (WHERE state='complete') = day(last_day(min(day))) AS complete
FROM v_day_measures GROUP BY 1,2,3;

CREATE VIEW v_song_months AS
WITH scope AS (
  SELECT * FROM v_month_coverage WHERE basis='source'
), monthly AS (
  SELECT date_trunc('month',source_day)::DATE AS month_start, recording_id,
         CASE WHEN recording_id IS NULL THEN track_id END AS standalone_track_id,
         sum(plays) AS plays, sum(skips) AS skips, sum(reported_ms) AS reported_ms
  FROM v_counts WHERE recording_id IS NOT NULL OR track_id IS NOT NULL
  GROUP BY 1, 2, 3
), unresolved AS (
  SELECT DISTINCT date_trunc('month',source_day)::DATE AS month_start
  FROM v_counts WHERE recording_id IS NULL AND track_id IS NULL
)
SELECT m.*, coalesce(p.complete,false) AS plays_complete,
       coalesce(s.complete,false) AS skips_complete,
       coalesce(r.complete,false) AS reported_ms_complete,
       u.month_start IS NULL AS attribution_complete
FROM monthly m
LEFT JOIN scope p ON m.month_start = p.month_start AND p.measure = 'plays'
LEFT JOIN scope s ON m.month_start = s.month_start AND s.measure = 'skips'
LEFT JOIN scope r ON m.month_start = r.month_start AND r.measure = 'reported_ms'
LEFT JOIN unresolved u ON m.month_start = u.month_start;

CREATE VIEW v_song_activity_months AS
SELECT date_trunc('month',day)::DATE AS month_start, recording_id, standalone_track_id,
       sum(activity_ms) AS activity_ms
FROM v_song_facts WHERE basis='local' AND (recording_id IS NOT NULL OR standalone_track_id IS NOT NULL)
GROUP BY ALL;

-- Only credits independently present on every placement apply without a release.
CREATE VIEW v_recording_artists AS
SELECT t.recording_id,c.artist_id,c.credit_role
FROM tracks t JOIN track_artists c USING(track_id)
WHERE t.recording_id IS NOT NULL AND c.artist_id IS NOT NULL
GROUP BY t.recording_id,c.artist_id,c.credit_role
HAVING count(DISTINCT t.track_id)=(SELECT count(*) FROM tracks x WHERE x.recording_id=t.recording_id);

CREATE VIEW v_fact_artists AS
SELECT row_id,artist_id FROM v_song_facts WHERE artist_id IS NOT NULL
UNION
SELECT f.row_id,c.artist_id FROM v_song_facts f JOIN track_artists c USING(track_id)
WHERE c.artist_id IS NOT NULL
UNION
SELECT f.row_id,c.artist_id FROM v_song_facts f JOIN v_recording_artists c USING(recording_id)
WHERE f.track_id IS NULL;

CREATE VIEW v_unattributed AS
SELECT basis,day,match_reason,sum(plays) AS plays,sum(skips) AS skips,
       sum(reported_ms) AS reported_ms,sum(activity_ms) AS activity_ms
FROM v_song_facts WHERE track_id IS NULL AND recording_id IS NULL GROUP BY ALL;
```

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
| `ingestion/__init__.py`, `ingestion/catalog_metadata.py`, `ingestion/itunes_metadata.py`, `ingestion/music_metadata.py`, `ingestion/segments.py` | Keep local metadata parsing and segment algorithms. |
| `identity/__init__.py`, `identity/enrichment.py`, `identity/itunes_lookup.py` | Retain optional enrichment tools. No external requests in the import path. |
| `storage/__init__.py`, `storage/duckdb_bulk.py`, `storage/private_io.py`, `storage/event_cache.py` | Reuse bulk loading, private writes and source caches. Invalidate changed formats. Never cache effective links independently of decision revision. |
| `storage/duckdb_eras.py`, `storage/duckdb_replay.py` | Preserve optional extension writers. |
| `metrics/__init__.py`, `metrics/history.py`, `metrics/inference.py`, `metrics/statistics_export.py`, `metrics/listening_cycles.py`, `metrics/sessions.py` | Preserve parsing, standalone tools and statistical methods. Do not let them define core attribution. |
| `metrics/cooccurrence.py`, `metrics/diurnal.py`, `metrics/topography.py`, `metrics/weekly_profile.py` | Leave optional analytics outside the core migration. Use shared inputs when connected to app readers. |
| `reports/__init__.py`, `reports/eras.py`, `reports/insights.py`, `reports/local_recovery.py`, `reports/replay.py` | Retain optional and standalone outputs. Test the full profile after staging changes. |
| `discovery/__init__.py`, `discovery/artist_artwork.py`, `discovery/library_artwork.py`, `discovery/playlist_artwork.py`, `discovery/discovery.py`, `discovery/ml_contract.py`, `discovery/ml_data.py`, `discovery/ml_vectors.py` | Keep discovery and artwork separate from identity authority. |
| `validation/__init__.py`, `validation/era_check.py`, `validation/noncatalog_audit.py`, `validation/recording_validation.py`, `validation/replay_reconciliation.py` | Preserve independent checks. Update imports and synthetic fixtures when callers change. |

### Adapt

| Module | Change |
| --- | --- |
| `pipeline_stages.py` | Keep the registry and optional profiles. Coordinate dependencies, stage IDs and progress with Swift. |
| `ingestion/events.py` | Preserve eligibility and parsing. Emit source references, both instants, offset, context and approved labels before reducing observations to analytics keys. |
| `ingestion/recording_sources.py` | Retain loaders. Capture original namespaces, row references and independent origin before deduplicating candidate values. |
| `identity/recording_identity.py` | Preserve conservative checks. Expose evidence, conflict reasons and group compatibility without conflating release and recording confidence. |
| `metrics/song_behavior.py` | Read the shared daily fields. Revisit the local-hour assumption and keep multi-hour observations distinct from counts. |
| `reports/library_extended.py` | Preserve device parsing and chart definitions. Consume shared transaction and membership queries. Remove the second activity matcher. |
| `storage/export_cache.py` | Invalidate changed stage formats. Scope derived results to the active rules and optional sources, or bypass caching. |
| `storage/staged_reports.py` | Update the schema guard. Retain staging for optional extensions only. |
| `validation/privacy_check.py` | Cover new writers and private audit destinations. |

### Rewrite

| Module | Retain and change |
| --- | --- |
| `import_pipeline.py` | Keep preflight, extraction, cancellation and progress. Return a validated staged database to Swift. Replace report dispatch for core stages with one ordered database build. |
| `ingestion/library.py` | Keep readers, canonical ID parsing and normalization. Emit saved items, credits, playlist occurrences, transactions and favorites once. |
| `metrics/song_explorer.py` | Extract the Daily Tracks parser into ingestion. Retain a thin query/export entry point. Remove description-based row loss and independent monthly aggregation. |
| `identity/song_catalog.py` | Keep namespace-aware matching and corroboration. Emit candidates and field evidence instead of mutating a Songs report. |
| `identity/reconcile.py` | Coordinate matching, group constraints and field evidence. Remove dashboard ownership and report-specific cache dependencies. |
| `storage/duckdb_snapshot.py` | Own connection lifetime and staged database finalization. Delegate DDL, fact loads, views and build checks. Remove feature-specific CSV parsing. |
| `reports/dashboard.py` | Retain source parsing helpers until moved. Query shared facts and coverage. Remove daily counter replication and duplicate normalization. |
| `reports/library_insights.py` | Keep eligibility and source-specific interpretation. Query saved membership and shared activity attribution once. |
| `storage/demo.py` | Generate synthetic source facts and pass them through the same schema, resolution and views as a normal import. |

### Delete after replacement

| Module | Replacement and removal gate |
| --- | --- |
| `identity/reconcile_dashboard.py` | Move observed-field precedence and provenance to shared projections. Migrate the optional dashboard export CLI and package exports first. |
| `storage/duckdb_songs.py` | Replace report insertion with track, link and daily fact loads. Switch SongsDatabaseReader and remove staged song writer calls. |
| `storage/duckdb_library_details.py` | Replace ranked report table writes with library queries. Migrate detail readers and remove the parent writer dependency first. |
| `storage/duckdb_library.py` | Remove after LibraryDatabaseReader and demo data consume shared relations. Drop the staged library callback. |

Before deleting any module, remove its imports, lazy exports, cache dependencies and script references. Move its behavior tests to the successor before retiring obsolete serialization fixtures. Verify the optional profile too. Keep the current pipeline usable until the coordinated schema switch.

### New files by phase

| Phase | Proposed files | Responsibility |
| --- | --- | --- |
| 1 | `validation/identity_audit.py` | Aggregate coverage, source contracts, timestamp diagnostics and private comparisons. |
| 2 | `storage/schema.sql`, `storage/facts.py`, `ingestion/daily_tracks.py` | Packaged core DDL, batched facts and one Daily Tracks parser. |
| 3 | `identity/groups.py`, `identity/attribution.py`, `validation/snapshot.py` | Recording groups, effective foreign keys, field evidence, day allocation and build checks. |
| 4 | `storage/views.sql`, `storage/songs.py`, `validation/song_audit.py` | Shared projections, song detail, completeness, private reconciliation and timings. |
| 6 | `identity/decisions.py` | Decision replay and constraints once the review needs are measured. |

## Publication and integration

Python owns the unpublished database file. Swift owns generation identity, manifest creation and the atomic pointer swap. [ImportService.swift](macos/Sources/ListeningHistory/Import/ImportService.swift) passes the generation UUID and available supplements to Python. Python validates, checkpoints and closes before returning. [SnapshotGeneration.swift](macos/Sources/ListeningHistory/Import/SnapshotGeneration.swift) retains sole ownership of publishing immutable `snapshots/<UUID>/` and atomically replacing `current.json`.

- [ ] Update database schema checks and dependencies in SnapshotValidator, ImportService, SnapshotGeneration, the read-only handle cache and all required readers together. Keep manifest version 3. Replace the Songs coverage lookup and database schema stamp. Do not introduce compatibility readers or new read-time validation loops.
- [ ] Begin each behavior change with a failing synthetic regression. Cover repeated input positions, valid repeated plays, missing source fields, bridge availability, conflicting IDs, independent evidence, distinct releases, transitive conflicts and duplicate credits.
- [ ] Cover UTC midnight, hour boundaries, travel, missing ends, daylight saving changes, multi-hour rows, ambiguous date allocations, partial counters, internal coverage gaps, covered zero and exact conservation. Test unknown identities, repeated playlist positions, direct recording attribution without a release and release-specific totals.
- [ ] Run focused offline Python and Swift tests. Keep UI checks to review, navigation and smoke behavior. Verify demo and optional profiles, cancellation and failed publication. Run `just privacy` and one `just check` at the integration gate. Keep external lookups disabled and personal audit results outside Git.
