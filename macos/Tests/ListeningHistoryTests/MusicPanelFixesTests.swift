import AppKit
import XCTest
@testable import ListeningHistory

private final class PriorityBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TaskPriority?
    func set(_ p: TaskPriority) { lock.lock(); value = p; lock.unlock() }
    func get() -> TaskPriority? { lock.lock(); defer { lock.unlock() }; return value }
}

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func increment() { lock.lock(); n += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return n }
}

private final class KeyBox: @unchecked Sendable {
    var value: AnyHashable? = "k1"
}

// MARK: Plays-by-month chart

final class SongMonthlyChartModelTests: XCTestCase {
    private func month(_ key: String, plays: Int) -> SongMonth {
        SongMonth(month: key, plays: plays, skips: 0, milliseconds: Int64(plays) * 1000)
    }

    func testSlotsIncludeEveryMonthBetweenFirstAndLastAcrossYearBoundary() {
        let slots = SongMonthlyChartModel.slots(for: [
            month("2023-11", plays: 3), month("2024-02", plays: 1), month("2024-03", plays: 0)
        ])
        XCTAssertEqual(slots.map(\.month), ["2023-11", "2023-12", "2024-01", "2024-02", "2024-03"])
        XCTAssertEqual(slots.map { $0.entry != nil }, [true, false, false, true, true])
    }

    func testGapMonthIsNotReportedAsZeroPlays() {
        let slots = SongMonthlyChartModel.slots(for: [month("2024-01", plays: 2), month("2024-03", plays: 1)])
        let gap = SongMonthlyChartModel.readout(for: slots[1], playsUnavailable: false)
        XCTAssertEqual(gap, "Feb 2024 · no recorded plays")
        XCTAssertFalse(gap.contains("0 plays"))
        XCTAssertEqual(
            SongMonthlyChartModel.readout(for: slots[1], playsUnavailable: true),
            "Feb 2024 · no recorded listening"
        )
        // A recorded month with 0 plays is a measured zero and keeps its own readout.
        let zero = SongMonthlyChartModel.slots(for: [month("2024-01", plays: 0), month("2024-02", plays: 1)])
        XCTAssertTrue(SongMonthlyChartModel.readout(for: zero[0], playsUnavailable: false).contains("0 plays"))
    }

    @MainActor
    func testFortyFiveMonthsStayHoverableAtPanelWidth() {
        var months: [SongMonth] = []
        for i in 0..<45 where i % 3 != 1 {
            let total = 2021 * 12 + 4 + i
            months.append(month(String(format: "%04d-%02d", total / 12, total % 12 + 1), plays: i + 1))
        }
        let chart = SongMonthlySparkChartView(frame: NSRect(x: 0, y: 0, width: 320, height: 96))
        chart.update(months: months, peakMonthKey: nil)
        XCTAssertEqual(chart.slots.count, 45)
        XCTAssertEqual(chart.barIndex(at: NSPoint(x: 2, y: 50)), 0)
        XCTAssertEqual(chart.barIndex(at: NSPoint(x: 318, y: 50)), 44)
        XCTAssertGreaterThan(320.0 / 45.0, 6)
    }
}

// MARK: Playlists

@MainActor
final class HomePlaylistRowsTests: XCTestCase {
    private func state(_ playlists: [HomePlaylist]?,
                       failedStages: Set<HomeDatabaseLoadStage> = []) -> HomeDatabaseState {
        let summary = ListeningSummary(
            query: ListeningQuery(startDate: "2024-01-01", endDate: "2024-03-15"),
            coverage: ListeningDatabaseCoverage(activityStartDate: "2024-01-01", activityEndDate: "2024-03-15", dailyTracksAvailable: true, dailyTracksStartDate: "2024-01-01", dailyTracksThroughDate: "2024-03-15"),
            activityCoverage: .full, dailyTracksCoverage: .full, durationMilliseconds: 600_000, plays: 9,
            distinctArtists: 1, distinctSongs: 1, topSongs: [], topArtists: [], dailyActivity: [],
            heatmap: ListeningHeatmap(values: Array(repeating: Array<Int64?>(repeating: 0, count: 24), count: 7), coverage: .full)
        )
        let request = HomeDatabaseRequest(sourcePath: "synthetic", startDate: "2024-01-01", endDate: "2024-03-15", priorStartDate: nil, priorEndDate: nil, priorLabel: nil, priorSuffix: nil, artist: nil)
        return HomeDatabaseState(request: request, current: summary, prior: nil, playlists: playlists,
                                 failedStages: failedStages)
    }

