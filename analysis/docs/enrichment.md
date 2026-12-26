# Optional Offline-First Metadata Enrichment Layer

`analysis/amstats/identity/enrichment.py` provides an opt-in, standard-library metadata enrichment overlay for Apple Music exports. It never mutates `amstats.reports.dashboard`, `amstats.ingestion.library`, `analysis/local/dashboard.json`, or any raw export file under `temp/`. All network access is **disabled by default** and gated behind `--enable-network` plus environment-only credentials.

No live personal queries were executed while building or testing this module.

---

## 1. Design Principles

- **Offline-first & non-destructive:** Default runs execute in `offline_dry_run` mode, consult only local export files and the optional persistent cache, and emit a **separate overlay snapshot** (default `analysis/local/enrichment/overlay.json`).
- **Exact millisecond conservation:** Every positive integer `AUDIO` `PLAY_END` event with a valid local timestamp is preserved unchanged (`baselineConservation.exactMatch == true`).
- **Zero guessed attribution or inferred genres:** Missing, conflicting, or umbrella-only metadata remains `null`. Apple Music's umbrella `"Music"` tag is stripped from canonical `genreNames` so a track tagged only `["Music"]` records `returned_no_usable_genre` with `genre: null`.
- **Independent state dimensions:** Local export states are never conflated with Apple Music catalog states.
- **Zero private/credential leaks:** Stdout and aggregate summary JSON contain counts, milliseconds, percentages, and boolean credential presence only. Credentials are read strictly from environment variables, redacted from errors, and never persisted to cache or outputs.
- **Stdlib-only module:** Implemented with Python >= 3.13 standard library only (the shared analysis project also declares DuckDB/Polars for other reports).

---

## 2. Independent State Taxonomy (Missing Locally vs. Apple Music Catalog)

Each grouped overlay row and aggregate breakdown reports five orthogonal dimensions:

| Dimension | Values | Semantics |
| --- | --- | --- |
| **`exportMatchState`** | `unique_match`, `ambiguous_match`, `unmatched_not_in_library`, `unmatched_missing_title_or_album` | Exact normalized `(Song Name, Album Name)` outcome against local `Library Tracks` snapshot only. |
| **`exportGenreState`** | `present`, `missing_on_matched_track`, `unavailable_due_to_match` | Genre availability in local `Library Tracks` snapshot only. |
| **`appleCatalogLookupState`** | `not_needed_baseline_complete`, `no_link_missing_song_name`, `no_link_no_daily_id`, `unchecked_uncached`, `failed_lookup`, `inconclusive_collision`, `storefront_miss`, `returned_record` | Storefront-scoped Apple Music catalog lookup outcome for unattributed events. |
| **`appleCatalogGenreState`** | `returned_genre`, `returned_no_usable_genre`, `not_applicable` | Whether a validated returned catalog record contained at least one non-umbrella canonical genre (excluding `"Music"`). |
| **`appleCatalogSource`** | `live`, `cache`, `none` | Whether the lookup state came from a live API call in the current run, the local persistent cache, or neither. |

> **Critical semantic boundary:** `storefront_miss` means the queried catalog ID was not returned by the single configured storefront endpoint (`/v1/catalog/{storefront}/songs`). It **never** implies global Apple Music catalog absence, unavailability in other storefronts, historical delisting certainty, or local download status.

---

## 3. Verified Official API Documentation & Provider Evaluation

