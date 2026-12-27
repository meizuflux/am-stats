import DuckDB
import XCTest
@testable import ListeningHistory
private let recoveryReports = ["dashboard", "days", "replay", "insights", "statistics", "songs", "song_behavior", "eras"]
private func recoveryTempDirectory(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
private func recoveryFixtureURL() -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/synthetic_snapshot.json")
}
private func writeRecoveryDatabase(to url: URL, milliseconds: Int) throws {
    try? FileManager.default.removeItem(at: url)
    let database = try Database(store: .file(at: url))
    let connection = try database.connect()
    try connection.execute("""
        CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL);
        CREATE TABLE activity_duration (local_date VARCHAR NOT NULL, local_hour TINYINT NOT NULL,
            artist_key VARCHAR, artist_name VARCHAR, song_key VARCHAR, song_title VARCHAR, duration_ms BIGINT NOT NULL);
        CREATE TABLE daily_song_plays (local_date VARCHAR NOT NULL, artist_key VARCHAR NOT NULL, artist_name VARCHAR NOT NULL,
            song_key VARCHAR NOT NULL, song_title VARCHAR NOT NULL, plays BIGINT NOT NULL, skips BIGINT NOT NULL, source VARCHAR NOT NULL);
        """)
    let metadata = [("schema_version", "1"), ("activity_start_date", "2024-01-01"), ("activity_end_date", "2024-12-31"),
        ("activity_event_count", "1"), ("activity_total_ms", "\(milliseconds)"), ("daily_tracks_available", "0"),
        ("daily_tracks_start_date", ""), ("daily_tracks_through_date", "")]
    for (key, value) in metadata { try connection.execute("INSERT INTO metadata VALUES ('\(key)', '\(value)')") }
    try connection.execute("INSERT INTO activity_duration VALUES ('2024-03-12', 12, 'a', 'Artist A', 's', 'Song S', \(milliseconds))")
}
private func writeMatchedRangeDatabase(to url: URL) throws {
    let database = try Database(store: .file(at: url))
    let connection = try database.connect()
    try connection.execute("""
        CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL);
        CREATE TABLE activity_duration (local_date VARCHAR NOT NULL, local_hour TINYINT NOT NULL,
            artist_key VARCHAR, artist_name VARCHAR, song_key VARCHAR, song_title VARCHAR, duration_ms BIGINT NOT NULL);
        CREATE TABLE daily_song_plays (local_date VARCHAR NOT NULL, artist_key VARCHAR NOT NULL, artist_name VARCHAR NOT NULL,
            song_key VARCHAR NOT NULL, song_title VARCHAR NOT NULL, plays BIGINT NOT NULL, skips BIGINT NOT NULL, source VARCHAR NOT NULL);
        """)
    let metadata = [("schema_version", "1"), ("activity_start_date", "2024-01-01"), ("activity_end_date", "2024-03-29"),
        ("activity_event_count", "8"), ("activity_total_ms", "8000"), ("daily_tracks_available", "0"),
        ("daily_tracks_start_date", ""), ("daily_tracks_through_date", "")]
    for (key, value) in metadata { try connection.execute("INSERT INTO metadata VALUES ('\(key)', '\(value)')") }
    try connection.execute("""
        INSERT INTO activity_duration VALUES
            ('2024-02-01', 1, 'a', 'Artist A', 's1', 'Song 1', 1000),
            ('2024-02-01', 2, 'b', 'Artist B', 'b1', 'Song B', 1000),
            ('2024-02-02', 3, 'a', 'Artist A', 's2', 'Song 2', 1000),
            ('2024-03-01', 4, 'a', 'Artist A', 's1', 'Song 1', 1000),
            ('2024-03-02', 5, 'a', 'Artist A', 's2', 'Song 2', 1000),
            ('2024-03-03', 6, 'a', 'Artist A', 's3', 'Song 3', 1000),
            ('2024-03-03', 7, 'b', 'Artist B', 'b2', 'Song B2', 1000),
            ('2024-03-29', 8, 'a', 'Artist A', 'late', 'Song Late', 1000)
        """)
}
private func writeRecoveryStatisticsAndTopography(in directory: URL) throws {
    try StatisticsTestSupport.write(to: directory)
    let hours = (0..<24).map { Int64($0 * 60_000) }
    let months = Array(repeating: hours, count: 12)
    let topography = TopographyArchive(
        schemaVersion: 1, throughDate: "2024-03-15", totalRowsRead: 240, validRows: 240,
        totalMs: 1_000_000, timezoneNote: "", byHour: hours, byWeekday: Array(repeating: 0, count: 7),
        byWeekdayHour: Array(repeating: hours, count: 7), byMonthHour: months, byYear: [:],
        streaks: .init(activeDays: 1, currentStreak: 0, longestStreak: 1, longestStreakStart: nil, longestStreakEnd: nil),
        environment: [], peaks: .init(peakHour: 0, peakWeekday: 0, peakMonth: 1, peakMonthHour: .init(month: 1, hour: 0, ms: 1)))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try encoder.encode(topography).write(to: directory.appendingPathComponent("topography.json"))
}
private func writeRecoveryReports(in directory: URL) throws {
    try FileManager.default.copyItem(at: recoveryFixtureURL(), to: directory.appendingPathComponent("dashboard.json"))
    let reports: [(String, [String: Any])] = [
        ("days", ["schemaVersion": 1, "days": [String: Any]()]), ("replay", ["schemaVersion": 1, "through": "2024-03-15", "periods": [Any]()]),
        ("insights", ["schemaVersion": 1, "through": "2024-03-15", "insights": [Any]()]), ("statistics", ["schemaVersion": 1, "through": "2024-03-15", "periods": [Any]()]),
        ("songs", ["schemaVersion": 1, "through": "2024-03-15", "songs": [Any]()]), ("song_behavior", ["schemaVersion": 1, "through": "2024-03-15", "songs": [Any]()]),
        ("eras", ["schema_version": 1, "through": "2024-03-15", "primary": [String: Any]()])
    ]
    for (name, object) in reports { try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: directory.appendingPathComponent("\(name).json")) }
}
private func publishRecoveryGeneration(root: URL, input: URL, milliseconds: Int) throws -> (dashboard: URL, directory: URL) {
    let generation = try SnapshotGeneration(root: root, input: input)
    try writeRecoveryReports(in: generation.directory)
    try writeRecoveryDatabase(to: generation.directory.appendingPathComponent("listening.duckdb"), milliseconds: milliseconds)
    let dashboard = try generation.publish(successful: Set(recoveryReports), cancelled: { false })
    return (dashboard, generation.directory)
}
@MainActor
private func waitForRecovery(timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
}
final class HomeLoadRecoveryTests: XCTestCase {
    @MainActor func testFilteredHomeSkipsUncoveredComparison() async throws {
        let directory = try recoveryTempDirectory("home-filter")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("listening.duckdb")
        try writeRecoveryDatabase(to: url, milliseconds: 120_000)
        let request = HomeDatabaseRequest(
            sourcePath: directory.appendingPathComponent("dashboard.json").path,
            startDate: "2024-03-12", endDate: "2024-03-12",
            priorStartDate: "2023-03-12", priorEndDate: "2023-03-12",
            priorLabel: "Last year", priorSuffix: "vs last year", artist: " A "
        )
        let loaded = await HomeDatabaseLoader.load(url: url, request: request)
        let state = try XCTUnwrap(loaded)
        XCTAssertEqual(state.current.durationMilliseconds, 120_000)
        XCTAssertEqual(state.current.topSongs.map(\.artistKey), ["a"])
        XCTAssertNil(state.current.plays)
        XCTAssertNil(state.prior)
        XCTAssertNil(state.songsDelta())
    }

