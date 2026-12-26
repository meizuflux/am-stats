import AppKit
import DuckDB
import XCTest
@testable import ListeningHistory

@MainActor
final class HomeScreenshotCaptureTests: XCTestCase {
    private func makeTempDirectory(_ label: String = "home-screenshot-capture") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeSyntheticDatabase(to url: URL) throws {
        let database = try Database(store: .file(at: url))
        let connection = try database.connect()
        try connection.execute("""
            CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL);
            CREATE TABLE activity_duration (
                local_date VARCHAR NOT NULL,
                local_hour TINYINT NOT NULL,
                artist_key VARCHAR,
                artist_name VARCHAR,
                song_key VARCHAR,
                song_title VARCHAR,
                duration_ms BIGINT NOT NULL
            );
            CREATE TABLE daily_song_plays (
                local_date VARCHAR NOT NULL,
                artist_key VARCHAR NOT NULL,
                artist_name VARCHAR NOT NULL,
                song_key VARCHAR NOT NULL,
                song_title VARCHAR NOT NULL,
                plays BIGINT NOT NULL,
                skips BIGINT NOT NULL,
                source VARCHAR NOT NULL
            );
            """)
        let metadata: [(String, String)] = [
            ("schema_version", "1"),
            ("activity_start_date", "2024-02-15"),
            ("activity_end_date", "2024-03-15"),
            ("activity_event_count", "2"),
            ("activity_total_ms", "300000"),
            ("daily_tracks_available", "1"),
            ("daily_tracks_start_date", "2024-02-15"),
            ("daily_tracks_through_date", "2024-03-15")
        ]
        for (key, value) in metadata {
            try connection.execute("INSERT INTO metadata VALUES ('\(key)', '\(value)')")
        }
        try connection.execute("""
            INSERT INTO activity_duration VALUES
                ('2024-03-10', 14, 'artist one', 'Artist One', 'track alpha', 'Track Alpha', 180000),
                ('2024-03-14', 18, 'artist two', 'Artist Two', 'track beta', 'Track Beta', 120000);
            INSERT INTO daily_song_plays VALUES
                ('2024-03-10', 'artist one', 'Artist One', 'track alpha', 'Track Alpha', 12, 0, 'daily_tracks_exact'),
                ('2024-03-14', 'artist two', 'Artist Two', 'track beta', 'Track Beta', 6, 1, 'daily_tracks_exact');
            """)
        _ = connection
        _ = database
    }

    private func writeSnapshotDirectory(
        in dir: URL,
        includeDatabase: Bool = true
    ) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/synthetic_snapshot.json")
        let dashboard = dir.appendingPathComponent("dashboard.json")
        try FileManager.default.copyItem(at: fixture, to: dashboard)

        // Include a synthetic monthly songs.json to prove the 30-day rolling range
        // cannot fall back to SongsArchive and relies on synchronous DuckDB loading.
        let songs = SongsArchive(
            schemaVersion: 1,
            through: "2024-03-15",
            songs: [
                SongTestSupport.song(
                    "archive-only-1",
                    "Archive Only Song",
                    artist: "Archive Artist",
                    months: [SongTestSupport.month("2024-03", plays: 99, ms: 999_000)]
                )
            ]
        )
        try JSONEncoder().encode(songs).write(to: dir.appendingPathComponent("songs.json"), options: .atomic)