    func testSameTitledPlaylistsGetUniqueIDsAndOnlyDuplicatesShowDetail() {
        let view = HomePlaylistsView()
        view.apply(state([
            HomePlaylist(title: "Mix", listenedMs: 300_000, key: "id:1", trackCount: 12, createdISO: "2023-03-15"),
            HomePlaylist(title: "Mix", listenedMs: 200_000, key: "id:2", trackCount: 1, createdISO: nil),
            HomePlaylist(title: "Solo", listenedMs: 100_000, key: "id:3", trackCount: 5, createdISO: "2023-01-01")
        ]), loading: false, covers: nil)
        let ids = view.playlistRowIDsForTesting
        XCTAssertEqual(ids, ["id:1", "id:2", "id:3"])
        XCTAssertEqual(Set(ids).count, 3)
        let details = view.playlistDisambiguationsForTesting
        XCTAssertEqual(details[0], "12 songs · added Mar 15, 2023")
        XCTAssertEqual(details[1], "1 song")
        XCTAssertNil(details[2])
    }

    func testPressingARowOpensThatPlaylistNotTheLibrary() {
        let view = HomePlaylistsView()
        var opened: HomePlaylist?
        var seeAll = 0
        view.onSeeAll = { seeAll += 1 }
        view.onOpenPlaylist = { opened = $0 }
        view.apply(state([
            HomePlaylist(title: "Mix", listenedMs: 300_000, key: "id:1"),
            HomePlaylist(title: "Mix", listenedMs: 200_000, key: "id:2")
        ]), loading: false, covers: nil)
        view.pressRowForTesting(at: 1)
        XCTAssertEqual(opened?.key, "id:2")
        XCTAssertEqual(seeAll, 0)
    }

    func testFailedPlaylistsStageShowsUnavailableCopy() {
        let view = HomePlaylistsView()
        view.apply(state(nil, failedStages: [.playlists]), loading: false, covers: nil)
        XCTAssertEqual(view.subtitleForTesting, "Playlists unavailable")
        XCTAssertEqual(view.emptyTextForTesting, "Playlist activity could not be read.")

        // Loading still wins over the failure copy.
        view.apply(state(nil, failedStages: [.playlists]), loading: true, covers: nil)
        XCTAssertEqual(view.subtitleForTesting, "")
        XCTAssertEqual(view.emptyTextForTesting, "")

        // A nil-playlists state without a recorded failure keeps today's copy.
        view.apply(state(nil), loading: false, covers: nil)
        XCTAssertEqual(view.subtitleForTesting, "Playlist activity unavailable")
        XCTAssertEqual(view.emptyTextForTesting, "Reimport your export to include dated playlist activity.")
    }

    func testRowWithoutKeyFallsBackToLibrary() {
        let view = HomePlaylistsView()
        var opened = false
        var seeAll = 0
        view.onSeeAll = { seeAll += 1 }
        view.onOpenPlaylist = { _ in opened = true }
        view.apply(state([HomePlaylist(title: "Legacy", listenedMs: 1_000)]), loading: false, covers: nil)
        view.pressRowForTesting(at: 0)
        XCTAssertFalse(opened)
        XCTAssertEqual(seeAll, 1)
    }
}

// MARK: Index preload

