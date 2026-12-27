# DuckDB cutover

Run four concurrent Pi workers on Fireworks DeepSeek V4.1 Flash 1214 Ultrafast in one checkout. Wait for all four reports before integration.

## storage

Own analysis/ only. Implement the detail tables below from the reconciled day rows and coverage, including demo and empty data, plus synthetic Python tests. Preserve album_title already landed. Make the unified app pipeline capable of publishing only the database for core data. Keep standalone report CLI support and optional reports. Eliminate unnecessary core JSON writes where practical. Swift publication will omit any remaining staged core reports. Ensure songs and available library data persist in DB. Verify focused Python tests.

## startup

Own App/, Core/ (except ReplayArchive and EraPeriodReader), Artwork/, Charts/ and matching tests. Implement DB launch and DashboardStore bootstrap with archive boundaries and filters, avoid full raw hydration at startup as far as feasible, preserve Calendar and navigation correctness. Make ListeningDatabaseLocation.url(beside:) accept database path directly. Remove startup MusicDetailIndex warming. Update main, settings, artwork and path guards. Coordinate via contract below. Own SnapshotValidator only if defined under your directories.

## detail

Own Features/ and matching tests. Replace days.json dependence in Calendar, DayDetail and MusicDetail including artists, albums and songs with DB queries against contract below. Query selected day on demand and scope detail reads where possible. Preserve exact coverage, attribution and links. Adapt Songs and Library loaders plus feature path guards and messages to database URL. Avoid eager index loads and new JSON fallbacks. Startup worker removes index warming. Add synthetic DB regression tests.

## publication

Own macos/Sources/ListeningHistory/Import/, Core/ReplayArchive and EraPeriodReader if needed, corresponding tests, scripts/, justfile, macos scripts and run.command, README. Implement database-only core publication, validation, current resolution, data controls and demo/launch tooling. Return listening.duckdb URL from current and publish, keep signatures. Do not require dashboard/days/songs/library_insights JSON at any point for app imports. Exclude these staged files from published generations, removing only known disposable staged duplicates after successful DB creation. Preserve optional WIP functionality, cancellation and atomicity. Own SnapshotValidator if defined in Import. Add synthetic publication tests.

Use synthetic fixtures only. Swift workers finish their edits and regression tests without launching separate builds. The coordinator runs the combined Swift suite after all workers finish.

Shared contract
- Current and publish return the real listening.duckdb URL. DashboardStore.load(path:) accepts it and sourcePath is that path. ListeningDatabaseLocation.url(beside:) accepts it. Keep existing API signatures. Existing explicit standalone JSON tests may keep isolated fixture paths. No new fallback logic. Current manifest and database schema version 1. Preserve immutable snapshots and atomic current.json.
- Add day_detail(local_date VARCHAR, position BIGINT, title VARCHAR, album VARCHAR, artist VARCHAR, genre VARCHAR, reason VARCHAR, milliseconds BIGINT, plays BIGINT, skips BIGINT, play_source VARCHAR) with zero-based position per date, nullable fields as DayDetailRow. day_play_coverage(available BOOLEAN, through VARCHAR, matched_day_rows BIGINT, unmatched_day_rows BIGINT, ambiguous_keys BIGINT, unavailable_reason VARCHAR) zero or one row. Exact same day semantics as days report. Never infer plays, preserve missing vs zero. Use cached read-only database handles in Swift.
- No new pipeline flags required. Production app imports may omit all four core reports. Keep WIP optional. No Overview redesign.

## Integration gate

Review combined diff, verify a synthetic import opens with no core JSON and that date, artist, album and song totals reconcile. Run just check once with Xcode and UV_OFFLINE=1. Report remaining dependencies and failures.
