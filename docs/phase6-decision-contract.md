# Phase 6 Decision Storage and Replay Contract

Status: Design proposal for GitHub issue #3 (ready for T9 integration into `PLAN.md`).
Scope: Manual identity corrections (`group`, `separate`, `split`, `skip`, `undo`) applied during staging and rebuild. Phases 1–5 remain unchanged and require no decision file, second database, or review UI.

## Design principles and repo constraints

- **No Apple Music writes:** All operations read local exports and write only to the app's configured private data root (default `analysis/local/`).
- **No second database:** Durable decisions live in an owner-only atomic JSON document outside immutable `snapshots/<UUID>/` directories. No SQLite file or secondary DuckDB file is added.
- **Immutable snapshots:** Replay never mutates a published `snapshots/<UUID>/listening.duckdb` or `manifest.json`. Applying or reverting corrections always builds a new generation via `ImportService.runPipeline` and swaps `current.json` atomically via `SnapshotGeneration.publish`.
- **Single-generation truth:** Live UI views never blend pending edits from disk with totals from an older snapshot.
- **Pre-1.0 minimalism (per `AGENTS.md`):**
  - Strict: privacy (`0600`/`0700`, gitignored destinations, aggregate-only logs), offline-by-default, metric honesty (`nil` vs `0`, millisecond conservation, no inferred plays), crash-safe atomic publication.
  - Deferred: no SHA-256 manifest digests, no cross-language SHA-256 evidence/key-hashing layers, no `lstat`/inode/device/nlink/mtime tamper-forensics loops, no legacy v1/v2 manifest or JSON fallbacks.
- **Strict isolation from Phases 1–5:** Phase 6 keeps `SnapshotFormat.version = 3` (adding optional manifest fields), preserves all v2 core SQL view contracts, and does not alter automatic machine thresholds in `analysis/amstats/identity/groups.py`.

---

## 1. Durable Explicit Library Identity

### Why existing identifiers are insufficient

- `SnapshotFormat.identity(_ input: URL)` (`macos/Sources/ListeningHistory/Core/SnapshotFormat.swift:26-29`) hashes the standardized export folder path. Moving, renaming, or re-exporting to a dated directory breaks the match.
- `SnapshotGeneration.id` (`macos/Sources/ListeningHistory/Import/SnapshotGeneration.swift:8`) is a fresh `UUID()` per build and identifies one generation, not the user's library over time.
- Export contents must never be fingerprinted from Apple ID, email, device serial, hardware UUID, hostname, or raw user-agent tokens.

### Contract

A logical library is identified by an opaque random UUIDv4 (`library_id`), generated locally once and never derived from export paths, account identifiers, device identifiers, or catalog content.

- **File path:** `<data_root>/library-identity.json` (default `analysis/local/library-identity.json`), avoiding collision with the existing Library Tracks report `analysis/local/library.json` (`analysis/amstats/ingestion/library.py:2211,2277,2293`). Written owner-only (`0600` file, `0700` parent):
  - In Python: via `private_io.write_json_atomic` (`analysis/amstats/storage/private_io.py:266`).
  - In Swift: **do not** use bare `Data.write(..., options: .atomic)` (which inherits the process umask, typically `0644`). Ensure the parent directory exists with mode `0o700` (calling `mkdir`/`chmod` only when newly created or inside `<data_root>`), create a unique same-directory temp file via POSIX `open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)` (plus `fchmod(fd, 0o600)`), write/fsync/close, and atomically `rename(tempPath, destinationPath)` (matching `private_io.py` semantics).
- **Schema (`schema_version = 1`):**

```json
{
  "schema_version": 1,
  "library_id": "00000000-0000-4000-8000-000000000001",
  "label": "Personal Archive",
  "created_at": "2026-01-15T12:00:00Z"
}
```

- `library_id`: canonical lowercase RFC 4122 UUIDv4 string.
- `label`: optional user-entered display label (`null` by default). Never auto-populated from folder paths, usernames, or export contents.
- `created_at`: UTC ISO-8601 timestamp (`Z`).

### Creation and binding rules

1. **First interactive import into an empty `<data_root>`:** `ImportService` (under `SnapshotDataControls.exclusive(root)`) creates `library-identity.json` with a fresh `UUIDv4` and passes `--library-id <uuid>` to Python.
2. **Explicit reimport:** `SnapshotDataControls` carries the active snapshot's `library_id` (read from `manifest.libraryId` or DuckDB `metadata['library_id']`) rather than requiring `manifest.source` path equality. `manifest.source` remains solely a convenience hint for pre-selecting the last export folder (`SnapshotDataControls.swift:70-85`).
3. **Selecting a different export path when `library-identity.json` exists:** Never auto-match libraries by export path or heuristic overlap. Present an explicit choice:
   - *Update existing library* (reuses `library_id` and replays its saved corrections), or
   - *Start a separate library* (creates a new `library_id`; existing corrections are not applied).
4. **Headless CLI / isolated audits:**
   - `amstats.import_pipeline` accepts optional `--library-id <uuid>`.
   - Isolated runs (`facts.py`, `song_audit.py`, demo/tests) omit `--library-id` and record no decision replay (leaving `library_id` absent or `"unbound"` and `decision_revision = "0"`).
   - Passing `--decisions-file` without `--library-id` (or with a mismatched `library_id`) fails fast before staging.
5. **Snapshot binding:**
   - Python writes into DuckDB `metadata` (`analysis/amstats/storage/schema.sql:2`):
     - `library_id` = lowercase UUIDv4 string (when bound)
     - `decision_store_id` = lowercase UUIDv4 string (when a decision file exists; omitted/absent otherwise)
     - `decision_revision` = decimal integer string (`"0"` when no decisions exist)
     - `decision_schema_version` = `"1"` (when decisions were evaluated)
   - Swift records optional fields in `manifest.json` while keeping `SnapshotFormat.version = 3`:
     - `libraryId: UUID?`
     - `decisions: DecisionManifestSummary?` (strictly aggregate, zero titles/IDs/paths)