@MainActor
final class MusicDetailPreloadTests: XCTestCase {
    private func makeStore() -> DashboardStore {
        MusicDetailTestSupport.store([MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 9_000)])
    }

    private func makeIndex() -> MusicDetailIndex {
        MusicDetailTestSupport.index(
            store: makeStore(),
            songs: MusicDetailTestSupport.songs([
                MusicDetailTestSupport.song("s1", "Track 1", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 3, ms: 300)])
            ]),
            days: MusicDetailTestSupport.days([])
        )
    }

    private func makeCoordinator(
        keyBox: KeyBox, calls: CallCounter, index: MusicDetailIndex
    ) -> (MusicDetailCoordinator, NSWindow) {
        _ = NSApplication.shared
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 600))
        host.isHidden = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        let coordinator = MusicDetailCoordinator(
            store: makeStore(), hostView: host,
            indexLoader: { _, _ in calls.increment(); return .loaded(index) }
        )
        coordinator.isSidebarMode = true
        coordinator.snapshotKey = { keyBox.value }
        return (coordinator, window)
    }

    func testPreloadMakesFirstOpenSynchronous() async {
        let calls = CallCounter()
        let (coordinator, window) = makeCoordinator(keyBox: KeyBox(), calls: calls, index: makeIndex())
        defer { window.close() }
        XCTAssertFalse(coordinator.hasCurrentIndex)
        coordinator.preloadIndex()
        await coordinator.waitForPreloadForTesting()
        XCTAssertTrue(coordinator.hasCurrentIndex)
        coordinator.open(.artist(id: nil, name: "Artist A"))
        // Fast path: committed in the same turn, no further load.
        XCTAssertTrue(coordinator.isVisible)
        XCTAssertEqual(coordinator.navigation.current, .artist(id: nil, name: "Artist A"))
        XCTAssertEqual(calls.count, 1)
    }

    func testChangedSnapshotKeyInvalidatesPreloadedIndex() async {
        let calls = CallCounter()
        let keyBox = KeyBox()
        let (coordinator, window) = makeCoordinator(keyBox: keyBox, calls: calls, index: makeIndex())
        defer { window.close() }
        coordinator.preloadIndex()
        await coordinator.waitForPreloadForTesting()
        XCTAssertTrue(coordinator.hasCurrentIndex)
        keyBox.value = "k2" // re-import or scope change
        XCTAssertFalse(coordinator.hasCurrentIndex)
        coordinator.open(.artist(id: nil, name: "Artist A"))
        XCTAssertNil(coordinator.navigation.current, "stale index must not be served synchronously")
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(calls.count, 2)
        XCTAssertTrue(coordinator.hasCurrentIndex)
        XCTAssertEqual(coordinator.navigation.current, .artist(id: nil, name: "Artist A"))
    }

    func testCacheBuildKeepsUtilityPriorityForPreloadAndEscalatesForClicks() async throws {
        let dir = MusicDetailTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let rows = [MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 4_000)]
        let snapshot = try MusicDetailTestSupport.writeSnapshot(
            directory: dir, rows: rows,
            songs: MusicDetailTestSupport.songs([
                MusicDetailTestSupport.song("s1", "T", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 1, ms: 100)])
            ]),
            days: MusicDetailTestSupport.days([])
        )
        let store = DashboardStore.load(path: snapshot.dashboardPath)

        let box = PriorityBox()
        let preloadCache = MusicDetailIndexCache()
        await preloadCache.setDecodeStartHookForTesting { box.set(Task.currentPriority) }
        let preloadDone = expectation(description: "preload build")
        // Wait through an expectation, not by awaiting the utility task directly:
        // a higher-priority waiter escalates the build by design.
        Task(priority: .utility) {
            _ = await preloadCache.load(store: store, beside: snapshot.dashboardPath)
            preloadDone.fulfill()
        }
        await fulfillment(of: [preloadDone], timeout: 5)
        XCTAssertEqual(box.get(), .utility)

        let clickBox = PriorityBox()
        let clickCache = MusicDetailIndexCache()
        await clickCache.setDecodeStartHookForTesting { clickBox.set(Task.currentPriority) }
        let clickDone = expectation(description: "click build")
        Task(priority: .userInitiated) {
            _ = await clickCache.load(store: store, beside: snapshot.dashboardPath)
            clickDone.fulfill()
        }
        await fulfillment(of: [clickDone], timeout: 5)
        XCTAssertEqual(clickBox.get(), .userInitiated)
    }
}