    @MainActor func testMatchedSongsReuseFullCoverageAndArtistFilter() async throws {
        let dir = try recoveryTempDirectory("home-matched")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeMatchedRangeDatabase(to: url)
        let request = HomeDatabaseRequest(
            sourcePath: dir.appendingPathComponent("dashboard.json").path,
            startDate: "2024-03-01", endDate: "2024-03-31",
            priorStartDate: "2024-02-01", priorEndDate: "2024-02-28",
            priorLabel: "February 2024", priorSuffix: "vs February 2024", artist: " A "
        )
        let loaded = await HomeDatabaseLoader.load(url: url, request: request)
        let state = try XCTUnwrap(loaded)
        XCTAssertEqual(state.current.activityCoverage, .partial)
        XCTAssertEqual(state.prior?.activityCoverage, .full)
        XCTAssertEqual(state.current.distinctSongs, 4)
        XCTAssertEqual(state.prior?.distinctSongs, 2)
        let songs = try XCTUnwrap(state.songsDelta())
        XCTAssertEqual(songs.priorValue, 2)
        XCTAssertEqual(songs.delta.text, "+50% vs Feb 1–28")
        XCTAssertEqual(songs.priorLabel, "Feb 1–28, 2024")
    }
    @MainActor func testCancelledLoadReturnsNil() async throws {
        let dir = try recoveryTempDirectory("home-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeRecoveryDatabase(to: url, milliseconds: 120_000)
        let request = HomeDatabaseRequest(
            sourcePath: dir.appendingPathComponent("dashboard.json").path,
            startDate: "2024-03-12", endDate: "2024-03-12",
            priorStartDate: nil, priorEndDate: nil,
            priorLabel: nil, priorSuffix: nil, artist: nil
        )
        let task = Task { await HomeDatabaseLoader.load(url: url, request: request) }
        task.cancel()
        let loaded = await task.value
        XCTAssertNil(loaded)
        let besideTask = Task { await HomeDatabaseLoader.load(beside: request.sourcePath, request: request) }
        besideTask.cancel()
        let besideLoaded = await besideTask.value
        XCTAssertNil(besideLoaded)
    }
    @MainActor func testIdenticalInFlightRequestLoadsOnce() async throws {
        let dir = try recoveryTempDirectory("home-inflight")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json")
        try FileManager.default.copyItem(at: recoveryFixtureURL(), to: dashboard)
        try writeRecoveryDatabase(to: dir.appendingPathComponent("listening.duckdb"), milliseconds: 60_000)
        let store = DashboardStore.load(path: dashboard.path)
        let coordinator = HomeDatabaseCoordinator()
        var callbacks = 0
        func resolve() -> HomeDatabaseState? {
            coordinator.resolve(sourcePath: dashboard.path, store: store, snapshot: store.snapshot, effectivePeriod: nil) { _ in callbacks += 1 }
        }
        for _ in 0..<3 { XCTAssertNil(resolve()) }
        await waitForRecovery { coordinator.state != nil }
        let loaded = try XCTUnwrap(coordinator.state)
        XCTAssertEqual(loaded.current.durationMilliseconds, 60_000)
        XCTAssertEqual(resolve(), loaded)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(callbacks, 1)
    }
    @MainActor func testGenerationValidationReuseCorruptionAndRestore() async throws {
        let root = try recoveryTempDirectory("home-gen-root"), input = try recoveryTempDirectory("home-gen-input")
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: input) }
        let published = try publishRecoveryGeneration(root: root, input: input, milliseconds: 120_000)
        let dashboard = published.dashboard, store = DashboardStore.load(path: dashboard.path)
        let coordinator = HomeDatabaseCoordinator()
        var callbacks: [HomeDatabaseState?] = []
        func resolve() -> HomeDatabaseState? { coordinator.resolve(sourcePath: dashboard.path, store: store, snapshot: store.snapshot, effectivePeriod: nil) { callbacks.append($0) } }
        XCTAssertNil(resolve())
        await waitForRecovery { coordinator.state != nil }
        let loaded = try XCTUnwrap(coordinator.state)
        XCTAssertEqual(loaded.current.durationMilliseconds, 120_000)
        XCTAssertEqual(resolve(), loaded)
        store.setRange(.days7)
        XCTAssertNil(resolve())
        await waitForRecovery { coordinator.state?.request.startDate == "2024-03-09" }
        let databaseURL = published.directory.appendingPathComponent("listening.duckdb")
        let original = try Data(contentsOf: databaseURL)
        try Data(repeating: 32, count: original.count).write(to: databaseURL)
        let corruptCallbacks = callbacks.count
        _ = resolve()
        await waitForRecovery { callbacks.count > corruptCallbacks }
        XCTAssertNil(coordinator.state)
        try original.write(to: databaseURL)
        let restoredCallbacks = callbacks.count
        _ = resolve()
        await waitForRecovery { callbacks.count > restoredCallbacks }
        XCTAssertEqual(coordinator.state?.current.durationMilliseconds, 120_000)
    }
    @MainActor func testTransientFailureRetriesAndBoundedFallbackRecoversAfterInvalidate() async throws {
        let dir = try recoveryTempDirectory("home-transient")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json")
        try FileManager.default.copyItem(at: recoveryFixtureURL(), to: dashboard)
        let databaseURL = dir.appendingPathComponent("listening.duckdb")
        try Data("not a database".utf8).write(to: databaseURL)
        let store = DashboardStore.load(path: dashboard.path)
        let coordinator = HomeDatabaseCoordinator()
        var callbacks: [HomeDatabaseState?] = []
        func resolve(_ target: HomeDatabaseCoordinator = coordinator, _ onChange: @escaping @MainActor (HomeDatabaseState?) -> Void) -> HomeDatabaseState? {
            target.resolve(sourcePath: dashboard.path, store: store, snapshot: store.snapshot, effectivePeriod: nil, onChange: onChange)
        }
        _ = resolve { callbacks.append($0) }
        await waitForRecovery { callbacks.count == 1 }
        XCTAssertNil(coordinator.state)
        try writeRecoveryDatabase(to: databaseURL, milliseconds: 60_000)
        _ = resolve { callbacks.append($0) }
        await waitForRecovery { coordinator.state != nil }
        XCTAssertEqual(coordinator.state?.current.durationMilliseconds, 60_000)
        let bounded = HomeDatabaseCoordinator()
        var failures = 0
        func resolveBounded() -> HomeDatabaseState? { resolve(bounded) { if $0 == nil { failures += 1 } } }
        try Data("still not a database".utf8).write(to: databaseURL)
        for _ in 0..<3 {
            let before = failures
            _ = resolveBounded()
            await waitForRecovery { failures == before + 1 }
        }
        XCTAssertEqual(failures, 3)
        _ = resolveBounded()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(failures, 3)
        XCTAssertNil(bounded.state)
        try writeRecoveryDatabase(to: databaseURL, milliseconds: 60_000)
        bounded.invalidate()
        let beforeRecovery = failures
        XCTAssertNil(resolveBounded())
        await waitForRecovery { bounded.state != nil }
        XCTAssertEqual(bounded.state?.current.durationMilliseconds, 60_000)
        XCTAssertEqual(failures, beforeRecovery)
    }
    @MainActor func testStaleResultsAreRejectedAfterReplacementAndInvalidation() async throws {
        let root = try recoveryTempDirectory("home-stale-root"), input = try recoveryTempDirectory("home-stale-input")
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: input) }
        let first = try publishRecoveryGeneration(root: root, input: input, milliseconds: 10_000)
        let second = try publishRecoveryGeneration(root: root, input: input, milliseconds: 250_000)
        let firstStore = DashboardStore.load(path: first.dashboard.path)
        let secondStore = DashboardStore.load(path: second.dashboard.path)
        let coordinator = HomeDatabaseCoordinator()
        var callbacks: [HomeDatabaseState?] = []
        func resolve(_ dashboard: URL, _ store: DashboardStore) -> HomeDatabaseState? { coordinator.resolve(sourcePath: dashboard.path, store: store, snapshot: store.snapshot, effectivePeriod: nil) { callbacks.append($0) } }
        _ = resolve(first.dashboard, firstStore)
        _ = resolve(second.dashboard, secondStore)
        await waitForRecovery { coordinator.state != nil }
        let state = try XCTUnwrap(coordinator.state)
        XCTAssertEqual(state.request.sourcePath, second.dashboard.path)
        XCTAssertEqual(state.current.durationMilliseconds, 250_000)
        XCTAssertEqual(callbacks.count, 1)
        coordinator.invalidate()
        XCTAssertNil(coordinator.state)
        let before = callbacks.count
        _ = resolve(second.dashboard, secondStore)
        coordinator.invalidate()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(callbacks.count, before)
        XCTAssertNil(coordinator.state)
        _ = resolve(second.dashboard, secondStore)
        await waitForRecovery { coordinator.state != nil }
        XCTAssertEqual(coordinator.state?.current.durationMilliseconds, 250_000)
        XCTAssertEqual(callbacks.count, before + 1)
    }

    @MainActor func testDatabaseStartupSkipsDisabledStatisticsAndTopographyPreloadsWhileLegacyFallsBack() async throws {
        _ = NSApplication.shared
        let databaseDir = try recoveryTempDirectory("home-db-preload")
        let legacyDir = try recoveryTempDirectory("home-legacy-preload")
        defer {
            try? FileManager.default.removeItem(at: databaseDir)
            try? FileManager.default.removeItem(at: legacyDir)
        }
        for dir in [databaseDir, legacyDir] {
            try FileManager.default.copyItem(at: recoveryFixtureURL(), to: dir.appendingPathComponent("dashboard.json"))
            try writeRecoveryStatisticsAndTopography(in: dir)
        }
        try writeRecoveryDatabase(to: databaseDir.appendingPathComponent("listening.duckdb"), milliseconds: 120_000)
        let databaseDashboard = databaseDir.appendingPathComponent("dashboard.json")
        let legacyDashboard = legacyDir.appendingPathComponent("dashboard.json")
        XCTAssertNotNil(ListeningDatabaseLocation.url(beside: databaseDashboard.path))
        XCTAssertNil(ListeningDatabaseLocation.url(beside: legacyDashboard.path))
        XCTAssertNotNil(StatisticsArchive.load(beside: databaseDashboard.path))
        XCTAssertNotNil(TopographyArchive.load(beside: databaseDashboard.path))

        let suiteName = "HomePreloadGateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let databaseController = DashboardWindowController(
            store: DashboardStore.load(path: databaseDashboard.path),
            sessionStore: SessionStateStore(defaults: defaults)
        )
        defer { databaseController.window?.close() }
        let legacyController = DashboardWindowController(
            store: DashboardStore.load(path: legacyDashboard.path),
            sessionStore: SessionStateStore(defaults: defaults)
        )
        defer { legacyController.window?.close() }

        let legacyLoaded = await InsightTestSupport.waitUntil {
            legacyController.homeStatsArchive != nil && legacyController.homeChartsPair.topographyArchive != nil
        }
        XCTAssertTrue(legacyLoaded)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(databaseController.homeStatsArchive)
        XCTAssertNil(databaseController.homeChartsPair.topographyArchive)
        XCTAssertNil(databaseController.homeSongsArchive)
        XCTAssertTrue(databaseController.homeSongScopeIndex.isEmpty)
        XCTAssertNotNil(legacyController.homeStatsArchive)
        XCTAssertNotNil(legacyController.homeChartsPair.topographyArchive)
    }
}

