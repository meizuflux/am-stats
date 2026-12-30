import AppKit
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

    private func writeSnapshotWithActivityOnlyAndInferred(to url: URL) throws {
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
        XCTAssertTrue(cell.artistLabel.stringValue.contains("Missing metadata"))
        XCTAssertEqual(cell.metricsLabel.stringValue, "—")
        XCTAssertFalse(cell.metricsLabel.stringValue.contains("0 play"))

        cell.configure(song: activityOnly, sort: .time)
        XCTAssertEqual(cell.metricsLabel.stringValue, FormatSupport.formatDuration(milliseconds: 120_000))

        cell.configure(song: mixed, sort: .plays)
        XCTAssertTrue(cell.artistLabel.stringValue.contains("Includes inferred"))
        XCTAssertEqual(cell.metricsLabel.stringValue, "2 plays")

        let detail = SongDetailView(frame: NSRect(x: 0, y: 0, width: 480, height: 420))
        detail.update(song: activityOnly)
        XCTAssertTrue(detail.summaryLabel.stringValue.contains("Plays unavailable"))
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
        XCTAssertTrue(monthRow.accessibilityLabel()?.contains("plays unavailable") == true)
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
        let copy = [breakdown.explanationText, breakdown.namedMissingMetadataNote ?? ""].joined(separator: " ")
        for forbidden in ["track_id", "direct_recording_id", "recording_id", "recording_reason", "activity_only", "local_duration_inferred", "AGGREGATE_NON_CATALOG_PLAY_TIME", "TIMED_METADATA_PING"] {
            XCTAssertFalse(copy.contains(forbidden), "User-facing copy leaked internal token: \(forbidden)")
        }
        XCTAssertTrue(breakdown.explanationText.contains("exact unique media length"))
        XCTAssertTrue(breakdown.explanationText.contains("unconfirmed release"))
    }
}