        if includeDatabase {
            try writeSyntheticDatabase(to: dir.appendingPathComponent("listening.duckdb"))
        }
        return dashboard
    }

    private func rankingAccessibilityLabels(in controller: DashboardWindowController) -> [String] {
        InsightTestSupport.allViews(controller.homeRankings).compactMap { view in
            guard !view.isHiddenOrHasHiddenAncestor,
                  let label = view.accessibilityLabel(),
                  !label.isEmpty else { return nil }
            return label
        }
    }

    func testPrepareForScreenshotCaptureSynchronouslyLoadsOverviewOnDefault30DayRange() throws {
        _ = NSApplication.shared
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = try writeSnapshotDirectory(in: dir)

        let suiteName = "HomeScreenshotCaptureTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = DashboardStore.load(path: dashboard.path)
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.selectedRange, .days30)

        let controller = DashboardWindowController(
            store: store,
            sessionStore: SessionStateStore(defaults: defaults)
        )
        defer { controller.window?.close() }

        // Confirm default 30-day rolling scope cannot use SongsArchive and starts async.
        XCTAssertNil(controller.currentHomeSongScope(for: store.snapshot))
        XCTAssertFalse(controller.usesSynchronousHomeDatabase)
        XCTAssertFalse(controller.hasLoadedHomeLibrary)
        XCTAssertNil(controller.homeDatabaseCoordinator.state)
        let labelsBefore = rankingAccessibilityLabels(in: controller)
        XCTAssertFalse(labelsBefore.contains { $0.contains("Track Alpha") })
        XCTAssertFalse(labelsBefore.contains { $0.contains("Archive Only Song") })

        // No sleep, no polling, no manual render call.
        controller.prepareForScreenshotCapture()

        XCTAssertTrue(controller.usesSynchronousHomeDatabase)
        XCTAssertTrue(controller.hasLoadedHomeLibrary)
        XCTAssertFalse(controller.homeDatabaseCoordinator.isLoading)

        let state = try XCTUnwrap(controller.homeDatabaseCoordinator.state)
        XCTAssertEqual(state.request.startDate, "2024-02-15")
        XCTAssertEqual(state.request.endDate, "2024-03-15")
        XCTAssertEqual(state.current.topSongs.map(\.title), ["Track Alpha", "Track Beta"])

        let labelsAfter = rankingAccessibilityLabels(in: controller)
        XCTAssertTrue(labelsAfter.contains("1, Track Alpha, Artist One, 12 plays"))
        XCTAssertTrue(labelsAfter.contains("2, Track Beta, Artist Two, 6 plays"))
        XCTAssertFalse(labelsAfter.contains { $0.contains("Archive Only Song") })

        let metricLabels = controller.homeMetricsRow.metricsForTesting.compactMap { $0.accessibilityLabel() }
        XCTAssertEqual(metricLabels.count, 4)
        XCTAssertTrue(metricLabels[0].hasPrefix("Listening time, 5m,"))
        XCTAssertTrue(metricLabels[1].hasPrefix("Total plays, 18,"))
        XCTAssertTrue(metricLabels[2].hasPrefix("Unique artists, 2,"))
        XCTAssertTrue(metricLabels[3].hasPrefix("Unique songs, 2,"))
    }

    func testResolveSynchronouslyHandlesNilMissingDatabaseCacheAndCancelsAsyncTask() throws {
        let dir = try makeTempDirectory("home-sync-coordinator")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Missing DB fails gracefully without throwing or hanging.
        let missingDashboard = try writeSnapshotDirectory(in: dir.appendingPathComponent("missing", isDirectory: true), includeDatabase: false)
        let missingStore = DashboardStore.load(path: missingDashboard.path)
        let missingRequest = try XCTUnwrap(HomeDatabaseRequest.make(
            store: missingStore,
            snapshot: missingStore.snapshot,
            effectivePeriod: nil,
            sourcePath: missingDashboard.path
        ))
        let coordinator = HomeDatabaseCoordinator()
        XCTAssertNil(coordinator.resolveSynchronously(missingRequest))
        XCTAssertFalse(coordinator.isLoading)
        XCTAssertNil(coordinator.state)

        // Present DB cancels any in-flight async task, resolves immediately, caches, and clears on nil.
        let presentDir = dir.appendingPathComponent("present", isDirectory: true)
        try FileManager.default.createDirectory(at: presentDir, withIntermediateDirectories: true)
        let presentDashboard = try writeSnapshotDirectory(in: presentDir, includeDatabase: true)
        let presentStore = DashboardStore.load(path: presentDashboard.path)
        let presentRequest = try XCTUnwrap(HomeDatabaseRequest.make(
            store: presentStore,
            snapshot: presentStore.snapshot,
            effectivePeriod: nil,
            sourcePath: presentDashboard.path
        ))

        var asyncCallbackCount = 0
        XCTAssertNil(coordinator.resolve(presentRequest) { _ in
            asyncCallbackCount += 1
        })
        XCTAssertTrue(coordinator.isLoading)

        let syncState = try XCTUnwrap(coordinator.resolveSynchronously(presentRequest))
        XCTAssertFalse(coordinator.isLoading)
        XCTAssertEqual(syncState.current.topSongs.map(\.title), ["Track Alpha", "Track Beta"])
        XCTAssertEqual(coordinator.state, syncState)
        XCTAssertEqual(asyncCallbackCount, 0)

        // Second call returns cached state immediately.
        XCTAssertEqual(coordinator.resolveSynchronously(presentRequest), syncState)

        // Passing nil cancels and clears state/request.
        XCTAssertNil(coordinator.resolveSynchronously(nil))
        XCTAssertNil(coordinator.request)
        XCTAssertNil(coordinator.state)
        XCTAssertFalse(coordinator.isLoading)
    }
}