### A. Apple Music Catalog API (Primary Provider)
- **Batch ID endpoint:** `GET https://api.music.apple.com/v1/catalog/{storefront}/songs?ids=...`
- **Batch limit:** Maximum **300** song IDs per request (`enrichment.py` defaults conservatively to `100`, configurable `1..300`).
- **Optional ISRC filter helper:** `GET .../songs?filter[isrc]=...` (maximum **25** ISRCs per request; multiple editions may be returned per ISRC and require collision rejection).
- **Key attributes:** `name`, `artistName`, `albumName`, `genreNames`, `durationInMillis`, `isrc`, `releaseDate`.
- **Authentication & credentials:** Requires a **MusicKit developer token** (`Authorization: Bearer <JWT>`) signed with **`ES256`** (ECDSA P-256 + SHA-256), header `kid` (10-char Key ID), payload `iss` (10-char Team ID), `iat`, and `exp` (max validity **6 months** / `15,777,000` seconds). Catalog endpoints do **not** require a `Music-User-Token`. Generating a MusicKit `.p8` key requires an active Apple Developer Program membership.
  - Environment variable: **`APPLE_MUSIC_DEVELOPER_TOKEN`** (pre-signed JWT; never stored in repo or cache).
- **Rate limits & errors:** Retries `429 Too Many Requests` (honoring `Retry-After`) and `5xx` with exponential backoff; aborts safely on `401`/`403` without echoing the token.
- **Privacy footprint:** Sends only numeric public catalog song IDs and storefront code (`--storefront`). Does not transmit timestamps, play durations, titles, or account identifiers.

### B. MusicBrainz API v2 (Optional Fallback — Metadata & CC0 Genres)
- **Endpoints:** `GET https://musicbrainz.org/ws/2/isrc/{isrc}?inc=genres+tags+artist-credits+releases&fmt=json` (and recording search `/ws/2/recording`).
- **Mandatory `User-Agent`:** Descriptive app name, version, and contact URL or email (anonymous/default clients are blocked or throttled).
  - Environment variable: **`MUSICBRAINZ_USER_AGENT`**.
- **Rate limit:** Strictly **<= 1 request per second** per IP (adapter enforces `>= 1.05s` spacing); overload/throttling returns **`503 Service Unavailable`** (and `429` in some bot-mitigation paths).
- **License:** Core database is **CC0** (public domain); live API is free for non-commercial use (supplementary replication feeds use CC BY-NC-SA).
- **Feasibility & safety:** Best suited as a low-volume fallback when an **ISRC** exists (e.g., from Apple Music catalog responses or `Import Tracks`). Rejects multi-artist collisions on a single ISRC (`collision_rejected`). Keeps `genres` separate from Apple Music `genreNames` and places `tags` under `folksonomyTags`.

### C. Last.fm API (Optional Fallback — Folksonomy Tags Only)
- **Endpoints:** `track.getTopTags` (implemented by MBID in `LastFmClient`) and `track.getInfo`.
- **Authentication & credentials:** Free API key from a registered Last.fm application.
  - Environment variable: **`LASTFM_API_KEY`**.
- **Rate limit & errors:** Official ToS caps average request rate (<= 5 req/sec average; adapter enforces `>= 0.25s`). API returns JSON error **`29`** (rate limit exceeded) and **`26`** (suspended key — aborts immediately without leaking key).
- **License & ToS:** Non-commercial use unless licensed in writing; caching expected; identifiable `User-Agent` recommended.
- **Strict tag separation:** Last.fm returns **crowd-sourced folksonomy tags** (mood, era, subjective labels). `LastFmClient` stores them strictly in `folksonomyTags` and **always** sets `genre: null` and `genreNames: []` so Last.fm tags never contaminate canonical genres.

---

## 4. Linking, Persistent Cache & Collision Rejection

### Daily Track ID Linker (`Play History Daily Tracks.csv`)
Only strictly numeric catalog IDs (`^\d{1,20}$`) are accepted. Any key mapping to more than one distinct numeric ID is discarded and counted as a collision:
1. **Tier 1 (`daily_utc_date_title_dur`):** `(UTC date, normalized title, exact play duration ms)` -> unique numeric ID.
2. **Tier 2 (`daily_utc_date_title`):** `(UTC date, normalized title)` -> unique numeric ID.
3. **Tier 3 (`daily_utc_date_hour_dur`, opt-in via `--include-date-hour-dur`):** `(UTC date, UTC hour, exact play duration ms)` -> unique numeric ID, `ITUNES_STORE_CONTENT` only.