final class HomeListeningContextTests: XCTestCase {
    func testArbitraryFilteredPeriodUsesActualInclusiveDays() throws {
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2023-10-01", artist: "Example", genre: nil, milliseconds: 10),
            DashboardRow(date: "2024-01-01", artist: "Example", genre: nil, milliseconds: 20)
        ], endDate: try XCTUnwrap(CivilDate.parseISO("2024-03-01")))
        let first = try XCTUnwrap(CivilDate.parseISO("2023-12-15")).dayNumber
        store.selectPeriod(ListeningPeriod(kind: .era, title: "Selection", days: first...(first + 42), note: ""))
        XCTAssertTrue(store.toggleArtist(named: "Example"))
        let request = try XCTUnwrap(HomeDatabaseRequest.make(store: store, snapshot: store.snapshot,
                                                             effectivePeriod: store.period, sourcePath: "synthetic"))
        XCTAssertEqual(request.currentQuery, ListeningQuery(startDate: "2023-12-15", endDate: "2024-01-26", artist: "Example"))
        XCTAssertEqual(request.priorQuery, ListeningQuery(startDate: "2023-11-02", endDate: "2023-12-14", artist: "Example"))
        XCTAssertEqual(request.artistKey, "example")
        XCTAssertTrue(request.matches(store.snapshot, sourcePath: "synthetic"))
        _ = store.clearArtistFilter()
        XCTAssertFalse(request.matches(store.snapshot, sourcePath: "synthetic"))
    }

    @MainActor func testSamePathReplacementDuringLoadAndAfterCache() async throws {
        let dir = try recoveryTempDirectory("home-context")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json")
        let db = dir.appendingPathComponent("listening.duckdb")
        try FileManager.default.copyItem(at: recoveryFixtureURL(), to: dashboard)
        let store = DashboardStore.load(path: dashboard.path)
        store.setCustomRange(days: 43)
        let coordinator = HomeDatabaseCoordinator()
        var callbacks = 0
        func resolve() -> HomeDatabaseState? {
            coordinator.resolve(sourcePath: dashboard.path, store: store, snapshot: store.snapshot,
                                effectivePeriod: nil) { _ in callbacks += 1 }
        }
        XCTAssertNil(resolve())
        let obsolete = coordinator.request
        try writeRecoveryDatabase(to: db, milliseconds: 500)
        XCTAssertNil(resolve())
        XCTAssertNotEqual(coordinator.request, obsolete)
        await waitForRecovery { !coordinator.isLoading }
        let loaded = try XCTUnwrap(coordinator.state)
        XCTAssertEqual(callbacks, 1)
        XCTAssertEqual(loaded.current.durationMilliseconds, 500)
        XCTAssertEqual(loaded.request.priorStartDate, "2023-12-21")
        XCTAssertEqual(loaded.priorCoverage?.activity, "2024-01-01"..."2024-02-01")
        XCTAssertNil(loaded.currentCoverage.dailyTracks)
        XCTAssertEqual(resolve(), loaded)
        try writeRecoveryDatabase(to: db, milliseconds: 800)
        XCTAssertNil(resolve())
        XCTAssertNil(coordinator.state)
        await waitForRecovery { !coordinator.isLoading }
        XCTAssertEqual(coordinator.state?.current.durationMilliseconds, 800)
        XCTAssertEqual(callbacks, 2)
    }
}