```json
{
  "storeId": "00000000-0000-4000-8000-000000000002",
  "revision": 4,
  "schemaVersion": 1,
  "active": 3,
  "applied": 2,
  "deferred": 1,
  "blocked": 0,
  "skipped": 0
}
```

---

## 2. Durable Decision, Anchor, and Revision Storage

### Layout and format

- **Path:** `<data_root>/decisions/<library_id>.json` (default `analysis/local/decisions/<library_id>.json`).
- **Format:** One atomic UTF-8 JSON document per explicit library (no second database, no append-in-place partial-write risk). At typical human-reviewed volumes (tens to low thousands of edits), full atomic rewrite via `private_io.write_json_atomic` (`0600`/`0700`, `analysis/amstats/storage/private_io.py:266`) or Swift POSIX `O_CREAT | O_EXCL | O_NOFOLLOW` (`0600`) temp file + `rename` (`0700` newly created parent) is fast, inspectable, and crash-safe.
- **Store epoch (`store_id`):** A random UUIDv4 generated when the decision file is created. Comparing `(store_id, revision)` rather than bare integer `revision` prevents stale-comparison bugs if the user deletes all corrections (deleting the file) and later starts a fresh file at `revision = 1` while an old snapshot is still stamped `revision = 5`.
- **Event-sourced `events` array:** Preserves monotonic revision numbers, supports `retract` (`undo`) without destroying history, and guarantees idempotent retry via client-supplied `event_id`.

### Schema (`schema_version = 1`)

```json
{
  "schema_version": 1,
  "library_id": "00000000-0000-4000-8000-000000000001",
  "store_id": "00000000-0000-4000-8000-000000000002",
  "revision": 3,
  "updated_at": "2026-01-16T08:30:00Z",
  "events": [
    {
      "event_id": "00000000-0000-4000-8000-000000000011",
      "revision": 1,
      "created_at": "2026-01-16T08:00:00Z",
      "op": "group",
      "members": [
        {
          "anchor": {
            "entity": "track",
            "namespace": "apple_music",
            "external_id": "am_1001"
          },
          "expected_evidence": {
            "normalization_version": "1",
            "title_key": "song alpha",
            "artist_key": "artist a",
            "album_key": "album one",
            "duration_ms": 200000,
            "version_label": null,
            "explicit_flag": false,
            "isrc": "XXAAA0000001"
          }
        },
        {
          "anchor": {
            "entity": "track",
            "namespace": "purchased",
            "external_id": "pu_2001"
          },
          "expected_evidence": {
            "normalization_version": "1",
            "title_key": "song alpha",
            "artist_key": "artist a",
            "album_key": "album one (deluxe edition)",
            "duration_ms": 200400,
            "version_label": null,
            "explicit_flag": false,
            "isrc": null
          }
        }
      ]
    },
    {
      "event_id": "00000000-0000-4000-8000-000000000012",
      "revision": 2,
      "created_at": "2026-01-16T08:15:00Z",
      "op": "separate",
      "members": [
        {
          "anchor": {
            "entity": "track",
            "namespace": "library",
            "external_id": "lib_3001"
          },
          "expected_evidence": {
            "normalization_version": "1",
            "title_key": "song alpha (live)",
            "artist_key": "artist a",
            "album_key": "live session",
            "duration_ms": 215000,
            "version_label": "live",
            "explicit_flag": false,
            "isrc": null
          }
        },
        {
          "anchor": {
            "entity": "track",
            "namespace": "apple_music",
            "external_id": "am_1001"
          },
          "expected_evidence": {
            "normalization_version": "1",
            "title_key": "song alpha",
            "artist_key": "artist a",
            "album_key": "album one",
            "duration_ms": 200000,
            "version_label": null,
            "explicit_flag": false,
            "isrc": "XXAAA0000001"
          }
        }
      ]
    },
    {
      "event_id": "00000000-0000-4000-8000-000000000013",
      "revision": 3,
      "created_at": "2026-01-16T08:30:00Z",
      "op": "retract",
      "target_event_id": "00000000-0000-4000-8000-000000000011"
    }
  ]
}
```

### Ownership and concurrency

- **Swift (`SnapshotDataControls` / Phase 6 `DecisionStore`)** is the sole writer of `library-identity.json` and `decisions/<library_id>.json`. Every write acquires `SnapshotDataControls.exclusive(root)` (`flock` on `<data_root>`, `macos/Sources/ListeningHistory/Import/SnapshotDataControls.swift:109-115`).
- **Python (`amstats.identity.decisions`)** is strictly read-only with respect to `decisions/<library_id>.json`. A failed, cancelled, or preview-only Python run never modifies user intent.
- **Revision pinning across preview and rebuild:**
  - `ImportService` passes `--library-id <uuid>`, `--decisions-file <path>`, `--expected-decision-store-id <uuid>`, and `--expected-decision-revision <int>` to `amstats.import_pipeline`.
  - If the file's `(store_id, revision)` differs from the pinned expectation (for example, edited concurrently between preview and rebuild), Python aborts before writing any staged output with structured error code `decision_revision_mismatch`.
  - Note: `--decisions-file` must be read once into memory at stage start so replay sees one consistent revision throughout the build.
- **No replay outcomes written back to the decision file:** Per-event replay outcomes (`applied`, `deferred_*`, `blocked_by_separate`, `skipped`, `retracted`) live inside the generated snapshot's `decision_applications` table (Section 4), never mutated into `decisions/<library_id>.json`.

### Revision inclusion in preview, rebuild, and manifest metadata