No uncorroborated title-only or album-only fallback is used.

### Response Collision Rejection
Before accepting any cached or live Apple Music catalog record:
- Non-empty `artistName` required (`missing_catalog_artist`).
- Normalized title (with smart-quote/dash/zero-width folding) must match local `Song Name` when present (`title_collision`).
- If Daily Tracks supplies a unique artist description for the ID, normalized artist must agree (`artist_conflict_with_daily_tracks`).
- If both `durationInMillis` and local `Media Duration In Milliseconds` are present, `|catalog - media| <= duration_tolerance_ms` (default `5000 ms`, else `duration_mismatch`).
- Rejected entries record `appleCatalogLookupState: "inconclusive_collision"`, retain `artist: null, genre: null`, and log rejection reason counts.

### Persistent Local Cache
- Default path: `analysis/local/enrichment/cache.json` (gitignored via `analysis/.gitignore` `/local/`).
- Schema version `1`, atomic write (`mkstemp` + `fsync` + `os.replace`).
- Default TTLs: `30d` for `ok`, `7d` for `not_found` (`storefront_miss`), `1h` for `error` (`failed_lookup`). Supports `allow_stale=True` for offline inspection.
- Stores sanitized metadata attributes and `folksonomyTags` only — never HTTP headers or credentials.

---

## 5. Offline Dry-Run Results on Local Export (`temp/`)

Executed strictly offline (`enable_network=False`, zero HTTP calls, all credential env vars `false`). All `102,024` rows in `Play History Daily Tracks.csv` (`2021-10-08`..`2026-10-25`, `1` storefront country) carry numeric catalog IDs (`11,315` unique; `78` unsplit descriptions). Collision keys safely dropped: `daily_utc_date_title_dur=14`, `daily_utc_date_title=406`, `daily_utc_date_hour_dur=22`.

Exact millisecond conservation verified: **`172,949` events / `13,280,322,659 ms` (`3,688h59m`)**, `exactMatch = true`.

### Eligible Catalog ID Coverage

| Configuration | All-Time Unique IDs | 30d Unique IDs | Batches (@100 / @300) | All-Time Eligible Events / Time (% of Unk) | 30d Eligible Events / Time (% of Unk) |
| --- | ---: | ---: | ---: | ---: | ---: |
| **Default (Tier 1+2)** | 5,996 | 524 | 60 / 20 | 18,355 ev / `305h06m` (`1,098,369,133 ms`, **51.70%**) | 1,204 ev / `9h25m` (`33,906,116 ms`, **52.78%**) |
| **Opt-in (Tier 1+2+3)** | 6,186 | 532 | 62 / 21 | 18,864 ev / `333h22m` (`1,200,139,909 ms`, **56.49%**) | 1,215 ev / `10h08m` (`36,498,212 ms`, **56.82%**) |

All `871` baseline `ambiguous_match` events (`51,563,939 ms`, `14h19m`) also have numeric catalog IDs present in `Library Tracks`.

### Independent Export vs. Apple Catalog State Breakdown (All Time, Default Tier 1+2)

