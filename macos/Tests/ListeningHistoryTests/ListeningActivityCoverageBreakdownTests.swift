import AppKit
import XCTest
@testable import ListeningHistory

final class ListeningActivityCoverageBreakdownTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("coverage-breakdown-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeMixedDatabase(to url: URL) throws {
        let rows: [V2ActivityRow] = [
            // Out-of-scope earlier day
            V2ActivityRow(
                date: "2023-12-31",
                artist: nil,
                title: nil,
                milliseconds: 500_000,
                itemType: "AGGREGATE_NON_CATALOG_PLAY_TIME",
                matchReason: "no_identity"
            ),
            // Linked via track_id (even if item_type is structural)
            V2ActivityRow(
                date: "2024-01-01",
                artist: "Artist A",
                title: "Track Song",
                genre: "Pop",
                milliseconds: 120_000,
                itemType: "ITUNES_STORE_CONTENT",
                matchReason: "release_match",
                trackID: 1
            ),
            V2ActivityRow(
                date: "2024-01-01",
                artist: "Artist A",
                title: "Linked Stream",
                genre: "Pop",
                milliseconds: 30_000,
                itemType: "STREAM",
                matchReason: "release_match",
                trackID: 2
            ),
            // Linked via direct_recording_id (track_id stays nil because title is nil)
            V2ActivityRow(
                date: "2024-01-02",
                artist: "Artist B",
                title: nil,
                genre: "Rock",
                milliseconds: 90_000,
                itemType: "AGGREGATE_NON_CATALOG_PLAY_TIME",
                matchReason: "direct_recording_match",
                recordingID: 42
            ),
            // Unlinked AGGREGATE_NON_CATALOG_PLAY_TIME
            V2ActivityRow(
                date: "2024-01-02",
                artist: nil,
                title: nil,
                milliseconds: 180_000,
                itemType: "AGGREGATE_NON_CATALOG_PLAY_TIME",
                matchReason: "no_identity"
            ),
            // Unlinked STREAM
            V2ActivityRow(
                date: "2024-01-03",
                artist: nil,
                title: nil,
                milliseconds: 60_000,
                itemType: "STREAM",
                matchReason: "no_identity"
            ),
            // Unlinked TIMED_METADATA_PING (sub-minute positive ms, even with placeholder title)
            V2ActivityRow(
                date: "2024-01-03",
                artist: nil,
                title: "Timed Metadata",
                milliseconds: 1_250,
                itemType: "TIMED_METADATA_PING",
                matchReason: "no_identity",
                forceUnlinked: true
            ),
            // Unlinked with NULL item_type and no title (truly untitled)
            V2ActivityRow(
                date: "2024-01-03",
                artist: nil,
                title: nil,
                milliseconds: 750,
                itemType: nil,
                matchReason: "unmatched"
            ),
            // Unlinked named song missing release/metadata link (track_id nil, title present)
            V2ActivityRow(
                date: "2024-01-03",
                artist: "Artist A",
                title: "Named Unlinked Song",
                genre: "Pop",
                milliseconds: 4_000,
                itemType: "ITUNES_STORE_CONTENT",
                matchReason: "ambiguous",
                forceUnlinked: true
            )
        ]
        try DuckDBTestFixture.writeV2Database(
            to: url,
            activityRows: rows,
            countRows: [],
            dailyAvailability: "missing"
        )
    }

    func testBreakdownSeparatesBucketsAndConservesMillisecondsAndEvents() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeMixedDatabase(to: url)

        let query = ListeningQuery(startDate: "2024-01-01", endDate: "2024-01-03")
        let (summary, breakdown) = try ListeningDatabase.withReadOnlySession(at: url) { session in
            (
                try session.load(query: query),
                try session.activityCoverageBreakdown(query: query)
            )
        }

        XCTAssertEqual(breakdown.activityCoverage, .full)
        XCTAssertEqual(breakdown.linked, .init(milliseconds: 240_000, eventCount: 3))
        XCTAssertEqual(breakdown.unlinkedNonCatalog, .init(milliseconds: 180_000, eventCount: 1))
        XCTAssertEqual(breakdown.unlinkedStream, .init(milliseconds: 60_000, eventCount: 1))
        XCTAssertEqual(breakdown.unlinkedOther, .init(milliseconds: 6_000, eventCount: 3))
        XCTAssertEqual(breakdown.unlinkedOtherNamedMissingMetadata, .init(milliseconds: 4_000, eventCount: 1))
        XCTAssertEqual(breakdown.unlinkedOtherUntitledOrPing, .init(milliseconds: 2_000, eventCount: 2))
        XCTAssertEqual(breakdown.unconfirmedRelease, .zero)
        XCTAssertEqual(breakdown.inferredLocal, .zero)
        XCTAssertTrue(breakdown.explanationText.contains("unconfirmed release"))
        XCTAssertTrue(breakdown.namedMissingMetadataNote?.contains("4,000 ms") == true)
        XCTAssertTrue(breakdown.namedMissingMetadataNote?.contains("unconfirmed release") == true)
        for forbidden in ["track_id", "direct_recording_id", "recording_id", "recording_reason", "activity_only", "local_duration_inferred", "AGGREGATE_NON_CATALOG_PLAY_TIME", "TIMED_METADATA_PING"] {
            XCTAssertFalse(breakdown.explanationText.contains(forbidden), "Explanation leaked token: \(forbidden)")
            XCTAssertFalse(breakdown.namedMissingMetadataNote?.contains(forbidden) == true, "Note leaked token: \(forbidden)")
        }
        XCTAssertEqual(breakdown.unlinkedMilliseconds, 246_000)
        XCTAssertEqual(breakdown.unlinkedEventCount, 5)
        XCTAssertEqual(breakdown.totalMilliseconds, 486_000)
        XCTAssertEqual(breakdown.totalEventCount, 8)
        XCTAssertEqual(breakdown.totalMilliseconds, summary.durationMilliseconds)
        XCTAssertNil(summary.plays)
    }

    func testBreakdownPreservesNullVsZeroAcrossCoverageAndArtistScopes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try DuckDBTestFixture.writeV2Database(
            to: url,
            activityRows: [
                V2ActivityRow(
                    date: "2024-01-05",
                    artist: "Artist A",
                    title: "Only Linked",
                    milliseconds: 1_250,
                    itemType: "ITUNES_STORE_CONTENT",
                    trackID: 1
                )
            ],
            countRows: [],
            dailyAvailability: "missing"
        )

        // Outside activity coverage -> nil (never coerced to 0)
        let outside = try ListeningDatabase.withReadOnlySession(at: url) {
            try $0.activityCoverageBreakdown(query: ListeningQuery(startDate: "2024-02-01", endDate: "2024-02-10"))
        }
        XCTAssertEqual(outside.activityCoverage, .none)
        XCTAssertNil(outside.totalMilliseconds)
        XCTAssertNil(outside.totalEventCount)
        XCTAssertNil(outside.linked.milliseconds)
        XCTAssertNil(outside.unlinkedNonCatalog.milliseconds)
        XCTAssertNil(outside.unlinkedStream.milliseconds)
        XCTAssertNil(outside.unlinkedOther.milliseconds)
        XCTAssertNil(outside.share(of: outside.linked))
        XCTAssertEqual(ListeningActivityCoverageBreakdown.formattedDuration(nil), "—")
        XCTAssertEqual(ListeningActivityCoverageBreakdown.formattedMilliseconds(nil), "—")
        XCTAssertEqual(ListeningActivityCoverageBreakdown.formattedEventCount(nil), "—")

        // Covered range with only linked row -> unlinked buckets are true zeros
        let onlyLinked = try ListeningDatabase.withReadOnlySession(at: url) {
            try $0.activityCoverageBreakdown(query: ListeningQuery(startDate: "2024-01-05", endDate: "2024-01-05"))
        }
        XCTAssertEqual(onlyLinked.activityCoverage, .full)
        XCTAssertEqual(onlyLinked.linked, .init(milliseconds: 1_250, eventCount: 1))
        XCTAssertEqual(onlyLinked.unlinkedNonCatalog, .zero)
        XCTAssertEqual(onlyLinked.unlinkedStream, .zero)
        XCTAssertEqual(onlyLinked.unlinkedOther, .zero)
        XCTAssertEqual(onlyLinked.unlinkedMilliseconds, 0)
        XCTAssertEqual(ListeningActivityCoverageBreakdown.formattedDuration(1_250), "<1m")
        XCTAssertEqual(ListeningActivityCoverageBreakdown.formattedMilliseconds(1_250), "1,250 ms")
        XCTAssertEqual(ListeningActivityCoverageBreakdown.formattedDuration(0), "0m")
        XCTAssertEqual(ListeningActivityCoverageBreakdown.formattedMilliseconds(0), "0 ms")
        XCTAssertEqual(ListeningActivityCoverageBreakdown.formattedEventCount(0), "0 entries")

        // Covered range, filtered artist with 0 events -> true zeros, nil shares
        let zeroArtist = try ListeningDatabase.withReadOnlySession(at: url) {
            try $0.activityCoverageBreakdown(
                query: ListeningQuery(startDate: "2024-01-05", endDate: "2024-01-05", artist: "Missing Artist")
            )
        }
        XCTAssertEqual(zeroArtist.totalMilliseconds, 0)
        XCTAssertEqual(zeroArtist.totalEventCount, 0)
        XCTAssertEqual(zeroArtist.linked, .zero)
        XCTAssertNil(zeroArtist.share(of: zeroArtist.linked))

        // Covered range, no observed activity days in window -> nil
        let gapWindow = try ListeningDatabase.withReadOnlySession(at: url) {
            try $0.activityCoverageBreakdown(query: ListeningQuery(startDate: "2024-01-01", endDate: "2024-01-04"))
        }
        XCTAssertNil(gapWindow.totalMilliseconds)
        XCTAssertNil(gapWindow.totalEventCount)
        XCTAssertNil(gapWindow.linked.milliseconds)
    }

    func testBreakdownSupportsArtistAndUnknownFiltersAndRejectsInvalidRange() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeMixedDatabase(to: url)

        let artistQuery = ListeningQuery(startDate: "2024-01-01", endDate: "2024-01-03", artist: "Artist A")
        let artistBreakdown = try ListeningDatabase.withReadOnlySession(at: url) {
            try $0.activityCoverageBreakdown(query: artistQuery)
        }
        XCTAssertEqual(artistBreakdown.linked, .init(milliseconds: 150_000, eventCount: 2))
        XCTAssertEqual(artistBreakdown.unlinkedOther, .init(milliseconds: 4_000, eventCount: 1))
        XCTAssertEqual(artistBreakdown.unlinkedNonCatalog, .zero)
        XCTAssertEqual(artistBreakdown.unlinkedStream, .zero)
        XCTAssertEqual(artistBreakdown.totalMilliseconds, 154_000)

        let unknownQuery = ListeningQuery(startDate: "2024-01-01", endDate: "2024-01-03", artistIsUnknown: true)
        let (unknownSummary, unknownBreakdown) = try ListeningDatabase.withReadOnlySession(at: url) { session in
            (
                try session.load(query: unknownQuery),
                try session.activityCoverageBreakdown(query: unknownQuery)
            )
        }
        XCTAssertEqual(unknownBreakdown.linked, .zero)
        XCTAssertEqual(unknownBreakdown.unlinkedNonCatalog, .init(milliseconds: 180_000, eventCount: 1))
        XCTAssertEqual(unknownBreakdown.unlinkedStream, .init(milliseconds: 60_000, eventCount: 1))
        XCTAssertEqual(unknownBreakdown.unlinkedOther, .init(milliseconds: 2_000, eventCount: 2))
        XCTAssertEqual(unknownBreakdown.totalMilliseconds, unknownSummary.durationMilliseconds)

        XCTAssertThrowsError(
            try ListeningDatabase.withReadOnlySession(at: url) {
                try $0.activityCoverageBreakdown(query: ListeningQuery(startDate: "2024-01-05", endDate: "2024-01-01"))
            }
        ) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, .invalidRange)
        }
    }

    func testScopeLabelIsExplicitForAllTimeAndFilteredRanges() {
        let allTime = HomeListeningCoverageScope(
            title: "All Time",
            spanLabel: "Dec 31, 2023 – Jan 3, 2024",
            query: ListeningQuery(startDate: "2023-12-31", endDate: "2024-01-03"),
            isAllTime: true
        )
        XCTAssertTrue(allTime.displayLabel.contains("All Time"))
        XCTAssertTrue(allTime.displayLabel.contains("Dec 31, 2023 – Jan 3, 2024"))

        let filtered = HomeListeningCoverageScope(
            title: "Last 3 days",
            spanLabel: "Jan 1, 2024 – Jan 3, 2024",
            query: ListeningQuery(startDate: "2024-01-01", endDate: "2024-01-03", artist: "Artist A"),
            isAllTime: false
        )
        XCTAssertTrue(filtered.displayLabel.contains("Last 3 days"))
        XCTAssertTrue(filtered.displayLabel.contains("Artist A"))
    }

    @MainActor
    func testPopoverLoadsOnDemandAndDismissesWhenScopeChanges() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeMixedDatabase(to: url)

        let row = HomeMetricsRow(frame: NSRect(x: 0, y: 0, width: 900, height: 78))
        let data = HomeMetricsData(
            listeningTime: "8m",
            listeningFootnote: "2m / day · 3 active days",
            listeningDelta: nil,
            listeningHelp: "Test help",
            totalPlays: "—",
            playsFootnote: "Not covered",
            playsDelta: nil,
            playsAvailable: false,
            playsHelp: "Test",
            uniqueArtists: "2",
            artistsFootnote: "2 genres",
            artistsDelta: nil,
            artistsHelp: "Test",
            uniqueSongs: "2",
            songsFootnote: "Open songs",
            songsDelta: nil,
            songsAvailable: true,
            songsHelp: "Test",
            activeArtistFilter: nil
        )
        var loadCalls = 0
        row.onLoadCoverageBreakdown = { scope in
            loadCalls += 1
            return Result {
                try ListeningDatabase.withReadOnlySession(at: url) {
                    try $0.activityCoverageBreakdown(query: scope.query)
                }
            }.mapError { ($0 as? ListeningDatabaseError) ?? .queryFailed }
        }

        let scope1 = HomeListeningCoverageScope(
            title: "All Time",
            spanLabel: "Dec 31, 2023 – Jan 3, 2024",
            query: ListeningQuery(startDate: "2023-12-31", endDate: "2024-01-03"),
            isAllTime: true
        )
        row.update(data: data, coverageScope: scope1)
        XCTAssertEqual(loadCalls, 0)
        XCTAssertFalse(row.isCoveragePopoverPresentedForTesting)

        row.showCoverageBreakdown()
        XCTAssertTrue(row.isCoveragePopoverPresentedForTesting)
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if case .loaded = row.coverageStateForTesting { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(loadCalls, 1)
        guard case .loaded(let breakdown) = row.coverageStateForTesting else {
            return XCTFail("Expected loaded coverage breakdown")
        }
        XCTAssertEqual(breakdown.totalMilliseconds, 986_000)
        XCTAssertEqual(breakdown.linked.milliseconds, 240_000)
        XCTAssertEqual(breakdown.unlinkedNonCatalog.milliseconds, 680_000)

        let scope2 = HomeListeningCoverageScope(
            title: "Last 3 days",
            spanLabel: "Jan 1, 2024 – Jan 3, 2024",
            query: ListeningQuery(startDate: "2024-01-01", endDate: "2024-01-03"),
            isAllTime: false
        )
        row.update(data: data, coverageScope: scope2)
        XCTAssertFalse(row.isCoveragePopoverPresentedForTesting)
        XCTAssertEqual(row.coverageStateForTesting, .idle)
    }

    @MainActor
    func testDashboardControllerDoesNotQueryBreakdownDuringRender() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeMixedDatabase(to: url)

        let store = DashboardStore.load(path: url.path)
        let controller = DashboardWindowController(store: store)
        defer { controller.window?.close() }
        controller.usesSynchronousHomeDatabase = true
        controller.render(store.snapshot)
        XCTAssertFalse(controller.homeMetricsRow.isCoveragePopoverPresentedForTesting)
        XCTAssertEqual(controller.homeMetricsRow.coverageStateForTesting, .idle)
        XCTAssertNotNil(controller.homeMetricsRow.onLoadCoverageBreakdown)
        XCTAssertEqual(controller.homeMetricsRow.coverageScopeForTesting?.isAllTime, false)
        XCTAssertEqual(controller.homeMetricsRow.accessibilityLabelsForTesting.count, 4)

        controller.setRange(.allTime)
        XCTAssertEqual(controller.homeMetricsRow.coverageScopeForTesting?.isAllTime, true)
        XCTAssertTrue(controller.homeMetricsRow.coverageScopeForTesting?.displayLabel.contains("All Time") == true)

        controller.homeMetricsRow.showCoverageBreakdown()
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if case .loaded = controller.homeMetricsRow.coverageStateForTesting { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        guard case .loaded(let breakdown) = controller.homeMetricsRow.coverageStateForTesting else {
            return XCTFail("Expected controller-wired breakdown to load on demand")
        }
        XCTAssertEqual(breakdown.totalMilliseconds, 986_000)
    }
}