| Surface | Metadata carried | Purpose |
| --- | --- | --- |
| Preview request/response | `library_id`, `store_id`, `revision`, `base_snapshot_id` | Confirms preview matches exact snapshot and decision state. |
| Rebuild command (`import_pipeline`) | `--library-id`, `--decisions-file`, `--expected-decision-store-id`, `--expected-decision-revision` | Pins build to exact reviewed revision; aborts on drift. |
| Snapshot DuckDB `metadata` | `library_id`, `decision_store_id`, `decision_revision`, `decision_schema_version` | Binds the immutable database to the exact revision applied. |
| Snapshot `manifest.json` (v3) | Optional `libraryId`, optional `decisions` summary counts | Lets Swift detect pending/out-of-sync edits without opening DuckDB. |
| JSONL progress events | Aggregate counts only (`active`, `applied`, `deferred`, `blocked`, `skipped`) + `revision` | Keeps import progress privacy-safe (no titles, IDs, or paths). |

---

## 3. Anchor Selection, Expected Evidence, and Replay Semantics

### Stable namespaced anchors per entity

All namespaces below match the existing `track_identifiers` and entity columns emitted in `analysis/amstats/storage/facts.py` (lines 193, 211–223, 232–255, 258–274, 385, 400). Leading zeroes in external IDs are preserved as strings.

| Entity | Allowed durable anchor (priority order) | Strength | Disallowed as sole anchor |
| --- | --- | --- | --- |
| **Track (release placement)** | 1. `apple_music:<external_id>` (confirmed on `library_items(item_kind='track')`)<br>2. `purchased:<external_id>` (confirmed on `library_items(item_kind='track')`)<br>3. `library:<external_id>` (`Track Identifier` on `library_items(item_kind='track')`)<br>4. `daily_unknown:<raw_track_id>` (only when `match_reason = 'daily_only'`, non-conflicting description; paired with `track_reference` when present) | Strong (1–3)<br>Weak / `source_only` (4) | Snapshot-local `track_id` / `row_id` / `recording_id`; composite `(title, artist, album, duration_ms)`; `isrc` alone (non-unique); `import_track` / `external_track` / `tag_matched` without a confirmed library placement; `music_library` / `itunes_lookup_us` / `track_play_history_reference` (evidence-only sources). |
| **Recording (group)** | Sorted list of **member track anchors** (no direct recording anchor). | Inherited from weakest member | Snapshot-local `recording_id`; `isrc` alone; normalized title/artist labels. |
| **Album (release)** | 1. `catalog_album:<catalog_album_id>` (single distinct value in `catalog_refs`)<br>2. `library_album:<library_ref>` (`Album ID` on `library_items(item_kind='album')`) | Strong | Snapshot-local `album_id`; album title alone; `Container Details` description strings. |
| **Artist** | 1. `catalog_artist:<catalog_artist_id>` (single distinct value in `catalog_refs`)<br>2. `library_artist:<library_ref>` (`Artist Identifier` on `library_items(item_kind='artist')`) | Strong | Snapshot-local `artist_id`; `name_key` alone (namesakes). |
| **Playlist item (occurrence)** | Composite durable anchor: `{ entity: "playlist_item", playlist_namespace: "playlist_container" or "playlist_imported", playlist_ref: "<ref>", position: <int >= 1>, item_ref: "<library_ref>" }` (both `playlist_ref` and `item_ref` required). | Strong when `imported = false`; review-only if `item_ref` is missing | `position` alone; playlist title alone; snapshot-local `playlist_id` or `row_id`. |
| **Activity-only rows** (`activity_events` with `track_id IS NULL` and no confirmed durable anchor) | **None — review-only.** UI disables persistent edits; Python rejects with `non_durable_anchor`. | Non-durable | `event_id`, `(start_utc, duration_ms)`, `(title, artist, album)`, container name. |
| **Favorites** (`favorites`) | Not anchored directly (`target_ref` is polymorphic). Allowed only after resolution to a durable track/album/artist anchor above. | Inherited | Raw `target_ref` digits alone; `favorite.row_id`. |

Notes:
- **Rebinding `daily_unknown` anchors:** If a `daily_unknown` anchor previously pointed to a `daily_only` track and a later import links that raw ID cleanly via `apple_music` or `purchased` to a single library track whose fields satisfy `expected_evidence`, replay rebinds it and records `rebound_via_alias` in `decision_applications`. If the raw ID now hits `description_conflict` or `identifier_conflict`, replay defers the decision.
- **Playlist position shifts:** For a playlist-occurrence anchor, if `(playlist_namespace, playlist_ref, position)` now holds a different `item_ref`, replay defers with `position_shifted` rather than attaching to a different track. Track-level recording decisions never use playlist positions.
- **Non-unique / missing resolution:** An anchor matching `0` rows defers with `missing_anchor`. An anchor matching `> 1` distinct resolved entities (including quarantined rows where `track_identifiers.match_status = 'ambiguous'`) defers with `conflicting_anchor`. Never pick `min(track_id)`.
- **Weak/unknown-entity edits:** Album and artist anchors are defined now for future album/artist curation, but Phase 6 recording decisions only mutate effective `tracks.recording_id`. Grouping recordings never merges albums or artists.

### Expected-evidence fingerprint (structured, no SHA-256 layer)

Per `AGENTS.md` pre-1.0 rules, do **not** introduce a cross-language SHA-256 evidence-digest layer. Store normalized structured fields directly in `expected_evidence` inside the `0600` decision file. This supports `±1000 ms` duration tolerance (`DURATION_TOLERANCE_MS`, `analysis/amstats/identity/recording_identity.py:40`) and yields field-specific mismatch reasons for the review UI.

Fields for track anchors:
- `normalization_version` (required string, matches `metadata.normalization_version`)
- `title_key` (normalized string or `null`)
- `artist_key` (normalized string or `null`)
- `album_key` (normalized string or `null`; expected `null` for `daily_only`)
- `duration_ms` (non-negative int or `null`)
- `version_label` (string or `null`, from `VERSION` qualifier extraction in `groups.py`)
- `explicit_flag` (bool or `null`)
- `isrc` (canonical uppercase ISRC via `normalize_isrc`, or `null`)
- `track_reference` (optional string, `daily_unknown` anchors only)

