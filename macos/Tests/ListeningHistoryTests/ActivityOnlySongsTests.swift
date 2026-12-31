import AppKit
import DuckDB
import XCTest
@testable import ListeningHistory

final class ActivityOnlySongsTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("activity-only-songs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private static let cacheLock = NSLock()
    private static nonisolated(unsafe) var cachedMixedURL: URL?

    private func writeSnapshotWithActivityOnlyAndInferred(to url: URL) throws {
        Self.cacheLock.lock()
        defer { Self.cacheLock.unlock() }
        if let cached = Self.cachedMixedURL, FileManager.default.fileExists(atPath: cached.path) {
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.copyItem(at: cached, to: url)
            return
        }
        let cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("activity-only-shared-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let cached = cacheDir.appendingPathComponent("mixed.duckdb")
        try buildSnapshotWithActivityOnlyAndInferred(to: cached)
        Self.cachedMixedURL = cached
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.copyItem(at: cached, to: url)
    }

    private func buildSnapshotWithActivityOnlyAndInferred(to url: URL) throws {
        // Standalone track with recording_reason = 'activity_only', recording_id = NULL,
        // artist nullable, preserving title and album (no new view flags).
        // Also includes an inferred-only library track AND a mixed confirmed+inferred song.
        try DuckDBTestFixture.writeV2Database(
            to: url,
            activityRows: [
                // Confirmed song with confirmed plays
                V2ActivityRow(
                    date: "2024-02-01",
                    artist: "Artist A",
                    title: "Confirmed Song",
                    album: "Album A",
                    milliseconds: 180_000,
                    itemType: "ITUNES_STORE_CONTENT",
                    matchReason: "release_match",
                    trackID: 1
                ),
                // Standalone activity_only track (artist nil, title & album preserved)
                V2ActivityRow(
                    date: "2024-02-02",
                    artist: nil,
                    title: "Reported Only Song",
                    album: "Reported Album",
                    milliseconds: 120_000,
                    itemType: "ITUNES_STORE_CONTENT",
                    matchReason: "activity_only",
                    trackID: 2,
                    trackRecordingReason: "activity_only"
                ),
                // Inferred local music only (anonymous aggregate matched by exact unique media length)
                V2ActivityRow(
                    date: "2024-02-02",
                    artist: "Local Artist",
                    title: "Inferred Only Song",
                    album: "Local Album",
                    milliseconds: 210_000,
                    itemType: "AGGREGATE_NON_CATALOG_PLAY_TIME",
                    matchReason: "local_duration_inferred",
                    trackID: 3
                ),
                // Mixed confirmed + inferred local music on the same song
                V2ActivityRow(
                    date: "2024-02-03",
                    artist: "Mixed Artist",
                    title: "Mixed Song",
                    album: "Mixed Album",
                    milliseconds: 100_000,
                    itemType: "ITUNES_STORE_CONTENT",
                    matchReason: "release_match",
                    trackID: 4
                ),
                V2ActivityRow(
                    date: "2024-02-03",
                    artist: "Mixed Artist",
                    title: "Mixed Song",
                    album: "Mixed Album",
                    milliseconds: 90_000,
                    itemType: "AGGREGATE_NON_CATALOG_PLAY_TIME",
                    matchReason: "local_duration_inferred",
                    trackID: 4
                )
            ],
            countRows: [
                V2DailyCountRow(sourceDay: "2024-02-01", localDay: "2024-02-01", artist: "Artist A", title: "Confirmed Song", plays: 3, skips: 1, trackID: 1),
                V2DailyCountRow(sourceDay: "2024-02-03", localDay: "2024-02-03", artist: "Mixed Artist", title: "Mixed Song", plays: 2, skips: 0, trackID: 4)
            ],
            dailyAvailability: "available"
        )
    }

    func testSongsReaderAndScopedBrowseHandleActivityOnlyAndInferredSongs() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeSnapshotWithActivityOnlyAndInferred(to: url)

        let archive = try XCTUnwrap(SongsDatabaseReader.read(url))
        let confirmed = try XCTUnwrap(archive.songs.first { $0.id == "track:1" })
        let activityOnly = try XCTUnwrap(archive.songs.first { $0.id == "track:2" })
        let inferredOnly = try XCTUnwrap(archive.songs.first { $0.id == "track:3" })
        let mixed = try XCTUnwrap(archive.songs.first { $0.id == "track:4" })

        XCTAssertFalse(confirmed.isActivityOnly)
        XCTAssertFalse(confirmed.hasInferredLocalListening)
        XCTAssertEqual(confirmed.inferredActivityMilliseconds, 0)

        XCTAssertTrue(activityOnly.isActivityOnly)
        XCTAssertEqual(activityOnly.recordingReason, "activity_only")
        XCTAssertNil(activityOnly.recordingID)
        XCTAssertNil(activityOnly.artist)
        XCTAssertEqual(activityOnly.title, "Reported Only Song")
        XCTAssertEqual(activityOnly.albumTitle, "Reported Album")
        XCTAssertEqual(activityOnly.totalMilliseconds, 120_000)
        XCTAssertTrue(activityOnly.hasUnknownPlayCounts)

        XCTAssertFalse(inferredOnly.isActivityOnly)
        XCTAssertTrue(inferredOnly.hasInferredLocalListening)
        XCTAssertEqual(inferredOnly.inferredActivityMilliseconds, 210_000)
        XCTAssertEqual(inferredOnly.totalMilliseconds, 210_000)
        XCTAssertTrue(inferredOnly.hasUnknownPlayCounts)

        XCTAssertTrue(mixed.hasInferredLocalListening)
        XCTAssertEqual(mixed.inferredActivityMilliseconds, 90_000)
        XCTAssertEqual(mixed.totalMilliseconds, 190_000)
        XCTAssertEqual(mixed.totalPlays, 2)
        XCTAssertFalse(mixed.hasUnknownPlayCounts)

        // Explorer discoverability and sorting
        let index = SongExplorerIndex(archive.songs)
        XCTAssertEqual(index.results(query: "reported only", sort: .time).map(\.id), ["track:2"])
        XCTAssertEqual(index.results(query: "", sort: .time).map(\.id), ["track:3", "track:4", "track:1", "track:2"])
        // Known plays sort ahead of unknown plays when sorting by plays
        let byPlays = index.results(query: "", sort: .plays).map(\.id)
        XCTAssertEqual(Array(byPlays.prefix(2)), ["track:1", "track:4"])

        // Scoped browse preserves flags and album on time measure
        let selection = HomeSelection(
            startDate: "2024-02-01",
            endDate: "2024-02-03",
            artist: .none,
            measure: .songs,
            scope: .allTime,
            activityCoverage: .full,
            dailyTracksCoverage: .full
        )
        let scoped = try ListeningDatabase.scopedSongs(at: url, selection: selection)
        let scopedActivityOnly = try XCTUnwrap(scoped.first { $0.id == "track:2" })
        let scopedMixed = try XCTUnwrap(scoped.first { $0.id == "track:4" })
        XCTAssertTrue(scopedActivityOnly.isActivityOnly)
        XCTAssertEqual(scopedActivityOnly.albumTitle, "Reported Album")
        XCTAssertEqual(scopedMixed.inferredActivityMilliseconds, 90_000)
    }

    @MainActor
    func testSongViewsDisplayConciseIndicatorsAndHonestUnknownCounts() {
        _ = NSApplication.shared
        let activityOnly = SongRecord(
            id: "track:2",
            title: "Reported Only Song",
            artist: nil,
            months: [
                SongMonth(month: "2024-01", plays: 0, skips: 0, milliseconds: 60_000),
                SongMonth(month: "2024-02", plays: 0, skips: 0, milliseconds: 60_000)
            ],
            albumTitle: "Reported Album",
            recordingReason: "activity_only"
        )
        let mixed = SongRecord(
            id: "track:4",
            title: "Mixed Song",
            artist: "Mixed Artist",
            months: [SongMonth(month: "2024-02", plays: 2, skips: 1, milliseconds: 190_000)],
            albumTitle: "Mixed Album",
            inferredActivityMilliseconds: 90_000
        )

        let cell = SongListCellView(frame: NSRect(x: 0, y: 0, width: 420, height: 52))
        cell.configure(song: activityOnly, sort: .plays)
        XCTAssertEqual(cell.metricsLabel.stringValue, "—")
        XCTAssertFalse(cell.metricsLabel.stringValue.contains("0 play"))

        cell.configure(song: activityOnly, sort: .time)
        XCTAssertEqual(cell.metricsLabel.stringValue, FormatSupport.formatDuration(milliseconds: 120_000))

        cell.configure(song: mixed, sort: .plays)
        XCTAssertEqual(cell.metricsLabel.stringValue, "2 plays")

        let detail = SongDetailView(frame: NSRect(x: 0, y: 0, width: 480, height: 420))
        detail.update(song: activityOnly)
        XCTAssertFalse(detail.summaryLabel.stringValue.contains("0 plays"))
        XCTAssertTrue(detail.artistLabel.stringValue.contains("Reported Album"))
        XCTAssertFalse(detail.missingMetadataChip.isHidden)
        XCTAssertTrue(detail.inferredLocalChip.isHidden)

        detail.update(song: mixed)
        XCTAssertTrue(detail.summaryLabel.stringValue.contains("2 plays"))
        XCTAssertFalse(detail.inferredLocalChip.isHidden)
        XCTAssertTrue(detail.missingMetadataChip.isHidden)

        let monthRow = SongMonthRowView(frame: NSRect(x: 0, y: 0, width: 400, height: 30))
        monthRow.configure(entry: SongMonth(month: "2024-02", plays: 0, skips: 0, milliseconds: 60_000), maxPlays: 0, isPeak: false, isLast: true, playsUnavailable: true)
        XCTAssertFalse(monthRow.accessibilityLabel()?.contains("0 play") == true)
    }

    func testCoverageBreakdownSeparatesUnconfirmedReleaseAndInferredLocalWithoutDoubleCounting() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeSnapshotWithActivityOnlyAndInferred(to: url)

        let query = ListeningQuery(startDate: "2024-02-01", endDate: "2024-02-03")
        let (summary, breakdown) = try ListeningDatabase.withReadOnlySession(at: url) { session in
            (
                try session.load(query: query),
                try session.activityCoverageBreakdown(query: query)
            )
        }

        // Confirmed: track 1 (180k) + track 4 confirmed (100k) = 280k (2 events)
        XCTAssertEqual(breakdown.linked, .init(milliseconds: 280_000, eventCount: 2))
        // Unconfirmed release (activity_only): track 2 (120k, 1 event)
        XCTAssertEqual(breakdown.unconfirmedRelease, .init(milliseconds: 120_000, eventCount: 1))
        // Inferred local music: track 3 (210k) + track 4 inferred (90k) = 300k (2 events)
        XCTAssertEqual(breakdown.inferredLocal, .init(milliseconds: 300_000, eventCount: 2))
        XCTAssertEqual(breakdown.unlinkedNonCatalog, .zero)
        XCTAssertEqual(breakdown.unlinkedStream, .zero)
        XCTAssertEqual(breakdown.unlinkedOther, .zero)
        XCTAssertEqual(breakdown.totalMilliseconds, 700_000)
        XCTAssertEqual(breakdown.totalEventCount, 5)
        XCTAssertEqual(breakdown.totalMilliseconds, summary.durationMilliseconds)

        // Zero raw SQL column names or internal enum codes in user-facing copy
        let copy = [breakdown.explanationText, breakdown.namedMissingMetadataNote ?? "", ListeningActivityCoverageBreakdown.inferredLocalRowSubtitle].joined(separator: " ")
        for forbidden in ["track_id", "direct_recording_id", "recording_id", "recording_reason", "activity_only", "local_duration_inferred", "AGGREGATE_NON_CATALOG_PLAY_TIME", "TIMED_METADATA_PING"] {
            XCTAssertFalse(copy.contains(forbidden), "User-facing copy leaked internal token: \(forbidden)")
        }
        XCTAssertFalse(breakdown.explanationText.contains("exact unique media length"))
        XCTAssertTrue(breakdown.explanationText.contains("exact full media length"))
        XCTAssertTrue(breakdown.explanationText.contains("one song"))
        XCTAssertTrue(breakdown.explanationText.contains("duplicate entries"))
        XCTAssertFalse(ListeningActivityCoverageBreakdown.inferredLocalRowSubtitle.contains("exact unique media length"))
        XCTAssertTrue(ListeningActivityCoverageBreakdown.inferredLocalRowSubtitle.contains("exact full media length"))
        XCTAssertTrue(ListeningActivityCoverageBreakdown.inferredLocalRowSubtitle.contains("duplicate entries"))
        XCTAssertTrue(breakdown.explanationText.contains("unconfirmed release"))
    }

    func testInferredDirectRecordingAcrossDuplicateTracksAndStandaloneInferred() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("listening.duckdb")

        // Confirmed recording 42 shared by two same-duration local tracks (10 & 11),
        // with confirmed playback on track 10 plus inferred aggregate listening linked
        // directly to recording 42 (track_id = NULL, match_reason = 'local_duration_inferred').
        // Also includes a standalone inferred track (track 20, recording_id = NULL) with
        // no confirmed release, plus a standalone inferred track whose recording_reason
        // is 'activity_only' (track 21) to verify single-counting in inferredLocal.
        try DuckDBTestFixture.writeV2Database(
            to: url,
            activityRows: [
                // Confirmed play on release 10 of recording 42
                V2ActivityRow(
                    date: "2024-03-01",
                    artist: "Dup Artist",
                    title: "Shared Song",
                    album: "Album One",
                    milliseconds: 100_000,
                    itemType: "ITUNES_STORE_CONTENT",
                    matchReason: "release_match",
                    recordingID: 42,
                    trackID: 10
                ),
                // Confirmed play on release 11 of recording 42 (same duration)
                V2ActivityRow(
                    date: "2024-03-01",
                    artist: "Dup Artist",
                    title: "Shared Song",
                    album: "Album Two",
                    milliseconds: 50_000,
                    itemType: "ITUNES_STORE_CONTENT",
                    matchReason: "release_match",
                    recordingID: 42,
                    trackID: 11
                ),
                // Inferred aggregate listening linked via direct_recording_id (track_id = NULL)
                V2ActivityRow(
                    date: "2024-03-02",
                    artist: "Dup Artist",
                    title: nil,
                    milliseconds: 205_000,
                    itemType: "AGGREGATE_NON_CATALOG_PLAY_TIME",
                    matchReason: "local_duration_inferred",
                    recordingID: 42,
                    forceDirectRecording: true
                ),
                // Standalone inferred song without confirmed release (recording_id = NULL)
                V2ActivityRow(
                    date: "2024-03-02",
                    artist: "Solo Artist",
                    title: "Standalone Inferred",
                    album: "Local Tape",
                    milliseconds: 175_000,
                    itemType: "AGGREGATE_NON_CATALOG_PLAY_TIME",
                    matchReason: "local_duration_inferred",
                    trackID: 20,
                    trackRecordingReason: "standalone"
                ),
                // Standalone inferred song that also has recording_reason = 'activity_only'
                V2ActivityRow(
                    date: "2024-03-03",
                    artist: nil,
                    title: "Activity Only Inferred",
                    album: "Unknown",
                    milliseconds: 80_000,
                    itemType: "AGGREGATE_NON_CATALOG_PLAY_TIME",
                    matchReason: "local_duration_inferred",
                    trackID: 21,
                    trackRecordingReason: "activity_only"
                )
            ],
            countRows: [
                V2DailyCountRow(
                    sourceDay: "2024-03-01",
                    localDay: "2024-03-01",
                    artist: "Dup Artist",
                    title: "Shared Song",
                    plays: 4,
                    skips: 1,
                    recordingID: 42,
                    trackID: 10
                )
            ],
            dailyAvailability: "available"
        )

        // Ensure raw DB state matches the exact contract:
        // direct_recording_id=42 with track_id IS NULL, and standalone track_id=20/21 with recording_id IS NULL.
        let checkDB = try ListeningDatabase.readOnlyDatabase(at: url)
        let checkCon = try checkDB.connect()
        let directCheck = try checkCon.query("""
            SELECT COUNT(*), COUNT(*) FILTER (WHERE track_id IS NULL AND direct_recording_id = 42)
            FROM activity_events
            WHERE match_reason = 'local_duration_inferred' AND direct_recording_id IS NOT NULL
            """)
        XCTAssertEqual(directCheck[0].cast(to: Int64.self)[0], 1)
        XCTAssertEqual(directCheck[1].cast(to: Int64.self)[0], 1)

        // 1. SongsDatabaseReader
        let archive = try XCTUnwrap(SongsDatabaseReader.read(url))
        let sharedSongs = archive.songs.filter { $0.id == "recording:42" }
        XCTAssertEqual(sharedSongs.count, 1)
        let shared = sharedSongs[0]
        XCTAssertEqual(shared.recordingID, 42)
        XCTAssertNil(shared.standaloneTrackID)
        XCTAssertEqual(shared.totalMilliseconds, 355_000)
        XCTAssertEqual(shared.inferredActivityMilliseconds, 205_000)
        XCTAssertTrue(shared.hasInferredLocalListening)
        XCTAssertEqual(shared.totalPlays, 4)
        XCTAssertFalse(shared.hasUnknownPlayCounts)
        XCTAssertEqual(shared.listStatusIndicator, "Includes inferred")
        let sharedExplanation = try XCTUnwrap(shared.inferredLocalExplanation)
        XCTAssertFalse(sharedExplanation.contains("exact unique media length"))
        XCTAssertTrue(sharedExplanation.contains("exact full media length"))
        XCTAssertTrue(sharedExplanation.contains("one song"))
        XCTAssertTrue(sharedExplanation.contains("duplicate entries"))

        let standalone = try XCTUnwrap(archive.songs.first { $0.id == "track:20" })
        XCTAssertNil(standalone.recordingID)
        XCTAssertEqual(standalone.standaloneTrackID, 20)
        XCTAssertFalse(standalone.isActivityOnly)
        XCTAssertTrue(standalone.hasInferredLocalListening)
        XCTAssertEqual(standalone.inferredActivityMilliseconds, 175_000)
        XCTAssertEqual(standalone.totalMilliseconds, 175_000)
        XCTAssertTrue(standalone.hasUnknownPlayCounts)
        XCTAssertEqual(standalone.listStatusIndicator, "Inferred local")
        let standaloneExplanation = try XCTUnwrap(standalone.inferredLocalExplanation)
        XCTAssertFalse(standaloneExplanation.contains("exact unique media length"))
        XCTAssertTrue(standaloneExplanation.contains("exact full media length"))
        XCTAssertTrue(standaloneExplanation.contains("duplicate entries"))

        let activityOnlyInferred = try XCTUnwrap(archive.songs.first { $0.id == "track:21" })
        XCTAssertTrue(activityOnlyInferred.isActivityOnly)
        XCTAssertTrue(activityOnlyInferred.hasInferredLocalListening)
        XCTAssertEqual(activityOnlyInferred.inferredActivityMilliseconds, 80_000)

        // 2. Scoped queries
        let selection = HomeSelection(
            startDate: "2024-03-01",
            endDate: "2024-03-03",
            artist: .none,
            measure: .songs,
            scope: .allTime,
            activityCoverage: .full,
            dailyTracksCoverage: .full
        )
        let scoped = try ListeningDatabase.scopedSongs(at: url, selection: selection)
        let scopedShared = try XCTUnwrap(scoped.first { $0.id == "recording:42" })
        XCTAssertEqual(scopedShared.totalMilliseconds, 355_000)
        XCTAssertEqual(scopedShared.inferredActivityMilliseconds, 205_000)
        XCTAssertTrue(scopedShared.hasInferredLocalListening)
        let scopedStandalone = try XCTUnwrap(scoped.first { $0.id == "track:20" })
        XCTAssertEqual(scopedStandalone.totalMilliseconds, 175_000)
        XCTAssertEqual(scopedStandalone.inferredActivityMilliseconds, 175_000)
        XCTAssertTrue(scopedStandalone.hasInferredLocalListening)

        // 3. Activity coverage breakdown counts each inferred event exactly once
        let query = ListeningQuery(startDate: "2024-03-01", endDate: "2024-03-03")
        let (summary, breakdown) = try ListeningDatabase.withReadOnlySession(at: url) { session in
            (
                try session.load(query: query),
                try session.activityCoverageBreakdown(query: query)
            )
        }
        // Confirmed: track 10 (100k) + track 11 (50k) = 150k (2 events)
        XCTAssertEqual(breakdown.linked, .init(milliseconds: 150_000, eventCount: 2))
        // Track 21 is inferred_local, NOT unconfirmed_release
        XCTAssertEqual(breakdown.unconfirmedRelease, .zero)
        // Inferred: direct_recording_id 42 (205k) + standalone 20 (175k) + track 21 (80k) = 460k (3 events)
        XCTAssertEqual(breakdown.inferredLocal, .init(milliseconds: 460_000, eventCount: 3))
        XCTAssertEqual(breakdown.unlinkedNonCatalog, .zero)
        XCTAssertEqual(breakdown.unlinkedStream, .zero)
        XCTAssertEqual(breakdown.unlinkedOther, .zero)
        XCTAssertEqual(breakdown.totalMilliseconds, 610_000)
        XCTAssertEqual(breakdown.totalEventCount, 5)
        XCTAssertEqual(breakdown.totalMilliseconds, summary.durationMilliseconds)
        XCTAssertFalse(breakdown.explanationText.contains("exact unique media length"))
        XCTAssertTrue(breakdown.explanationText.contains("exact full media length"))
        XCTAssertTrue(breakdown.explanationText.contains("duplicate entries"))

        // 4. Legacy v2 view compatibility (no new columns on v_activity or v_songs_catalog)
        let writeDB = try Database(store: .file(at: url))
        let writeCon = try writeDB.connect()
        try writeCon.execute("""
            CREATE OR REPLACE VIEW v_activity AS
            SELECT a.*, a.local_start::DATE AS local_day, t.album_id,
                   coalesce(t.recording_id, a.direct_recording_id) AS recording_id
            FROM activity_events a LEFT JOIN tracks t ON t.track_id = a.track_id;
            CREATE OR REPLACE VIEW v_song_activity_months AS
            WITH scope AS (
              SELECT * FROM v_month_coverage WHERE basis = 'local' AND measure = 'activity_ms'
            ), monthly AS (
              SELECT date_trunc('month', day)::DATE AS month_start, recording_id, standalone_track_id,
                     CAST(sum(activity_ms) AS BIGINT) AS activity_ms
              FROM v_song_facts WHERE basis = 'local' AND (recording_id IS NOT NULL OR standalone_track_id IS NOT NULL)
              GROUP BY ALL
            ), unresolved AS (
              SELECT DISTINCT date_trunc('month', local_day)::DATE AS month_start
              FROM v_activity WHERE recording_id IS NULL AND track_id IS NULL
            )
            SELECT m.*,
                   coalesce(a.complete, false) AS activity_ms_complete,
                   CASE WHEN coalesce(a.complete, false) THEN 'complete'
                        WHEN coalesce(a.partial_days, 0) > 0 OR coalesce(a.observed_days, 0) > 0 THEN 'partial'
                        ELSE 'unknown' END AS activity_ms_state,
                   coalesce(a.observed_days, 0) AS observed_days,
                   coalesce(a.unknown_days, 0) AS unknown_days,
                   coalesce(a.gap_days, 0) AS gap_days,
                   coalesce(a.outside_range_days, 0) AS outside_range_days,
                   coalesce(a.partial_days, 0) AS partial_days,
                   coalesce(a.required_sources_available, false) AS required_sources_available,
                   u.month_start IS NULL AS attribution_complete
            FROM monthly m
            LEFT JOIN scope a ON m.month_start = a.month_start
            LEFT JOIN unresolved u ON m.month_start = u.month_start;
            """)
        try writeCon.execute("CREATE OR REPLACE TABLE _legacy_catalog AS SELECT * EXCLUDE (recording_status, recording_reason, is_source_only, has_inferred_activity, inferred_activity_ms) FROM v_songs_catalog;")
        try writeCon.execute("DROP VIEW v_songs_catalog; CREATE VIEW v_songs_catalog AS SELECT * FROM _legacy_catalog;")
        try writeCon.execute("CHECKPOINT")
        withExtendedLifetime(writeCon) {}
        withExtendedLifetime(writeDB) {}

        let legacyArchive = try XCTUnwrap(SongsDatabaseReader.read(url))
        let legacyShared = try XCTUnwrap(legacyArchive.songs.first { $0.id == "recording:42" })
        XCTAssertEqual(legacyShared.inferredActivityMilliseconds, 205_000)
        let legacyScoped = try ListeningDatabase.scopedSongs(at: url, selection: selection)
        XCTAssertEqual(legacyScoped.first { $0.id == "recording:42" }?.inferredActivityMilliseconds, 205_000)
        let legacyBreakdown = try ListeningDatabase.withReadOnlySession(at: url) {
            try $0.activityCoverageBreakdown(query: query)
        }
        XCTAssertEqual(legacyBreakdown.inferredLocal, .init(milliseconds: 460_000, eventCount: 3))
        XCTAssertEqual(legacyBreakdown.linked, .init(milliseconds: 150_000, eventCount: 2))
        XCTAssertEqual(legacyBreakdown.unconfirmedRelease, .zero)
    }

    func testGroupedByRecordingDoesNotDoubleCountInferredForDuplicateIDs() {
        let first = SongRecord(
            id: "recording:42",
            title: "Shared Song",
            artist: "Dup Artist",
            months: [SongMonth(month: "2024-03", plays: 2, skips: 0, milliseconds: 205_000)],
            recordingKey: "recording:42",
            identityStatus: "confirmed",
            recordingID: 42,
            inferredActivityMilliseconds: 205_000
        )
        let duplicate = SongRecord(
            id: "recording:42",
            title: "Shared Song",
            artist: "Dup Artist",
            months: [SongMonth(month: "2024-03", plays: 2, skips: 0, milliseconds: 205_000)],
            recordingKey: "recording:42",
            identityStatus: "confirmed",
            recordingID: 42,
            inferredActivityMilliseconds: 205_000
        )
        let grouped = SongRecord.groupedByRecording([first, duplicate])
        XCTAssertEqual(grouped.count, 1)
        XCTAssertEqual(grouped[0].totalMilliseconds, 205_000)
        XCTAssertEqual(grouped[0].inferredActivityMilliseconds, 205_000)
    }

    @MainActor
    func testConflictingArtistEvidenceMarksActivityOnlySongsUnsureWithoutFakeArtist() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("listening.duckdb")

        try DuckDBTestFixture.writeV2Database(
            to: url,
            activityRows: [
                // Hydrocodone: activity_only, missing artist, daily_artist_conflict -> UNSURE
                V2ActivityRow(
                    date: "2024-04-01",
                    artist: nil,
                    title: "Hydrocodone",
                    album: "Unknown Single",
                    milliseconds: 180_000,
                    matchReason: "activity_only",
                    trackID: 10,
                    trackRecordingReason: "activity_only"
                ),
                // Duration outlier only -> NOT unsure
                V2ActivityRow(
                    date: "2024-04-01",
                    artist: nil,
                    title: "Duration Outlier Song",
                    album: "Outlier Album",
                    milliseconds: 120_000,
                    matchReason: "activity_only",
                    trackID: 11,
                    trackRecordingReason: "activity_only"
                ),
                // Version mismatch only -> NOT unsure
                V2ActivityRow(
                    date: "2024-04-01",
                    artist: nil,
                    title: "Version Mismatch Song",
                    album: "Version Album",
                    milliseconds: 110_000,
                    matchReason: "activity_only",
                    trackID: 12,
                    trackRecordingReason: "activity_only"
                ),
                // Plain missing artist without any conflict -> NOT unsure
                V2ActivityRow(
                    date: "2024-04-01",
                    artist: nil,
                    title: "Plain Missing Song",
                    album: "Plain Album",
                    milliseconds: 95_000,
                    matchReason: "activity_only",
                    trackID: 13,
                    trackRecordingReason: "activity_only"
                ),
                // Catalog title+album artist conflict -> UNSURE
                V2ActivityRow(
                    date: "2024-04-01",
                    artist: nil,
                    title: "Catalog Conflict Song",
                    album: "Conflict Album",
                    milliseconds: 140_000,
                    matchReason: "activity_only",
                    trackID: 14,
                    trackRecordingReason: "activity_only"
                ),
                // Existing artist credit + stale conflict row -> NOT unsure
                V2ActivityRow(
                    date: "2024-04-01",
                    artist: "Known Artist",
                    title: "Recovered Artist Song",
                    album: "Recovered Album",
                    milliseconds: 160_000,
                    matchReason: "activity_only",
                    trackID: 15,
                    trackRecordingReason: "activity_only"
                )
            ],
            dailyAvailability: "available"
        )

        let writeDB = try Database(store: .file(at: url))
        let con = try writeDB.connect()
        try con.execute("""
            INSERT INTO field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
            SELECT event_id, 'resolved_artist', event_id,
                   CASE track_id
                       WHEN 10 THEN 'daily_artist_conflict'
                       WHEN 11 THEN 'catalog_ta_duration_outlier'
                       WHEN 12 THEN 'daily_version_conflict'
                       WHEN 14 THEN 'catalog_ta_conflict'
                       WHEN 15 THEN 'daily_artist_conflict'
                   END,
                   'conflicts', FALSE, 'daily', ''
            FROM activity_events
            WHERE track_id IN (10, 11, 12, 14, 15);
            CHECKPOINT;
            """)
        withExtendedLifetime(con) {}
        withExtendedLifetime(writeDB) {}

        // All-time reader
        let archive = try XCTUnwrap(SongsDatabaseReader.read(url))
        let hydro = try XCTUnwrap(archive.songs.first { $0.id == "track:10" })
        let outlier = try XCTUnwrap(archive.songs.first { $0.id == "track:11" })
        let version = try XCTUnwrap(archive.songs.first { $0.id == "track:12" })
        let plain = try XCTUnwrap(archive.songs.first { $0.id == "track:13" })
        let catalog = try XCTUnwrap(archive.songs.first { $0.id == "track:14" })
        let recovered = try XCTUnwrap(archive.songs.first { $0.id == "track:15" })

        XCTAssertEqual(hydro.title, "Hydrocodone")
        XCTAssertNil(hydro.artist)
        XCTAssertEqual(hydro.totalMilliseconds, 180_000)
        XCTAssertTrue(hydro.isActivityOnly)
        XCTAssertTrue(hydro.hasConflictingArtistEvidence)
        XCTAssertTrue(hydro.hasUnsureArtist)
        XCTAssertTrue(catalog.isActivityOnly)
        XCTAssertTrue(catalog.hasUnsureArtist)
        XCTAssertFalse(outlier.hasUnsureArtist)
        XCTAssertFalse(version.hasUnsureArtist)
        XCTAssertFalse(plain.hasUnsureArtist)
        XCTAssertFalse(recovered.displayArtist == nil)
        XCTAssertFalse(recovered.hasUnsureArtist)

        // Explorer preserves real titles and does not inject fake artist names
        let index = SongExplorerIndex(archive.songs)
        XCTAssertEqual(index.results(query: "hydrocodone", sort: .time).map(\.id), ["track:10"])
        XCTAssertTrue(index.results(query: "sickboyrari", sort: .time).isEmpty)

        // Scoped reader preserves title, nil artist, and totals
        let selection = HomeSelection(
            startDate: "2024-04-01",
            endDate: "2024-04-01",
            artist: .none,
            measure: .songs,
            scope: .allTime,
            activityCoverage: .full,
            dailyTracksCoverage: .full
        )
        let scoped = try ListeningDatabase.scopedSongs(at: url, selection: selection)
        let scopedHydro = try XCTUnwrap(scoped.first { $0.id == "track:10" })
        let scopedOutlier = try XCTUnwrap(scoped.first { $0.id == "track:11" })
        let scopedVersion = try XCTUnwrap(scoped.first { $0.id == "track:12" })
        let scopedPlain = try XCTUnwrap(scoped.first { $0.id == "track:13" })
        XCTAssertNil(scopedHydro.artist)
        XCTAssertEqual(scopedHydro.totalMilliseconds, 180_000)
        XCTAssertTrue(scopedHydro.hasUnsureArtist)
        XCTAssertFalse(scopedOutlier.hasUnsureArtist)
        XCTAssertFalse(scopedVersion.hasUnsureArtist)
        XCTAssertFalse(scopedPlain.hasUnsureArtist)

        // UI list + detail + SongDetailPageView + accessibility
        _ = NSApplication.shared
        let cell = SongListCellView(frame: NSRect(x: 0, y: 0, width: 420, height: 52))
        cell.configure(song: hydro, sort: .plays)
        XCTAssertTrue(cell.artistLabel.stringValue.contains("Artist unsure"))
        XCTAssertTrue(cell.artistLabel.stringValue.contains("Missing metadata"))
        XCTAssertEqual(cell.metricsLabel.stringValue, "—")
        XCTAssertTrue(cell.accessibilityLabel()?.contains("Artist unsure") == true)
        XCTAssertTrue(cell.accessibilityLabel()?.contains("Missing metadata") == true)
        XCTAssertTrue(cell.accessibilityLabel()?.contains("plays unavailable") == true)
        for forbidden in ["field_evidence", "daily_artist_conflict", "resolved_artist", "activity_only"] {
            XCTAssertFalse(cell.artistLabel.toolTip?.contains(forbidden) == true, "Tooltip leaked \(forbidden)")
        }

        for song in [outlier, version, plain, recovered, scopedOutlier, scopedVersion, scopedPlain] {
            cell.configure(song: song, sort: .plays)
            XCTAssertFalse(cell.artistLabel.stringValue.contains("Artist unsure"), "\(song.title) must not be marked unsure")
        }

        cell.configure(song: scopedHydro, sort: .plays)
        XCTAssertTrue(cell.artistLabel.stringValue.contains("Artist unsure"))
        cell.configure(song: catalog, sort: .plays)
        XCTAssertTrue(cell.artistLabel.stringValue.contains("Artist unsure"))

        let detail = SongDetailView(frame: NSRect(x: 0, y: 0, width: 480, height: 420))
        detail.update(song: hydro)
        XCTAssertTrue(detail.artistLabel.stringValue.contains("Artist unsure"))
        XCTAssertTrue(detail.artistLabel.stringValue.contains("Unknown Single"))
        XCTAssertFalse(detail.missingMetadataChip.isHidden)
        XCTAssertFalse(detail.artistUnsureChip.isHidden)
        XCTAssertTrue(detail.accessibilityLabel()?.lowercased().contains("artist unsure") == true)
        XCTAssertTrue(detail.accessibilityLabel()?.lowercased().contains("missing metadata") == true)

        detail.update(song: outlier)
        XCTAssertFalse(detail.artistLabel.stringValue.contains("Artist unsure"))
        XCTAssertTrue(detail.artistLabel.stringValue.contains("Artist not listed"))
        XCTAssertFalse(detail.missingMetadataChip.isHidden)
        XCTAssertTrue(detail.artistUnsureChip.isHidden)

        let pageView = SongDetailPageView(frame: NSRect(x: 0, y: 0, width: 640, height: 520))
        pageView.render(
            page: MusicSongPage(
                title: hydro.title,
                artist: nil,
                artistRoute: nil,
                record: hydro,
                route: .song(recordingID: nil, trackID: 10, id: hydro.id, title: hydro.title, artist: nil),
                songsStatus: .available,
                daysStatus: .missing,
                observed: nil,
                notes: []
            ),
            activeScope: .allTime,
            canGoBack: false,
            covers: nil,
            coverageText: "",
            coverageHelp: nil
        )
        XCTAssertTrue(pageView.artistLabel.stringValue.contains("Artist unsure"))
        XCTAssertTrue(pageView.summaryLabel.stringValue.contains("Plays unavailable"))
    }
}