// MARK: Panel layout (Overview must not rearrange)

@MainActor
final class MusicInspectorLayoutTests: XCTestCase {
    func testRankingsStayTwoColumnsWhenPanelOpensAtDefaultWidth() {
        // 1140 window, 168 sidebar, 360 panel, 24 + 24 margins -> 564 pt.
        let main: CGFloat = 1140 - 168 - 360 - 48
        XCTAssertGreaterThanOrEqual(main, HomeLayout.rankingsStackThreshold)
        // Each column keeps at least ~230 pt for artwork, title and value.
        XCTAssertGreaterThanOrEqual((main - HomeLayout.rankingColumnGutter) / 2, 230)
    }

    func testSidebarCollapsesToDockPanelAtMinimumWidthAndRestoresOnClose() throws {
        _ = NSApplication.shared
        let dir = MusicDetailTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshot = try MusicDetailTestSupport.writeSnapshot(
            directory: dir,
            rows: [MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 4_000)],
            songs: MusicDetailTestSupport.songs([]),
            days: MusicDetailTestSupport.days([])
        )
        let store = DashboardStore.load(path: snapshot.dashboardPath)
        let controller = DashboardWindowController(store: store)
        controller.reduceMotionOverride = true
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        window.minSize = .zero
        window.contentMinSize = .zero
        window.setContentSize(NSSize(width: 860, height: 640))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(controller.navigation.isSidebarCollapsed)

        controller.musicDetailHost.isHidden = false
        controller.updateMusicInspectorLayout()
        XCTAssertTrue(controller.navigation.isSidebarCollapsed, "rail frees room so the panel can dock")
        XCTAssertTrue(controller.inspectorLayout.autoCollapsedSidebar)
        XCTAssertNotNil(controller.currentSessionState())
        XCTAssertEqual(controller.currentSessionState()?.sidebarCollapsed, false, "temporary collapse is not persisted")
        XCTAssertEqual(controller.mainAreaTrailingToInspector?.isActive, true)

        controller.musicDetailHost.isHidden = true
        controller.updateMusicInspectorLayout()
        XCTAssertFalse(controller.navigation.isSidebarCollapsed)
        XCTAssertFalse(controller.inspectorLayout.autoCollapsedSidebar)
        XCTAssertEqual(controller.mainAreaTrailingToDetail?.isActive, true)
    }

    func testManualSidebarToggleWhilePanelOpenIsNotFought() throws {
        _ = NSApplication.shared
        let dir = MusicDetailTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshot = try MusicDetailTestSupport.writeSnapshot(
            directory: dir,
            rows: [MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 4_000)],
            songs: MusicDetailTestSupport.songs([]),
            days: MusicDetailTestSupport.days([])
        )
        let controller = DashboardWindowController(store: DashboardStore.load(path: snapshot.dashboardPath))
        controller.reduceMotionOverride = true
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        window.minSize = .zero
        window.contentMinSize = .zero
        window.setContentSize(NSSize(width: 860, height: 640))
        window.contentView?.layoutSubtreeIfNeeded()

        controller.musicDetailHost.isHidden = false
        controller.updateMusicInspectorLayout()
        XCTAssertTrue(controller.navigation.isSidebarCollapsed)
        controller.navigation.setSidebarCollapsed(false, animated: false) // user expands it
        controller.updateMusicInspectorLayout() // e.g. a window resize
        XCTAssertFalse(controller.navigation.isSidebarCollapsed, "must not re-collapse against the user")
        XCTAssertFalse(controller.inspectorLayout.autoCollapsedSidebar)
        controller.musicDetailHost.isHidden = true
        controller.updateMusicInspectorLayout()
        XCTAssertFalse(controller.navigation.isSidebarCollapsed)
    }
}