| Dimension | State | Events | Milliseconds | Hours |
| --- | --- | ---: | ---: | ---: |
| `exportMatchState` | `unique_match` | 147,826 | 11,155,912,635 | 3,098h52m |
| `exportMatchState` | `unmatched_not_in_library` | 21,075 | 1,270,914,117 | 353h02m |
| `exportMatchState` | `unmatched_missing_title_or_album` | 3,177 | 801,931,968 | 222h46m |
| `exportMatchState` | `ambiguous_match` | 871 | 51,563,939 | 14h19m |
| `exportGenreState` | `present` | 147,826 | 11,155,912,635 | 3,098h52m |
| `exportGenreState` | `unavailable_due_to_match` | 25,123 | 2,124,410,024 | 590h07m |
| `appleCatalogLookupState` | `not_needed_baseline_complete` | 147,826 | 11,155,912,635 | 3,098h52m |
| `appleCatalogLookupState` | `unchecked_uncached` | 18,355 | 1,098,369,133 | 305h06m |
| `appleCatalogLookupState` | `no_link_missing_song_name` | 3,155 | 633,285,086 | 175h55m |
| `appleCatalogLookupState` | `no_link_no_daily_id` | 3,613 | 392,755,805 | 109h06m |
| `appleCatalogGenreState` | `not_applicable` | 172,949 | 13,280,322,659 | 3,688h59m |
| `appleCatalogSource` | `none` | 172,949 | 13,280,322,659 | 3,688h59m |

Last 30 days (`2026-10-01`..`2026-10-30`, `462,345,284 ms` total, `64,239,310 ms` / `17h51m` baseline unknown):
- `exportMatchState`: `unique_match` `7,602` ev (`398,105,974 ms`), `unmatched_not_in_library` `1,579` ev (`51,198,420 ms`), `unmatched_missing_title_or_album` `109` ev (`11,198,811 ms`), `ambiguous_match` `46` ev (`1,842,079 ms`).
- `appleCatalogLookupState` (Tier 1+2): `not_needed_baseline_complete` `7,602` ev (`398,105,974 ms`), `unchecked_uncached` `1,204` ev (`33,906,116 ms`), `no_link_no_daily_id` `421` ev (`19,134,383 ms`), `no_link_missing_song_name` `109` ev (`11,198,811 ms`).

Full cross-tabs and grouped overlays are written solely to ignored `analysis/local/enrichment/` (`overlay.json`, `overlay_tier123.json`, `summary_tier12.json`, `summary_tier123.json`).

---

## 6. CLI Usage

```sh
# Safe offline dry run (default; zero network calls)
env PYTHONPATH=analysis uv run --project analysis python -m amstats.identity.enrichment \
  --input temp \
  --cache analysis/local/enrichment/cache.json \
  --output analysis/local/enrichment/overlay.json \
  --summary-output analysis/local/enrichment/summary.json

# Opt-in live Apple Music batch lookup (requires paid Developer ES256 JWT)
set -x APPLE_MUSIC_DEVELOPER_TOKEN "<pre-signed-es256-jwt>"
env PYTHONPATH=analysis uv run --project analysis python -m amstats.identity.enrichment \
  --input temp \
  --storefront us \
  --batch-size 100 \
  --max-batches 5 \
  --enable-network

# Mock-network unit tests (zero live HTTP)
uv run --project analysis python analysis/tests/test_enrichment.py
```

---

## 7. Limitations

- **Apple Developer requirement:** Live Apple Music Catalog API requests require a pre-signed `ES256` developer token from a paid Apple Developer Program account (JWT valid <= 6 months).
- **5-day Daily Tracks export lag:** `Play History Daily Tracks.csv` ends `2026-10-25` while `Play Activity.csv` runs through `2026-10-30`, leaving recent plays unlinked (`no_link_no_daily_id`) until a newer export includes them.
- **Storefront scoping:** Catalog availability and `genreNames` vary by storefront; a `storefront_miss` never implies global absence or local download status.
- **Non-catalog & stream aggregates:** `AGGREGATE_NON_CATALOG_PLAY_TIME` (`175h55m`, `no_link_missing_song_name`) and blank-album `STREAM` rows (`46h31m`) cannot be linked to Apple Music catalog IDs.
- **Fallback scope:** `MusicBrainzClient` and `LastFmClient` are implemented and mock-tested as standalone adapters rather than invoked automatically in the batch pipeline, preventing accidental transmission of metadata or high-latency `1 req/sec` runs.

---

*Signed: Gemini Helium (offline-first enrichment layer)*