Album anchors record `normalization_version`, `album_key`, and optional `release_year`. Artist anchors record `normalization_version` and `name_key`. Playlist-item anchors record `normalization_version`, `title_key`, `artist_key`, and `item_ref`.

### Stale and contradictory anchor deferral

Every member of an active decision is checked **before** any member takes effect (all-or-nothing per decision; never apply a partial prefix).

| Condition | Result code | Action |
| --- | --- | --- |
| `normalization_version` differs from current snapshot | `deferred_normalization_changed` | Defer entire decision until re-reviewed under new normalization rules. |
| Anchor matches 0 entities | `deferred_missing_anchor` | Defer entire decision. |
| Anchor matches >1 entities or is quarantined (`ambiguous`) | `deferred_conflicting_anchor` | Defer entire decision. |
| Playlist item `position` no longer holds `item_ref` | `deferred_position_shifted` | Defer entire decision. |
| `title_key`, `artist_key`, or (for release tracks) `album_key` differs (both non-null) | `deferred_contradictory_evidence` (`title_changed` / `artist_changed` / `album_changed`) | Defer entire decision. |
| Previously present `title_key`, `artist_key`, or `album_key` became `null` | `deferred_missing_evidence` | Defer entire decision. |
| `duration_ms` differs by `> 1000 ms` (both non-null) | `deferred_contradictory_evidence` (`duration_outside_tolerance`) | Defer entire decision. |
| `version_label` differs (including `null` vs `"live"` / `"remix"` / etc.) | `deferred_contradictory_evidence` (`version_qualifier_changed`) | Defer entire decision. |
| `explicit_flag` or `isrc` differs (both non-null) | `deferred_contradictory_evidence` (`explicit_flag_changed` / `isrc_changed`) | Defer entire decision. |
| Previously `null` `duration_ms`, `explicit_flag`, or `isrc` is now populated (and `version_label` unchanged) | Compatible (`evidence_enriched`) | Continue replay (no silent deferral). |

### Supported operations

| `op` | Payload | Semantics |
| --- | --- | --- |
| `group` | `members: [Member, ...]` (`len >= 2`, unique canonicalized anchors) | Must-link all members into one effective recording group. Preserves distinct `tracks`, `albums`, credits, and playlist positions. |
| `separate` | `members: [Member, Member]` (sorted pair) | Cannot-link constraint between the two members, enforced across direct and transitive groups. |
| `split` | `keep: [Member, ...]`, `eject: [Member, ...]`, `detach_each: bool` (default `false`) | Disjoint non-empty sets. Emits cannot-link constraints for every `(k, e) ∈ keep × eject` (and every distinct pair in `eject` if `detach_each = true`). Never creates new must-link edges inside `keep` or `eject` beyond existing machine-confirmed links. |
| `skip` | `members: [Member, ...]` (`len >= 2`) | Dismisses a review candidate from the UI queue while all members match `expected_evidence`. Does not modify `tracks`, `recording_id`, or `duplicate_candidates`. If evidence later changes, the pair resurfaces as `skip_invalidated`. |
| `retract` | `target_event_id: UUID` | Undo marker referencing a prior decision event. Recomputes the full effective constraint graph from scratch without the retracted event. |

### Transitive group separation and deterministic precedence

Let `M` be the machine-confirmed recording equivalence classes produced by `groups.py`. Compute the effective active event set:

```text
retracted = { e.target_event_id for e in events if e.op == "retract" }
active    = { e for e in events if e.op != "retract" and e.event_id not in retracted }
```

Filter `active` to verified decisions whose members all pass anchor resolution and `expected_evidence` checks (others are recorded as `deferred_*`). Split verified decisions into:
- `U+`: active `group` decisions (each yields must-link edges spanning its `members`).
- `E-`: all cannot-link pairs from active `separate` and `split` decisions.
- `S_split`: active `split` decisions whose `keep ∪ eject` partitions an entire machine component cleanly.

Deterministic, order-independent resolution:

1. **Safety first (`E-` wins over `U+`):** Form connected components of `U+` edges alone. Any component containing both endpoints of some `(u, v) ∈ E-` is conflicted: mark **every** `group` decision in that component `blocked_by_separate` and exclude all of its must-link edges (never pick a greedy prefix or rely on timestamp order). To override a `separate` with a `group`, the UI appends `retract(separate_id)` + `group(...)` atomically in the same revision batch.
2. **Test combined components `(M ∪ surviving U+)` against `E-`:**
   - First drop any surviving `U+` decision whose union with touching machine components creates a combined component containing any `(u, v) ∈ E-`, marking it `blocked_by_separate`.
   - Re-evaluate each remaining machine component `C ∈ M` containing a violated pair `(u, v) ∈ E-`:
     - If one compatible `split ∈ S_split` covers every track in `C` with no conflicting cannot-link edges inside `keep` or inside `eject`, apply that exact partition (each non-empty side retains its own distinct `recording_id`, or `NULL` if standalone without machine ISRC confirmation).
     - Otherwise (for example, `separate(A, C)` inside a 3-track machine group `{A, B, C}` where `B` was not assigned to either side), **quarantine `C` into standalone tracks** (preserving `tracks` rows and setting `recording_id = NULL`, `recording_status = 'ambiguous'`, `decision_source = 'machine_quarantined'`, `recording_reason = 'blocked_by_separate'`). Do not guess whether `B` belongs with `A` or `C`.
