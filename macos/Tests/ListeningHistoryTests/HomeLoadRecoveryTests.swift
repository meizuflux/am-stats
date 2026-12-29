import DuckDB
import XCTest
@testable import ListeningHistory
private let recoveryReports = ["replay", "insights", "statistics", "song_behavior", "eras"]
private func recoveryTempDirectory(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
private func recoveryFixtureURL() -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/synthetic_snapshot.json")
}
private func writeRecoveryDatabase(to url: URL, milliseconds: Int, snapshotID: String = UUID().uuidString) throws {
    try DuckDBTestFixture.writeV2Database(
        to: url,
        snapshotID: snapshotID,
        activityRows: [
            V2ActivityRow(date: "2024-01-01", hour: 0, artist: "Artist A", title: "Seed", milliseconds: 1, trackID: 99),
            V2ActivityRow(date: "2024-03-12", hour: 12, artist: "Artist A", title: "Song S", milliseconds: Int64(milliseconds), trackID: 1),
            V2ActivityRow(date: "2024-03-15", hour: 0, artist: "Artist A", title: "End", milliseconds: 1, trackID: 98)
        ],
        dailyAvailability: "missing"
    )
}
private func writeMatchedRangeDatabase(to url: URL) throws {
    var rows: [V2ActivityRow] = [
        V2ActivityRow(date: "2024-01-01", hour: 0, artist: "Artist B", title: "Seed", milliseconds: 1, trackID: 99),
        V2ActivityRow(date: "2024-02-01", hour: 1, artist: "Artist A", title: "Song 1", milliseconds: 1_000, trackID: 1),
        V2ActivityRow(date: "2024-02-01", hour: 2, artist: "Artist B", title: "Song B", milliseconds: 1_000, trackID: 10),
        V2ActivityRow(date: "2024-02-02", hour: 3, artist: "Artist A", title: "Song 2", milliseconds: 1_000, trackID: 2),
        V2ActivityRow(date: "2024-03-01", hour: 4, artist: "Artist A", title: "Song 1", milliseconds: 1_000, trackID: 1),
        V2ActivityRow(date: "2024-03-02", hour: 5, artist: "Artist A", title: "Song 2", milliseconds: 1_000, trackID: 2),
        V2ActivityRow(date: "2024-03-03", hour: 6, artist: "Artist A", title: "Song 3", milliseconds: 1_000, trackID: 3),
        V2ActivityRow(date: "2024-03-03", hour: 7, artist: "Artist B", title: "Song B2", milliseconds: 1_000, trackID: 11),
        V2ActivityRow(date: "2024-03-29", hour: 8, artist: "Artist A", title: "Song Late", milliseconds: 1_000, trackID: 4)
    ]
    // In v2, unobserved days are genuine gaps (nil, not 0). Mark Feb 3–28 and Mar 4–28 as observed
    // via unrelated Artist B activity so the matched comparison genuinely spans Feb 1–28 vs Mar 1–28.
    for day in 3...28 {
        rows.append(V2ActivityRow(
            date: String(format: "2024-02-%02d", day), hour: 12,
            artist: "Artist B", title: "Song B", milliseconds: 100, trackID: 10
        ))
    }
    for day in 4...28 {
        rows.append(V2ActivityRow(
            date: String(format: "2024-03-%02d", day), hour: 12,
            artist: "Artist B", title: "Song B2", milliseconds: 100, trackID: 11
        ))
    }
    try DuckDBTestFixture.writeV2Database(
        to: url,
        activityRows: rows,
        dailyAvailability: "missing"
    )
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
    let reports: [(String, [String: Any])] = [
        ("replay", ["schemaVersion": 1, "through": "2024-03-15", "periods": [Any]()]),
        ("insights", ["schemaVersion": 1, "through": "2024-03-15", "insights": [Any]()]),
        ("statistics", ["schemaVersion": 1, "through": "2024-03-15", "periods": [Any]()]),
        ("song_behavior", ["schemaVersion": 2, "through": "2024-03-15", "hoursBasis": "utc_end", "songs": [Any]()]),
        ("eras", ["schema_version": 1, "through": "2024-03-15", "primary": [String: Any]()])
    ]
    for (name, object) in reports { try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: directory.appendingPathComponent("\(name).json")) }
}
private func publishRecoveryGeneration(root: URL, input: URL, milliseconds: Int) throws -> (dashboard: URL, directory: URL) {
    let generation = try SnapshotGeneration(root: root, input: input)
    try writeRecoveryReports(in: generation.directory)
    try writeRecoveryDatabase(to: generation.directory.appendingPathComponent("listening.duckdb"), milliseconds: milliseconds, snapshotID: generation.id.uuidString)
    let dashboard = try generation.publish(successful: Set(recoveryReports), cancelled: { false })
    return (dashboard, generation.directory)
}
@MainActor
private func waitForRecovery(timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async {
    _ = await InsightTestSupport.waitUntil(
        timeoutNanoseconds: UInt64(max(0, timeout) * 1_000_000_000),
        condition
    )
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
            priorLabel: "Last year", priorSuffix: "vs last year", artist: " Artist A "
        )
        let loaded = await HomeDatabaseLoader.load(url: url, request: request)
        let state = try XCTUnwrap(loaded)
        XCTAssertEqual(state.current.durationMilliseconds, 120_000)
        XCTAssertEqual(state.current.topSongs.map(\.songKey), ["track:1"])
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
            priorLabel: "February 2024", priorSuffix: "vs February 2024", artist: " Artist A "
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
        let databaseURL = dir.appendingPathComponent("listening.duckdb")
        try writeRecoveryDatabase(to: databaseURL, milliseconds: 60_000)
        let store = DashboardStore.load(path: databaseURL.path)
        let coordinator = HomeDatabaseCoordinator()
        var callbacks = 0
        func resolve() -> HomeDatabaseState? {
            coordinator.resolve(sourcePath: databaseURL.path, store: store, snapshot: store.snapshot, effectivePeriod: nil) { _ in callbacks += 1 }
        }
        for _ in 0..<3 { XCTAssertNil(resolve()) }
        await waitForRecovery { coordinator.state != nil }
        let loaded = try XCTUnwrap(coordinator.state)
        XCTAssertEqual(loaded.current.durationMilliseconds, 60_001)
        XCTAssertEqual(resolve(), loaded)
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
        XCTAssertEqual(loaded.current.durationMilliseconds, 120_001)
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
        XCTAssertEqual(coordinator.state?.current.durationMilliseconds, 120_001)
    }
    @MainActor func testTransientFailureRetriesAndBoundedFallbackRecoversAfterInvalidate() async throws {
        let dir = try recoveryTempDirectory("home-transient")
        defer { try? FileManager.default.removeItem(at: dir) }
        let databaseURL = dir.appendingPathComponent("listening.duckdb")
        try writeRecoveryDatabase(to: databaseURL, milliseconds: 60_000)
        let store = DashboardStore.load(path: databaseURL.path)
        try Data("not a database".utf8).write(to: databaseURL)
        let coordinator = HomeDatabaseCoordinator()
        var callbacks: [HomeDatabaseState?] = []
        func resolve(_ target: HomeDatabaseCoordinator = coordinator, _ onChange: @escaping @MainActor (HomeDatabaseState?) -> Void) -> HomeDatabaseState? {
            target.resolve(sourcePath: databaseURL.path, store: store, snapshot: store.snapshot, effectivePeriod: nil, onChange: onChange)
        }
        _ = resolve { callbacks.append($0) }
        await waitForRecovery { callbacks.count == 1 }
        XCTAssertNil(coordinator.state)
        try writeRecoveryDatabase(to: databaseURL, milliseconds: 60_000)
        _ = resolve { callbacks.append($0) }
        await waitForRecovery { coordinator.state != nil }
        XCTAssertEqual(coordinator.state?.current.durationMilliseconds, 60_001)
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
        XCTAssertEqual(failures, 3)
        XCTAssertNil(bounded.state)
        try writeRecoveryDatabase(to: databaseURL, milliseconds: 60_000)
        bounded.invalidate()
        let beforeRecovery = failures
        XCTAssertNil(resolveBounded())
        await waitForRecovery { bounded.state != nil }
        XCTAssertEqual(bounded.state?.current.durationMilliseconds, 60_001)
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
        XCTAssertEqual(state.current.durationMilliseconds, 250_001)
        XCTAssertEqual(callbacks.count, 1)
        coordinator.invalidate()
        XCTAssertNil(coordinator.state)
        let before = callbacks.count
        _ = resolve(second.dashboard, secondStore)
        coordinator.invalidate()
        XCTAssertEqual(callbacks.count, before)
        XCTAssertNil(coordinator.state)
        _ = resolve(second.dashboard, secondStore)
        await waitForRecovery { coordinator.state != nil }
        XCTAssertEqual(coordinator.state?.current.durationMilliseconds, 250_001)
        XCTAssertEqual(callbacks.count, before + 1)
    }

    @MainActor func testDatabaseStartupSkipsDisabledStatisticsAndTopographyPreloads() async throws {
        _ = NSApplication.shared
        let databaseDir = try recoveryTempDirectory("home-db-preload")
        defer { try? FileManager.default.removeItem(at: databaseDir) }
        try writeRecoveryStatisticsAndTopography(in: databaseDir)
        let databaseURL = databaseDir.appendingPathComponent("listening.duckdb")
        try writeRecoveryDatabase(to: databaseURL, milliseconds: 120_000)
        XCTAssertNotNil(ListeningDatabaseLocation.url(beside: databaseURL.path))
        XCTAssertNotNil(StatisticsArchive.load(beside: databaseURL.path))
        XCTAssertNotNil(TopographyArchive.load(beside: databaseURL.path))

        let suiteName = "HomePreloadGateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let databaseController = DashboardWindowController(
            store: DashboardStore.load(path: databaseURL.path),
            sessionStore: SessionStateStore(defaults: defaults)
        )
        defer { databaseController.window?.close() }
        await databaseController.preloads.waitForCompletion()
        XCTAssertNil(databaseController.homeStatsArchive)
        XCTAssertNil(databaseController.homeChartsPair.topographyArchive)
        XCTAssertNil(databaseController.homeSongsArchive)
        XCTAssertTrue(databaseController.homeSongScopeIndex.isEmpty)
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
        let db = dir.appendingPathComponent("listening.duckdb")
        try DuckDBTestFixture.writeDatabaseFromSnapshotJSON(recoveryFixtureURL(), to: db)
        let store = DashboardStore.load(path: db.path)
        store.setCustomRange(days: 43)
        let coordinator = HomeDatabaseCoordinator()
        var callbacks = 0
        func resolve() -> HomeDatabaseState? {
            coordinator.resolve(sourcePath: db.path, store: store, snapshot: store.snapshot,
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
        XCTAssertEqual(loaded.current.durationMilliseconds, 501)
        XCTAssertEqual(loaded.request.priorStartDate, "2023-12-21")
        XCTAssertEqual(loaded.priorCoverage?.activity, "2024-01-01"..."2024-02-01")
        XCTAssertNil(loaded.currentCoverage.dailyTracks)
        XCTAssertEqual(resolve(), loaded)
        try writeRecoveryDatabase(to: db, milliseconds: 800)
        XCTAssertNil(resolve())
        XCTAssertNil(coordinator.state)
        await waitForRecovery { !coordinator.isLoading }
        XCTAssertEqual(coordinator.state?.current.durationMilliseconds, 801)
        XCTAssertEqual(callbacks, 2)
    }
}
