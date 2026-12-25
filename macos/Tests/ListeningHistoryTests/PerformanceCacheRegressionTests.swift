import AppKit
import XCTest
@testable import ListeningHistory

private actor DiscoveryLoadProbe {
    private let archive: DiscoveryArchive?
    private var calls = 0
    private var startWaiters: [(call: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var released = false
    init(archive: DiscoveryArchive?) { self.archive = archive }
    func load(_ path: String?) async -> DiscoveryArchive? {
        calls += 1
        for waiter in startWaiters where waiter.call <= calls {
            waiter.continuation.resume()
        }
        startWaiters.removeAll { $0.call <= calls }
        if !released {
            await withCheckedContinuation { continuation in
                if released { continuation.resume() } else { releaseWaiters.append(continuation) }
            }
        }
        return archive
    }
    func waitForStart(call: Int = 1) async {
        guard calls < call else { return }
        await withCheckedContinuation { startWaiters.append((call, $0)) }
    }
    func releaseAll() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
    var callCount: Int { calls }
}

/// Regression coverage for the performance-focused caches, indexes, and
/// view-reuse paths. Synthetic fixtures only; no private listening data.
final class PerformanceCacheRegressionTests: XCTestCase {
    func testDayAggregatesMatchLinearScan() {
        let rows = [
            DashboardRow(date: "2024-03-14", artist: "A", genre: "Pop", milliseconds: 1000),
            DashboardRow(date: "2024-03-15", artist: "A", genre: "Pop", milliseconds: 2000),
            DashboardRow(date: "2024-03-15", artist: nil, genre: "Rock", milliseconds: 3000),
            DashboardRow(date: "2024-03-15", artist: "B", genre: nil, milliseconds: 4000),
            DashboardRow(date: "2024-03-13", artist: "A", genre: "Pop", milliseconds: 500)
        ]
        let end = CivilDate(year: 2024, month: 3, day: 15)
        let store = DashboardStore(rawRows: rows, endDate: end)
        for daysAgo in 0...2 {
            let expectedEntries = store.entries.filter { $0.daysAgo == daysAgo }
            let total = expectedEntries.reduce(Int64(0)) { $0 + $1.milliseconds }
            var expectedTotals: [Int: Int64] = [:]
            for entry in expectedEntries {
                expectedTotals[entry.artistIndex, default: 0] += entry.milliseconds
            }
            let aggregates = store.dayAggregates(daysAgo: daysAgo)
            XCTAssertEqual(aggregates.total, total)
            XCTAssertEqual(aggregates.artistTotals, expectedTotals)
            XCTAssertEqual(Set(store.entries(forDaysAgo: daysAgo).map(\.milliseconds)),
                           Set(expectedEntries.map(\.milliseconds)))
        }
        let daySlice = store.entries(inDays: CivilDate(year: 2024, month: 3, day: 14).dayNumber...CivilDate(year: 2024, month: 3, day: 15).dayNumber)
        XCTAssertEqual(Set(daySlice.map(\.milliseconds)), Set([1000, 2000, 3000, 4000]))
    }

    func testDiscoveryPreparedIndexMatchesReferenceSearchGroupingAndNeighbors() throws {
        let tracks = [
            DiscoveryTrack(id: "a", title: "Hold Me", artist: "Aurora Lane", album: "Single", neighbors: [
                DiscoveryNeighbor(id: "b", score: 0.8)
            ]),
            DiscoveryTrack(id: "b", title: "hold me", artist: "aurorá lane", album: "Deluxe", neighbors: [
                DiscoveryNeighbor(id: "a", score: 0.7)
            ]),
            DiscoveryTrack(id: "c", title: "Common Song 1", artist: nil, album: nil, neighbors: []),
            DiscoveryTrack(id: "d", title: "Common Song 2", artist: "  ", album: "Tape", neighbors: [
                DiscoveryNeighbor(id: "c", score: 0.2)
            ])
        ]
        let archive = try XCTUnwrap(DiscoveryArchive.normalized(DiscoveryArchive(schemaVersion: 1, tracks: tracks)))
        let index = DiscoverySearchIndex(archive: archive)
        XCTAssertEqual(index.tracksByID.count, archive.tracks.count)

        for limit in [1, 2, 12] {
            for query in ["hold", "auRoRá", "common", "single", "  ", "missing"] {
                let fullMatches = DiscoveryPresentation.searchResults(archive.tracks, query: query)
                let fullGroups = DiscoveryPresentation.groupTracks(fullMatches)
                let limited = index.searchLimited(query: query, limit: limit)
                XCTAssertEqual(limited.matchCount, fullMatches.count)
                XCTAssertEqual(limited.groupCount, fullGroups.count)
                XCTAssertEqual(limited.matches.map(\.id), Array(fullMatches.prefix(limit)).map(\.id))
                XCTAssertEqual(limited.groups.map(\.key), Array(fullGroups.prefix(limit)).map(\.key))
                XCTAssertEqual(limited.groups.map { $0.tracks.map(\.id) },
                               Array(fullGroups.prefix(limit)).map { $0.tracks.map(\.id) })
                let full = index.search(query: query)
                XCTAssertEqual(full.matches.map(\.id), fullMatches.map(\.id))
                XCTAssertEqual(full.groups.map(\.key), fullGroups.map(\.key))
            }
        }
        let seed = try XCTUnwrap(archive.tracks.first { $0.id == "a" })
        XCTAssertEqual(index.rankedNeighbors(for: seed).map(\.track.id),
                       DiscoveryPresentation.rankedNeighbors(for: seed, in: archive).map(\.track.id))
    }

    @MainActor
    func testDiscoveryReentryResetClearsQuerySeedAndNeighbors() throws {
        _ = NSApplication.shared
        let dir = try DiscoveryTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let view = DiscoveryView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        view.setSearchQuery("aurora")
        XCTAssertTrue(view.seedButtons.count > 0)
        view.selectSeed(id: "a")
        XCTAssertEqual(view.selectedSeedID, "a")
        XCTAssertFalse(view.neighborRows.isEmpty)
        view.toggleGroup(key: "artist:aurora lane|title:hold me")
        view.resetForReentry()
        XCTAssertEqual(view.searchQuery, "")
        XCTAssertEqual(view.searchField.stringValue, "")
        XCTAssertNil(view.selectedSeedID)
        XCTAssertNil(view.selectedSeed)
        XCTAssertTrue(view.neighbors.isEmpty)
        XCTAssertTrue(view.neighborRows.isEmpty)
        XCTAssertTrue(view.seedButtons.isEmpty)
        XCTAssertTrue(view.neighborRows.isEmpty)
        XCTAssertTrue(view.neighborsStack.isHidden)
    }

    @MainActor
    func testCachedInsightsAndErasViewsPreserveStateOnReentry() throws {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Rewrite eras.json to match the fixture's all-time total so the eras view loads.
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        let total = store.computeTotalMilliseconds(for: .allTime)
        let eras = """
        {"validation":{"actual_recorded_ms":\(total)},"primary":{"eras_compact":[
        {"block_start_monday":"2023-12-11","start_monday":"2023-12-11","end_sunday":"2024-01-28","confidence":"low","supported_weeks":7},
        {"block_start_monday":"2023-12-11","start_monday":"2024-01-29","end_sunday":"2024-03-17","confidence":"medium","supported_weeks":7}]}}
        """
        try eras.write(to: dir.appendingPathComponent("eras.json"), atomically: true, encoding: .utf8)

        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        let content = try XCTUnwrap(window.contentView)
        defer { window.close() }

        controller.navigation.select(.insights)
        content.layoutSubtreeIfNeeded()
        let insights = try XCTUnwrap(controller.insightsView)
        let firstInsights = insights
        insights.selectPeriod(key: "2024-01")
        XCTAssertEqual(insights.selectedPeriodKey, "2024-01")
        controller.navigation.select(.overview)
        content.layoutSubtreeIfNeeded()
        controller.navigation.select(.insights)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(controller.insightsView === firstInsights)
        XCTAssertEqual(insights.selectedPeriodKey, "2024-01")

        controller.navigation.select(.eras)
        content.layoutSubtreeIfNeeded()
        let erasView = try XCTUnwrap(controller.erasView)
        XCTAssertEqual(erasView.selectedIndex, 1)
        erasView.selectEra(at: 0, animated: false, notify: true)
        XCTAssertEqual(erasView.selectedIndex, 0)
        controller.navigation.select(.overview)
        content.layoutSubtreeIfNeeded()
        controller.navigation.select(.eras)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(controller.erasView === erasView)
        XCTAssertEqual(erasView.selectedIndex, 0)
        XCTAssertEqual(store.period?.title, "Era 1")
    }

    @MainActor
    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
        for _ in 0..<150 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    @MainActor
    func testDiscoveryLoaderCancellationCacheReuseAndSourceInvalidation() async throws {
        let probe = DiscoveryLoadProbe(archive: DiscoveryTestSupport.archive())
        let loader = DashboardSectionLoader()
        loader.discoveryLoader = { await probe.load($0) }
        let source = "/tmp/dashboard.json"
        let pending = Task { await loader.loadDiscoveryArchive(sourcePath: source) }
        await probe.waitForStart()
        loader.cancelDiscoveryLoad()
        await probe.releaseAll()
        let cancelled = await pending.value
        XCTAssertNil(cancelled)
        XCTAssertFalse(loader.hasLoadedDiscovery(sourcePath: source))
        let first = await loader.loadDiscoveryArchive(sourcePath: source)
        let second = await loader.loadDiscoveryArchive(sourcePath: source)
        XCTAssertEqual(first?.tracks.map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(second, first)
        let calls = await probe.callCount
        XCTAssertEqual(calls, 2)
        let dirA = try DiscoveryTestSupport.makeDirectory()
        let dirB = try DiscoveryTestSupport.makeDirectory(archive: DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "z", title: "Only B", artist: "Solo", neighbors: [])
        ]))
        defer { try? FileManager.default.removeItem(at: dirA); try? FileManager.default.removeItem(at: dirB) }
        let pathA = dirA.appendingPathComponent("dashboard.json").path
        let pathB = dirB.appendingPathComponent("dashboard.json").path
        loader.discoveryLoader = { await DiscoveryArchive.loadPrepared(beside: $0) }
        let a = await loader.loadDiscoveryArchive(sourcePath: pathA)
        let b = await loader.loadDiscoveryArchive(sourcePath: pathB)
        XCTAssertEqual(a?.tracks.map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(b?.tracks.map(\.id), ["z"])
        loader.resetDiscovery(sourcePath: pathA)
        XCTAssertFalse(loader.hasLoadedDiscovery(sourcePath: pathA))
        XCTAssertTrue(loader.hasLoadedDiscovery(sourcePath: pathB))
    }

    @MainActor
    func testCancellingOneDiscoveryCallerKeepsSharedLoadAliveForSurvivor() async throws {
        let probe = DiscoveryLoadProbe(archive: DiscoveryTestSupport.archive())
        let loader = DashboardSectionLoader()
        loader.discoveryLoader = { await probe.load($0) }
        let source = "/tmp/dashboard-shared.json"
        let cancelled = Task { await loader.loadDiscoveryArchive(sourcePath: source) }
        await probe.waitForStart()
        let survivor = Task { await loader.loadDiscoveryArchive(sourcePath: source) }
        let overlapped = await waitUntil { loader.discoveryWaiterCount == 2 }
        XCTAssertTrue(overlapped)
        cancelled.cancel()
        let cancelledResult = await cancelled.value
        XCTAssertNil(cancelledResult)
        XCTAssertEqual(loader.discoveryWaiterCount, 1)
        XCTAssertFalse(loader.hasLoadedDiscovery(sourcePath: source))
        await probe.releaseAll()
        let survivorResult = await survivor.value
        XCTAssertEqual(survivorResult?.tracks.map(\.id), ["a", "b", "c", "d"])
        XCTAssertTrue(loader.hasLoadedDiscovery(sourcePath: source))
        XCTAssertEqual(loader.discoveryWaiterCount, 0)
        let cached = await loader.loadDiscoveryArchive(sourcePath: source)
        XCTAssertEqual(cached, survivorResult)
        let calls = await probe.callCount
        XCTAssertEqual(calls, 1)
        loader.resetDiscovery(sourcePath: source)
        let reloaded = await loader.loadDiscoveryArchive(sourcePath: source)
        XCTAssertEqual(reloaded, survivorResult)
        let reloadCalls = await probe.callCount
        XCTAssertEqual(reloadCalls, 2)
    }

    @MainActor
    func testInactiveDiscoveryCompletionDoesNotMountUntilSelected() async throws {
        _ = NSApplication.shared
        let dir = try DiscoveryTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        let probe = DiscoveryLoadProbe(archive: DiscoveryTestSupport.archive())
        let controller = DashboardWindowController(store: store)
        controller.sectionLoader.discoveryLoader = { await probe.load($0) }
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        controller.navigation.select(.discovery)
        await probe.waitForStart()
        controller.navigation.select(.overview)
        await probe.releaseAll()
        let cached = await waitUntil {
            controller.sectionLoader.hasLoadedDiscovery(sourcePath: store.sourcePath)
        }
        XCTAssertTrue(cached)
        XCTAssertNil(controller.discoveryView)
        controller.navigation.select(.discovery)
        let view = try XCTUnwrap(controller.discoveryView)
        XCTAssertEqual(view.archive?.tracks.map(\.id), ["a", "b", "c", "d"])
    }

    @MainActor
    func testCachedDiscoveryViewReusesInstanceAndPreservesState() async throws {
        _ = NSApplication.shared
        let dir = try DiscoveryTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        let content = try XCTUnwrap(window.contentView)
        defer { window.close() }
        controller.navigation.select(.discovery)
        content.layoutSubtreeIfNeeded()
        _ = await waitUntil { controller.discoveryView != nil }
        let view = try XCTUnwrap(controller.discoveryView)
        view.setSearchQuery("aurora")
        view.selectSeed(id: "a")
        XCTAssertEqual(view.selectedSeedID, "a")
        controller.navigation.select(.overview)
        content.layoutSubtreeIfNeeded()
        controller.navigation.select(.discovery)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(controller.discoveryView === view)
        XCTAssertEqual(view.searchQuery, "aurora")
        XCTAssertEqual(view.selectedSeedID, "a")
        XCTAssertFalse(view.neighborRows.isEmpty)
        XCTAssertFalse(view.neighborsStack.isHidden)
    }

    @MainActor
    func testNilSourceDiscoveryShowsUnavailableStateWithoutReloadLoop() async throws {
        _ = NSApplication.shared
        let rows = [DashboardRow(date: "2024-03-14", artist: "A", genre: "Pop", milliseconds: 1000)]
        let store = DashboardStore(rawRows: rows, endDate: CivilDate(year: 2024, month: 3, day: 14))
        XCTAssertNil(store.sourcePath)
        let probe = DiscoveryLoadProbe(archive: DiscoveryTestSupport.archive())
        let controller = DashboardWindowController(store: store)
        controller.sectionLoader.discoveryLoader = { await probe.load($0) }
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }

        controller.navigation.select(.discovery)
        try? await Task.sleep(nanoseconds: 100_000_000)
        let calls = await probe.callCount
        XCTAssertEqual(calls, 0)
        XCTAssertFalse(controller.isDiscoveryLoading)
        XCTAssertTrue(controller.isDiscoveryUnavailable)
        XCTAssertEqual(controller.discoveryLoadState, .unavailable)
        let view = try XCTUnwrap(controller.discoveryView)
        XCTAssertNil(view.archive)
        XCTAssertNotNil(view.missingStateView)

        controller.navigation.select(.overview)
        controller.navigation.select(.discovery)
        try? await Task.sleep(nanoseconds: 80_000_000)
        let callsAfterReentry = await probe.callCount
        XCTAssertEqual(callsAfterReentry, 0)
        XCTAssertTrue(controller.discoveryView === view)
    }

    @MainActor
    func testScreenshotCaptureCancelsInFlightDiscoveryLoad() async throws {
        _ = NSApplication.shared
        let dir = try DiscoveryTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        let probe = DiscoveryLoadProbe(archive: DiscoveryTestSupport.archive())
        let controller = DashboardWindowController(store: store)
        controller.sectionLoader.discoveryLoader = { await probe.load($0) }
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)

        controller.navigation.select(.discovery)
        await probe.waitForStart()
        XCTAssertEqual(controller.discoveryLoadState, .loading)
        XCTAssertTrue(controller.isDiscoveryLoading)
        XCTAssertNil(controller.discoveryView)

        controller.prepareForScreenshotCapture()
        XCTAssertFalse(controller.isDiscoveryLoading)
        XCTAssertEqual(controller.discoveryLoadState, .idle)
        XCTAssertEqual(controller.sectionLoader.discoveryWaiterCount, 0)
        await probe.releaseAll()

        controller.navigation.select(.overview)
        controller.navigation.select(.discovery)
        content.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(controller.discoveryView)
        XCTAssertEqual(view.archive?.tracks.map(\.id), ["a", "b", "c", "d"])
        XCTAssertNil(view.missingStateView)
        XCTAssertEqual(controller.discoveryLoadState, .loaded)
        let calls = await probe.callCount
        XCTAssertEqual(calls, 1)
    }
}