3. **Assign effective `recording_id` deterministically (preserving `schema.sql:48` `CHECK ((recording_status = 'confirmed') = (recording_id IS NOT NULL))`):**
   - Machine-only unmodified components keep `machine_recording_id` and `decision_source = 'machine'`.
   - Any component created or altered by a surviving `U+` decision gets `recording_id = min(track_id in component)` (deterministic, matching `groups.py` convention; snapshot-local only), `recording_status = 'confirmed'`, `recording_reason = 'user_group'`, `decision_source = 'user_group'`.
   - Any side of a `split` with `>= 2` members keeps distinct `recording_id = min(track_id in side)`, `recording_status = 'confirmed'`, `recording_reason = 'user_split'`, `decision_source = 'user_split'`. Singleton detached tracks receive `recording_id = NULL`, `recording_status = 'ambiguous'` (or `'unresolved'` if uncorroborated), `recording_reason = 'user_split'`, `decision_source = 'user_split'` (never sharing the other side's `recording_id`).
   - Display metadata on a synthesized `recordings` row is chosen deterministically from `min(track_id)` (consistent with post-#1 deterministic ordering rules).
4. **Build-time post-conditions (fail closed before publish):**
   - For every active verified `(u, v) ∈ E-`: if both have non-null `recording_id`, `recording_id(u) != recording_id(v)`.
   - For every applied `group` decision: all members share one identical non-null `recording_id`.
   - Conservation: total row counts and sums of `activity_ms`, `plays`, `skips`, `reported_ms`, plus album and playlist occurrence counts, match the no-decisions staged build exactly.

### Idempotent retry and undo constraint recomputation

- **Idempotent submission:** `event_id` is the idempotency key. Re-submitting an `event_id` already present in `events` is a no-op (does not append, does not increment `revision`). Retracting an already-retracted `target_event_id` is likewise a no-op.
- **Idempotent replay:** Replaying the same decision document over the same inputs always produces identical effective groups, outcomes, and totals, regardless of input row order or event insertion order. Retrying a failed or cancelled rebuild creates a fresh staging directory and reads the unchanged decision file.
- **Undo recomputation:** `retract` never applies an inverse patch. Removing an event from `active` and recomputing over `(M, active)` guarantees:
  - Undoing `separate(A, B)` restores machine grouping (or reactivates a previously `blocked_by_separate` `group(A, B)`).
  - Undoing `group(A, B)` returns members to their machine statuses (`probable` / `ambiguous` / `unresolved` / distinct confirmed recordings).
  - Undoing `split` restores the machine group unless another active `separate` or `split` still forbids a pair inside it.
  - Undoing `skip` returns the candidate pair to the review queue.
  - Re-applying an undone decision appends a new event with a new `event_id` and fresh `expected_evidence`.

---

## 4. Separation from Machine Confidence, Staging, Swift Publication, and Data Controls

### Staging and resolution order (`analysis/amstats/storage/facts.py` + `attribution.py`)

`Stage.finish` (`facts.py:83-97`) calls `attribution.resolve(stage, utc_end)` (`attribution.py:427-438`). In Phase 6, insert `decisions.apply` inside `resolve` at step 5 below:

1. `resolve_catalog(stage)` — finalizes library placements, `artists`, `albums`, pure machine `recordings`, and machine `duplicate_candidates`.
2. `favorites(stage.db)` — links polymorphic favorites.
3. `library_links(stage.db)` — links `playlist_items` and `transaction_items`.
4. `daily_links(stage.db)` — links Daily Tracks rows and creates `daily_only` tracks + `daily_unknown` identifiers.
5. **`decisions.apply(stage, decision_context)` (new in Phase 6)** — snapshots machine columns (`machine_recording_id`, `machine_recording_status`, `machine_recording_reason`), resolves all active anchors (including `daily_only` rows created in step 4), evaluates `expected_evidence`, enforces `E-` over `U+` and `M`, updates only effective `st_tracks.recording_id` / `recording_status` / `recording_reason` / `decision_source`, updates `st_recordings`, and populates `st_decision_applications`.
6. `activity_links(stage.db)` — runs **after** step 5 so `recording_only` (`direct_recording_id`) resolution observes the effective grouping (a user-grouped pair can yield `direct_recording_id`; a user-separated pair cannot).
7. `allocate_days(stage.db, utc_end)` — allocates Daily Tracks rows to local days using resolved placements/hours.

### Preserving machine confidence separately from manual decisions

Proposed additive Phase 6 DuckDB schema changes (do not modify `schema.sql` until Phase 6 implementation):

- Add to `tracks` (keeping existing effective columns so `views.sql` needs no rewrites):
  - `machine_recording_id BIGINT` (nullable snapshot-local machine group key; no FK to `recordings` so superseded/quarantined machine groups need not leave orphan rows in `recordings`)
  - `machine_recording_status VARCHAR NOT NULL` (`confirmed` | `probable` | `ambiguous` | `unresolved`)
  - `machine_recording_reason VARCHAR NOT NULL`
  - `decision_source VARCHAR NOT NULL DEFAULT 'machine'` (`machine` | `user_group` | `user_split` | `machine_quarantined`)
  - Note: effective `tracks.recording_id` continues to drive `v_song_facts`, `v_song_totals`, `v_song_months`, `v_recording_artists`, and `v_fact_artists` (`analysis/amstats/storage/views.sql:10-150`). `v_recording_artists` already intersects credits across every member track of a `recording_id`, so grouping two differently credited editions keeps only shared artist credits for recording-only facts while preserving each track's own credits. Also prune any unreferenced `recordings` rows left unused after step 5 so `recordings` reflects effective groups only (and update `activity_events`/`daily_track_counts` only after step 5).
- Add `decision_applications` table (snapshot-local build output, never written back to user's decision file):
  - `event_id VARCHAR PRIMARY KEY`
  - `revision BIGINT NOT NULL`
  - `op VARCHAR NOT NULL CHECK (op IN ('group','separate','split','skip'))`
  - `outcome VARCHAR NOT NULL CHECK (outcome IN ('applied','deferred_normalization_changed','deferred_missing_anchor','deferred_conflicting_anchor','deferred_position_shifted','deferred_contradictory_evidence','deferred_missing_evidence','blocked_by_separate','skipped','skip_invalidated','non_durable_anchor'))`
  - `reason_code VARCHAR` (fixed enum / comma-joined field diff codes, e.g., `duration_outside_tolerance`; never raw titles/IDs in aggregate summaries)
  - `rebound_via_alias BOOLEAN NOT NULL DEFAULT FALSE`
  - `conflicting_event_id VARCHAR` (nullable, points to blocking event when `blocked_by_separate`)
- Keep `duplicate_candidates.status` strictly as the **machine** classification. Expose combined review state via a view `v_review_pairs` joining `duplicate_candidates` with effective `tracks.recording_id` and `decision_applications`.
- **Evidence provenance interaction with `analysis/amstats/validation/snapshot.py`:**
  - Do **not** insert synthetic export rows into `sources` or `source_rows` for user decisions; `sources` remains strictly export/supplement inputs so `facts.reconcile()` stays exact.
  - Because `field_evidence.evidence_row` references `source_rows(row_id)` (`schema.sql:164`) and `snapshot.validate()` currently checks **both** `required["tracks"]` (requiring a `selected = true` `field_evidence` row for every non-null `tracks.recording_id`, `validation/snapshot.py:16-33`) **and** `origin = 'imports'` with `row_id <> evidence_row` (`validation/snapshot.py:49-55`, plus `NOT selected AND direction = 'supports'` rejection at `:56-58` landed in #1), Phase 6 **must** update `field_evidence` and `snapshot.validate()` consistently for every non-machine `decision_source`:
    - **`user_group`:** Flip any prior machine `selected = true` `field_evidence` row on `field_name = 'recording_id'` for affected tracks to `selected = false` and `direction = 'conflicts'` (or `'missing'` if superseded without conflict, never leaving `NOT selected AND direction = 'supports'`). Do **not** fabricate an `'imports'` `field_evidence` row (user groups need no ISRC corroboration). In `snapshot.validate()`, change `required["tracks"]` to require a `selected = true` `field_evidence` row for `tracks.recording_id` only when `decision_source = 'machine'`, and instead assert that every track with `decision_source = 'user_group'` is backed by an `applied` `group` row in `decision_applications` (and passes the `U+` must-link and `E-` cannot-link post-conditions).
    - **`user_split`:** For detached singleton tracks (`recording_id = NULL`), flip prior machine `selected = true` `recording_id` `field_evidence` rows to `selected = false, direction = 'conflicts'` so stale machine selection never contradicts the effective `NULL`. For multi-track `split` sides (`>= 2` members, retaining distinct `recording_id`), keep machine `selected = true` ISRC evidence rows intact if the side remains machine-corroborated (`origin = 'imports'`, `row_id <> evidence_row`), or require an `applied` `split` row in `decision_applications` if split across mixed machine groups; validate every `user_split` side against `decision_applications` (`outcome = 'applied'`) and `E-` cannot-link.
    - **`machine_quarantined`:** Set `recording_id = NULL`, `recording_status = 'ambiguous'`, `recording_reason = 'blocked_by_separate'`, and flip prior machine `selected = true` `recording_id` `field_evidence` rows to `selected = false, direction = 'conflicts'` so no quarantined track keeps a selected machine `recording_id` claim.
    - **Exemptions strictly scoped:** Duration (`<= 1000 ms`), `title_key`, and `duplicate_candidates.status = 'confirmed'` checks (`validation/snapshot.py:34-42`) apply strictly to `decision_source = 'machine'` groups, so a user can intentionally merge two releases with a `> 1000 ms` intro difference or a `probable` label pair while machine groups retain full rigor.
    - **Preserve #1 invariants:** Keep `sources.source_kind = e.origin` via `source_rows -> sources` (`validation/snapshot.py:49-51`), keep `NOT selected AND direction = 'supports'` rejected (`:56-58`), keep `field_evidence.external_id` PK separation, and keep deterministic ordering.

### Swift preview, rebuild, and pending/failed state without mixing generations

1. **Preview (read-only, non-mutating):**
   - Swift writes the proposed edit (or reads a candidate event batch in memory) and calls Python `python -m amstats.identity.decisions preview --database <active_listening.duckdb> --decisions <decisions.json> --expected-store-id <uuid> --expected-revision <int>` (never writing into `snapshots/<UUID>/`).
   - Shows source fields, conflicts, version labels, distinct releases, affected member tracks, and projected before/after totals inside a dedicated Preview sheet labeled with target revision `r+1`.
2. **Save edit (pending state, no chart mixing):**
   - Saving atomically writes `decisions/<library_id>.json` (`revision = r + 1`) under `SnapshotDataControls.exclusive(root)`.
   - Open dashboard windows keep rendering `current.json` -> `snapshots/<old-UUID>/` unchanged.
   - Comparing `(activeManifest.decisions?.storeId, activeManifest.decisions?.revision)` against disk `(store_id, revision)` surfaces a non-blocking banner:
     - **Pending rebuild:** *"`k` saved edits not yet applied to this snapshot — Rebuild to apply."* (If the export folder is unavailable via `SnapshotDataControls.reimportSource`, prompt the user to locate the Apple Music export; never silently mutate the old DuckDB file or drop edits.)
3. **Rebuild and publish:**
   - Runs through the existing `ImportService.runPipeline` (`macos/Sources/ListeningHistory/Import/ImportService.swift:1009`) -> `StagedDatabaseValidator.validate` (`ImportService.swift:731`) -> `SnapshotGeneration.publish` (`macos/Sources/ListeningHistory/Import/SnapshotGeneration.swift:79`) into a new `snapshots/<new-UUID>/`.
   - Cancellation or failure removes `snapshots/<new-UUID>/` in `defer`, leaves `current.json` untouched on `snapshots/<old-UUID>/`, **preserves `decisions/<library_id>.json` intact**, and surfaces **Rebuild failed** with Retry and Inspect actions.
4. **Post-publish state distinction:**
   - After `current.json` swaps atomically, the UI clears *Pending rebuild* because `(activeManifest.decisions.storeId, revision)` matches disk.
   - Separately, if `manifest.decisions.deferred > 0` or `blocked > 0`, show a **Needs review** badge summarizing deferred/blocked edits from `decision_applications` so users distinguish edits awaiting rebuild from edits that ran and deferred.

### Correction removal in local data controls

Extend `SnapshotDataControls` (`macos/Sources/ListeningHistory/Import/SnapshotDataControls.swift`) and `SettingsWindowController` (`macos/Sources/ListeningHistory/App/SettingsWindowController.swift`):

- **Decoupled from snapshot deletion:** Deleting old snapshots via `moveToTrash` / `moveAllToTrash` (`SnapshotDataControls.swift:224-297`) leaves `library-identity.json` and `decisions/<library_id>.json` intact so clearing disk space never discards reviewed corrections.
- **Explicit "Remove saved corrections" control:** Under `SnapshotDataControls.exclusive(root)`, validates `decisions/<library_id>.json` is a regular non-symlink file inside `root/decisions/` and moves it to Trash via `FileManager.default.trashItem` (preserving Finder Put Back). Invalidates cached preview state and flags the open dashboard if the active snapshot had `decisions != nil` (*"Saved corrections removed — reimport to clear them from the active snapshot"*).
- **Explicit "Reset library identity" control:** Moves both `library-identity.json` and `decisions/<library_id>.json` to Trash under `exclusive(root)` with confirmation copy noting existing snapshots remain on disk until removed separately.
- **Export privacy:** No correction data is ever copied into the Apple Music export folder or Music.app.

---

## 5. `privacy_check.py` Coverage Plan (Phase 6 follow-up)

Do not edit `analysis/amstats/validation/privacy_check.py` until Phase 6 code lands. When implementing Phase 6, extend it as follows:

1. **Path and filename guards (`privacy_check.py:36-87`):**
   - Add `"library-identity.json"`, `"decisions.json"`, and `"decision-preview.json"` to `_PRIVATE_OUTPUT_NAMES` (`"library.json"` is already listed at `:69` for the Library Tracks report).
   - Note `_ALLOWED_JSON_PATHS` (`privacy_check.py:88-91`) already rejects any tracked `.json` file outside the two allowlisted paths, covering `<uuid>.json` decision files as well.
   - Add `"analysis/local/library-identity.json"` and `"analysis/local/decisions/"` to `_SAMPLE_DESTINATIONS` (`privacy_check.py:113-118`) so `check_default_destinations` asserts `.gitignore` coverage (via `analysis/.gitignore`, which ignores `/local/`).
2. **Default destination AST check (`privacy_check.py:119-121, 192`):**
   - Name module-level defaults in `analysis/amstats/identity/decisions.py` as `DEFAULT_DECISIONS_DIR` / `DEFAULT_LIBRARY_IDENTITY_PATH` so `check_default_destinations` automatically validates they resolve under `analysis/local/`.
3. **Writer permission check (`privacy_check.py:265-289`):**
   - Register any Python decision-store writer helper in `_import_writers()` to verify `0600` file mode and `0700` newly created parent directory mode without altering unrelated existing directories.
   - Add a companion Swift unit test confirming Swift's `library-identity.json` and `decisions/<library_id>.json` writers set `0600`/`0700` POSIX permissions via `open(..., O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)` + atomic `rename` (since `privacy_check.py` executes Python writers only).
4. **Log and error-detail hygiene:**
   - Assert progress JSONL events, `manifest.json`, and `PipelineError` details emitted by `decisions.py` contain only aggregate counts, integer `revision`, fixed enum codes, and opaque UUIDs—never titles, artists, albums, ISRCs, external IDs, or file paths.

---

## 6. Minimal Phase 6 Implementation Plan & Synthetic Test Matrix

### Files to add/edit in Phase 6 (after Phases 4–5 cutover)

1. `analysis/amstats/identity/decisions.py` (new): load/validate `decisions/<library_id>.json`, anchor resolver, structured `expected_evidence` comparator, deterministic constraint solver (`U+` / `E-` / `S_split` / `M`), read-only `preview` CLI, and post-condition verifier.
2. `analysis/amstats/storage/schema.sql` & `facts.py` & `attribution.py`: add `tracks.machine_*` + `decision_source`, `decision_applications`, `v_review_pairs`, and step 5 call inside `attribution.resolve`.
3. `analysis/amstats/validation/snapshot.py`: exempt `decision_source != 'machine'` groups from machine-only ISRC/duration checks while enforcing `E-` cannot-link, `U+` must-link, and conservation invariants.
4. `analysis/amstats/import_pipeline.py`: accept `--library-id`, `--decisions-file`, `--expected-decision-store-id`, `--expected-decision-revision`; emit aggregate decision counts.
5. `macos/Sources/ListeningHistory/Core/SnapshotFormat.swift`, `Import/ImportService.swift`, `Import/SnapshotGeneration.swift`, `Import/SnapshotDataControls.swift`, `App/SettingsWindowController.swift`: add `library-identity.json` + `DecisionStore` (`0600`/`0700` POSIX temp + `rename` under `exclusive(root)`), optional v3 manifest fields, revision pinning, pending/failed/deferred UI states, and Trash-based correction removal.
6. `analysis/amstats/validation/privacy_check.py`: Section 5 updates.
7. `analysis/tests/test_decisions.py` (new) + Swift `DecisionStoreTests.swift`: synthetic tests below.

### Synthetic regression test matrix (gate for Phase 6)

- Reordered reimport preserves `group`, `separate`, `split`, and `skip` outcomes identically (input row order and event order independence).
- Stale/missing/ambiguous anchors defer all-or-nothing without applying partial prefixes or attaching to another track.
- Structured `expected_evidence` detects title, artist, album, `> 1000 ms` duration, `version_label` (including `null` -> `"live"`), `explicit_flag`, `isrc`, and `normalization_version` changes while allowing `evidence_enriched` (`null` -> populated non-version fields) and `<= 1000 ms` jitter.
- Transitive separation: `separate(A, C)` blocks `group(A, B) + group(B, C)` regardless of order, and quarantines a 3-track machine group `{A, B, C}` instead of guessing `B`'s side unless an explicit full `split` partitions `{A, B, C}`.
- User `group` merging tracks with `> 1000 ms` duration delta or `probable` machine status passes `snapshot.validate()` (with stale machine `selected = true` `recording_id` evidence flipped to `selected = false, direction = 'conflicts'`) while preserving `machine_recording_status` and exact `tracks`/`albums`/`playlist_items` rows and sums.
- `user_split` and `machine_quarantined` flip invalidated machine `selected = true` `recording_id` evidence rows to `selected = false, direction = 'conflicts'`, leaving no orphaned selected `recording_id` claims or `NOT selected AND direction = 'supports'` violations.
- `daily_only` weak anchor (`daily_unknown`) rebinds cleanly when later corroborated via `apple_music`/`purchased`, and defers on `description_conflict`.
- Playlist-item anchor defers on `position_shifted`; activity-only rows without durable anchors are rejected with `non_durable_anchor`.
- Idempotent retry: duplicate `event_id` does not increment `revision`; interrupted/failed rebuild preserves `decisions/<library_id>.json` and `current.json`.
- Undo recomputation: retracting `separate(A, B)` restores machine grouping or unblocks a previously blocked `group(A, B)`; retracting `group` restores machine status.
- Store epoch reset: deleting all corrections and creating a new edit (`revision = 1`, new `store_id`) registers as pending against an older snapshot stamped `revision = 5`.
- Conservation: `activity_ms`, `plays`, `skips`, `reported_ms`, track count, album count, and playlist occurrence count are unchanged with vs without decisions.
- Privacy & controls: `0600`/`0700` permissions on `library-identity.json` and `decisions/<library_id>.json`; `removeCorrections` moves only the decision file to Trash and keeps snapshots intact; `just privacy` passes with zero leaks.

---

## 7. Open Product Decisions for User Confirmation

1. **Single vs multiple libraries per `<data_root>`:** This spec stores one active `library-identity.json` per `<data_root>` and namespaces decision files as `decisions/<library_id>.json` so multiple libraries never cross-contaminate. Should Phase 6 UI include a library switcher in one `<data_root>`, or strictly one library per `<data_root>` (requiring a separate `--data-dir` for another person's export)?
2. **Importing from a brand-new export path when `library-identity.json` exists:** Should the app always prompt (*Update existing library* vs *Start separate library*), or default to updating the existing library with a visible override?
3. **`daily_unknown` as a weak anchor:** Should persistent edits be allowed on unlinked `daily_only` tracks (with strict `expected_evidence` and alias rebinding), or restricted strictly to `apple_music`, `purchased`, and `library` anchors until Daily Tracks links to a library item?
4. **Overriding a `separate` with a `group`:** This spec enforces `cannot-link wins` and requires atomic `retract(separate_id) + group(...)` to merge previously separated tracks. Confirm whether the UI should surface a one-click *"Replace separation with group"* confirmation that emits that atomic pair.
5. **"Remove All Data" in Settings:** Deleting snapshots currently preserves saved corrections. Confirm whether Settings should offer a separate *"Remove saved corrections"* button (default) plus an unchecked-by-default *"Also remove saved corrections"* option inside *Remove All Data*.
6. **`normalization_version` bumps:** When normalization rules change, should decisions with matching raw normalized keys silently re-verify, or always defer (`deferred_normalization_changed`) until re-reviewed? (This spec recommends deferring for safety.)

---

## 8. Proposed `PLAN.md` Phase 6 Text (for T9 merge)

Replace the bullet contract under `### 6. Add manual corrections after measuring residual errors` in `PLAN.md` with:

- Follow [docs/phase6-decision-contract.md](docs/phase6-decision-contract.md). Scope edits to an opaque random UUIDv4 `library_id` stored in owner-only `analysis/local/library-identity.json` (never derived from export path, snapshot UUID, account, or device identifiers). Record `libraryId` and aggregate `decisions` revision summary as optional fields under manifest v3 and in DuckDB `metadata`.
- Store user decisions outside immutable snapshots in one owner-only (`0600`/`0700`) atomic JSON event log per library at `analysis/local/decisions/<library_id>.json`, keyed by `(store_id, revision)` with idempotent `event_id` entries. Keep Swift as sole writer under `SnapshotDataControls.exclusive(root)` (using POSIX `O_CREAT | O_EXCL | O_NOFOLLOW` `0600` temp files + atomic `rename`) and Python read-only, writing replay outcomes only into snapshot-local `decision_applications`. No second database and no Apple Music writes.
- Anchor members using typed namespaces (`apple_music`, `purchased`, `library`, `catalog_album`/`library_album`, `catalog_artist`/`library_artist`, composite `playlist_item`, and optionally weak `daily_unknown` for unlinked `daily_only` rows). Keep activity-only rows without durable anchors review-only. Verify structured normalized `expected_evidence` (no cross-language SHA-256 key-hashing layer) before applying any member; defer entire decisions on missing, conflicting, shifted, or contradictory anchors.
- Apply `decisions.apply` after catalog/daily linking and before `activity_links`/`allocate_days`, storing machine status separately from `decision_source`. Enforce `separate`/`split` cannot-link constraints across transitive groups (quarantining unresolved machine components rather than guessing prefixes), flip superseded machine `selected = true` `recording_id` evidence rows to `selected = false, direction = 'conflicts'`, scope `snapshot.validate()` machine-only checks accordingly, recompute from scratch on `retract` (`undo`), and preserve exact fact totals and release rows.
- Keep live UI views strictly on the active snapshot generation: preview edits read-only, pin rebuilds to `(store_id, revision)` via `ImportService` and `SnapshotGeneration`, preserve pending edits on failure/cancellation, distinguish pending-rebuild from deferred/blocked outcomes, and expose Trash-based correction removal in `SnapshotDataControls` separately from snapshot deletion. Extend `privacy_check.py` for `library-identity.json`, `decisions/`, and decision writer permissions when Phase 6 lands.
