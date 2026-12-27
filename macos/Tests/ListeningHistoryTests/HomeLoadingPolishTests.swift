import AppKit
import XCTest
@testable import ListeningHistory

@MainActor
final class HomeLoadingPolishTests: XCTestCase {
    private func host(_ view: NSView, size: NSSize) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let container = FlippedView(frame: NSRect(origin: .zero, size: size))
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = NSRect(origin: .zero, size: size)
        container.addSubview(view)
        window.contentView = container
        window.orderFrontRegardless()
        container.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return window
    }

    private func visibleTexts(in root: NSView) -> [String] {
        InsightTestSupport.allViews(root)
            .compactMap { $0 as? NSTextField }
            .filter { !$0.isHidden }
            .map(\.stringValue)
    }

    // MARK: - Loading wells vs honest unavailable states

    func testHeatmapShowsLoadingWellOnlyWhileLoadingThenHonestFallback() throws {
        _ = NSApplication.shared
        let snapshot = DashboardStore.load(path: InsightTestSupport.dashboardFixtureURL.path).snapshot
        let view = HomeHeatmapView(frame: NSRect(x: 0, y: 0, width: 420, height: 215))
        let window = host(view, size: NSSize(width: 420, height: 215))
        defer { window.close() }
        view.loadingViewForTesting.setReduceMotionOverride(true)

        let era = ListeningPeriod(kind: .era, title: "Era 1", days: 1...10, note: "")
        view.update(snapshot: snapshot, period: era, archive: nil, database: nil, loading: true)
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.isLoadingForTesting)
        XCTAssertFalse(view.loadingViewForTesting.isHidden)
        XCTAssertTrue(view.loadingViewForTesting.isLoadingForTesting)
        XCTAssertEqual(view.loadingViewForTesting.accessibilityRole(), .progressIndicator)
        XCTAssertEqual(view.loadingViewForTesting.accessibilityLabel(), "Loading when you listen heatmap")
        XCTAssertTrue((view.accessibilityValue() as? String ?? "").contains("Loading"))
        XCTAssertFalse((view.accessibilityValue() as? String ?? "").contains("available for All Time"))
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        XCTAssertGreaterThan(bitmap.pixelsWide, 0)

        view.update(snapshot: snapshot, period: era, archive: nil, database: nil, loading: false)
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(view.isLoadingForTesting)
        XCTAssertTrue(view.loadingViewForTesting.isHidden)
        XCTAssertFalse(view.loadingViewForTesting.isLoadingForTesting)
        XCTAssertTrue((view.accessibilityValue() as? String ?? "")
            .contains("Weekday × hour is available for All Time, years, and months."))
    }

    func testObsidianLoadingWellRespectsReduceMotionAndOnlyAnimatesWhileLoading() throws {
        _ = NSApplication.shared
        let well = ObsidianLoadingWellView(pattern: .playlistRows(count: 3), accessibilityLabel: "Loading playlist activity")
        let window = host(well, size: NSSize(width: 360, height: 160))
        defer { window.close() }

        well.setReduceMotionOverride(true)
        well.setLoading(true)
        well.layoutSubtreeIfNeeded()
        XCTAssertTrue(well.isLoadingForTesting)
        XCTAssertFalse(well.baseHiddenForTesting)
        XCTAssertTrue(well.highlightHiddenForTesting)
        XCTAssertFalse(well.isShimmerAnimatingForTesting)
        XCTAssertEqual(well.accessibilityRole(), .progressIndicator)
        XCTAssertEqual(well.accessibilityLabel(), "Loading playlist activity")
        XCTAssertEqual(well.shapesForTesting.count, 15)

        well.windowVisibleOverrideForTesting = true
        well.setReduceMotionOverride(false)
        XCTAssertTrue(well.isShimmerAnimatingForTesting)
        XCTAssertFalse(well.highlightHiddenForTesting)
        XCTAssertNotNil(well.shimmerAnimationForTesting as? CABasicAnimation)

        well.windowVisibleOverrideForTesting = false
        well.setReduceMotionOverride(false)
        XCTAssertFalse(well.isShimmerAnimatingForTesting)
        XCTAssertTrue(well.highlightHiddenForTesting)

        well.setLoading(false)
        XCTAssertFalse(well.isLoadingForTesting)
        XCTAssertFalse(well.isShimmerAnimatingForTesting)
        XCTAssertTrue(well.baseHiddenForTesting)
        XCTAssertTrue(well.highlightHiddenForTesting)
    }

    func testRankingColumnShowsSkeletonForLoadingCopyThenPreservesUnavailableAndItems() throws {
        _ = NSApplication.shared
        let column = HomeRankingColumn(title: "Top songs")
        let window = host(column, size: NSSize(width: 320, height: 320))
        defer { window.close() }
        column.loadingViewForTesting.setReduceMotionOverride(true)

        // Core still supplies the legacy "Loading song plays…" copy when archive
        // hydration is pending; the UI replaces it with an obsidian skeleton.
        column.update(items: [], limit: 5, covers: nil, emptyMessage: "Loading song plays…")
        column.layoutSubtreeIfNeeded()
        XCTAssertTrue(column.isLoadingForTesting)
        XCTAssertFalse(column.loadingViewForTesting.isHidden)
        XCTAssertTrue(column.loadingViewForTesting.isLoadingForTesting)
        XCTAssertEqual(column.loadingViewForTesting.accessibilityLabel(), "Loading top songs")
        XCTAssertFalse(visibleTexts(in: column).contains("Loading song plays…"))

        // Explicit loading wins over unavailable copy only while loading is true.
        column.update(
            items: [],
            limit: 5,
            covers: nil,
            emptyMessage: "Song plays aren’t included in this snapshot.",
            loading: true
        )
        XCTAssertTrue(column.isLoadingForTesting)
        XCTAssertFalse(visibleTexts(in: column).contains("Song plays aren’t included in this snapshot."))

        column.update(
            items: [],
            limit: 5,
            covers: nil,
            emptyMessage: "Song plays aren’t included in this snapshot.",
            loading: false
        )
        column.layoutSubtreeIfNeeded()
        XCTAssertFalse(column.isLoadingForTesting)
        XCTAssertTrue(column.loadingViewForTesting.isHidden)
        XCTAssertFalse(column.loadingViewForTesting.isLoadingForTesting)
        XCTAssertTrue(visibleTexts(in: column).contains("Song plays aren’t included in this snapshot."))

        let item = HomeRankItem(
            rank: 1,
            title: "Synthetic Song",
            subtitle: "Synthetic Artist",
            value: "3 plays",
            route: .song(id: "synthetic-1", title: "Synthetic Song", artist: "Synthetic Artist"),
            song: nil,
            shareRatio: 1
        )
        column.update(items: [item], limit: 5, covers: nil)
        column.layoutSubtreeIfNeeded()
        XCTAssertFalse(column.isLoadingForTesting)
        XCTAssertTrue(column.loadingViewForTesting.isHidden)
        XCTAssertEqual(column.arrangedSubviews.compactMap { $0 as? NSButton }.count, 1)
    }

    func testPlaylistsShowLoadingWellInsteadOfCopyAndPreserveUnavailableStates() throws {
        _ = NSApplication.shared
        let view = HomePlaylistsView(frame: .zero)
        let window = host(view, size: NSSize(width: 320, height: 320))
        defer { window.close() }
        view.loadingViewForTesting.setReduceMotionOverride(true)

        XCTAssertTrue(view.isLoadingForTesting, "Initial state before data arrives is genuinely loading")
        XCTAssertEqual(view.subtitleTextForTesting, "")
        XCTAssertFalse(visibleTexts(in: view).contains { $0.contains("Loading playlist activity") })

        view.apply(nil, loading: true, covers: nil)
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.isLoadingForTesting)
        XCTAssertFalse(view.loadingViewForTesting.isHidden)
        XCTAssertEqual(view.loadingViewForTesting.accessibilityLabel(), "Loading playlist activity")
        XCTAssertEqual(view.loadingViewForTesting.accessibilityRole(), .progressIndicator)
        XCTAssertFalse(visibleTexts(in: view).contains { $0.contains("Loading playlist activity") })

        view.apply(nil, loading: false, covers: nil)
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(view.isLoadingForTesting)
        XCTAssertTrue(view.loadingViewForTesting.isHidden)
        XCTAssertEqual(view.subtitleTextForTesting, "Playlist activity unavailable")
        XCTAssertEqual(view.emptyTextForTesting, "No playlist data available for this selection.")

        let summary = ListeningSummary(
            query: ListeningQuery(startDate: "2024-01-01", endDate: "2024-03-15"),
            coverage: ListeningDatabaseCoverage(
                activityStartDate: "2024-01-01",
                activityEndDate: "2024-03-15",
                dailyTracksAvailable: false,
                dailyTracksStartDate: nil,
                dailyTracksThroughDate: nil
            ),
            activityCoverage: .full,
            dailyTracksCoverage: .none,
            durationMilliseconds: 3_600_000,
            plays: nil,
            distinctArtists: nil,
            distinctSongs: nil,
            topSongs: [],
            topArtists: [],
            dailyActivity: [],
            heatmap: ListeningHeatmap.empty(coverage: .full)
        )
        let request = HomeDatabaseRequest(
            sourcePath: "synthetic",
            startDate: "2024-01-01",
            endDate: "2024-03-15",
            priorStartDate: nil,
            priorEndDate: nil,
            priorLabel: nil,
            priorSuffix: nil,
            artist: nil
        )
        view.apply(HomeDatabaseState(request: request, current: summary, prior: nil), loading: false, covers: nil)
        XCTAssertFalse(view.isLoadingForTesting)
        XCTAssertTrue(view.loadingViewForTesting.isHidden)
        XCTAssertEqual(view.emptyTextForTesting, "Reimport your export to include dated playlist activity.")

        let withPlaylists = HomeDatabaseState(
            request: request,
            current: summary,
            prior: nil,
            playlists: [HomePlaylist(title: "Synthetic Playlist", listenedMs: 600_000)]
        )
        view.apply(withPlaylists, loading: true, covers: nil)
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(view.isLoadingForTesting, "Delivered playlists replace the skeleton even if refresh is pending")
        XCTAssertTrue(view.loadingViewForTesting.isHidden)
        XCTAssertEqual(view.subtitleTextForTesting, "Playlist listening time")
        XCTAssertTrue(visibleTexts(in: view).contains("Synthetic Playlist"))
    }

    func testActivityChartShowsLoadingWellForEmptySeriesUntilLoadingFinishes() throws {
        _ = NSApplication.shared
        let view = HomeActivityChartView(frame: NSRect(x: 0, y: 0, width: 520, height: 215))
        let window = host(view, size: NSSize(width: 520, height: 215))
        defer { window.close() }
        view.loadingViewForTesting.setReduceMotionOverride(true)

        view.update(series: .empty, selectedArtist: nil, loading: true)
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.isLoadingForTesting)
        XCTAssertFalse(view.loadingViewForTesting.isHidden)
        XCTAssertEqual(view.loadingViewForTesting.accessibilityLabel(), "Loading listening activity")
        XCTAssertTrue((view.accessibilityValue() as? String ?? "").contains("Loading"))
        XCTAssertEqual(view.loadingViewForTesting.frame.size.width, view.plotRectForTesting().width, accuracy: 1)

        view.update(series: .empty, selectedArtist: nil, loading: false)
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(view.isLoadingForTesting)
        XCTAssertTrue(view.loadingViewForTesting.isHidden)
        XCTAssertFalse((view.accessibilityValue() as? String ?? "").contains("Loading"))
    }

    // MARK: - Ready → Home expand-morph

    func testImportReadyExitMorphHonorsReduceMotionAndInvokesCallbackOnce() async throws {
        _ = NSApplication.shared

        let reducedView = ImportView(frame: NSRect(x: 0, y: 0, width: 980, height: 720))
        reducedView.configure(steps: [], inputPath: "/synthetic/export", dataDir: "/synthetic/data")
        reducedView.apply(.succeeded(dataDir: "/synthetic/data"))
        let reducedWindow = host(reducedView, size: NSSize(width: 980, height: 720))
        defer { reducedWindow.close() }
        reducedView.reduceMotionOverride = true
        var reducedCalls = 0
        reducedView.onOpenDashboard = { reducedCalls += 1 }
        reducedView.openDashboardButton.performClick(nil)
        XCTAssertEqual(reducedCalls, 1, "Reduce Motion opens Home immediately without morph animation")
        XCTAssertFalse(reducedView.isOpeningDashboardForTesting)
        XCTAssertNil(reducedView.readyExitAnimationForTesting)

        let animatedView = ImportView(frame: NSRect(x: 0, y: 0, width: 980, height: 720))
        animatedView.configure(steps: [], inputPath: "/synthetic/export", dataDir: "/synthetic/data")
        animatedView.apply(.succeeded(dataDir: "/synthetic/data"))
        let animatedWindow = host(animatedView, size: NSSize(width: 980, height: 720))
        defer { animatedWindow.close() }
        animatedView.reduceMotionOverride = false
        let opened = expectation(description: "Ready exit morph calls onOpenDashboard")
        var animatedCalls = 0
        animatedView.onOpenDashboard = {
            animatedCalls += 1
            opened.fulfill()
        }
        animatedView.openDashboardButton.performClick(nil)
        XCTAssertTrue(animatedView.isOpeningDashboardForTesting)
        XCTAssertNotNil(animatedView.readyExitAnimationForTesting)
        XCTAssertEqual(animatedCalls, 0, "Ready morph defers dashboard opening until the exit completes")
        XCTAssertNotNil((animatedView.readyExitAnimationForTesting as? CAAnimationGroup)?.animations?.first)
        animatedView.openDashboardButton.performClick(nil)
        await fulfillment(of: [opened], timeout: 1.5)
        XCTAssertEqual(animatedCalls, 1)
        XCTAssertTrue(animatedView.isOpeningDashboardForTesting)
    }

    func testDashboardWindowImportExpandMorphRespectsReduceMotionAndSettlesFinalFrame() async throws {
        _ = NSApplication.shared

        let plain = DashboardWindowController.importMorphStartFrame(
            from: NSRect(x: 100, y: 100, width: 1000, height: 800)
        )
        XCTAssertEqual(plain.midX, 600, accuracy: 0.01)
        XCTAssertEqual(plain.midY, 500, accuracy: 0.01)
        XCTAssertLessThan(plain.width, 1000)
        XCTAssertLessThan(plain.height, 800)

        let suiteName = "HomeLoadingPolishTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let sessionStore = SessionStateStore(defaults: defaults)

        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        store.setRange(.allTime)

        let reduced = DashboardWindowController(store: store, sessionStore: sessionStore, afterImport: true)
        reduced.reduceMotionOverride = true
        let reducedWindow = try XCTUnwrap(reduced.window)
        let reducedFinal = reducedWindow.frame
        reduced.showWindow(nil)
        XCTAssertEqual(reducedWindow.alphaValue, 1, accuracy: 0.001)
        XCTAssertEqual(reducedWindow.frame, reducedFinal)
        XCTAssertFalse(reduced.isImportMorphAnimating)
        XCTAssertNil(reduced.importMorphAnimationForTesting)
        reduced.close()

        let animated = DashboardWindowController(store: store, sessionStore: sessionStore, afterImport: true)
        animated.reduceMotionOverride = false
        let animatedWindow = try XCTUnwrap(animated.window)
        let animatedFinal = animatedWindow.frame
        animated.showWindow(nil)
        XCTAssertTrue(animated.isImportMorphAnimating)
        XCTAssertNotNil(animated.importMorphAnimationForTesting)
        let settled = await InsightTestSupport.waitUntil(timeoutNanoseconds: 2_000_000_000) {
            !animated.isImportMorphAnimating
        }
        XCTAssertTrue(settled, "Expand-morph completion must settle without blocking the main thread")
        XCTAssertEqual(animatedWindow.alphaValue, 1, accuracy: 0.001)
        XCTAssertEqual(animatedWindow.frame, animatedFinal)
        XCTAssertNil(animated.importMorphAnimationForTesting)
        animated.close()
    }

    func testHomeRankingsDatabaseLoadingShowsSkeletonsEvenForUnscopedWindows() throws {
        _ = NSApplication.shared
        let snapshot = DashboardStore.load(path: InsightTestSupport.dashboardFixtureURL.path).snapshot
        let rankings = HomeRankings(frame: .zero)
        let window = host(rankings, size: NSSize(width: 720, height: 360))
        defer { window.close() }
        let columns = InsightTestSupport.allViews(rankings).compactMap { $0 as? HomeRankingColumn }
        XCTAssertEqual(columns.count, 2)
        columns.forEach { $0.loadingViewForTesting.setReduceMotionOverride(true) }

        let songs = try XCTUnwrap(columns.first)
        let artists = try XCTUnwrap(columns.last)
        rankings.configure(scope: nil, snapshot: snapshot, catalog: nil, covers: nil, alwaysShow: true)
        rankings.setDatabaseLoading(true)
        rankings.layoutSubtreeIfNeeded()
        XCTAssertTrue(songs.isLoadingForTesting)
        XCTAssertFalse(visibleTexts(in: rankings).contains { $0.contains("available for All Time") })

        rankings.setDatabaseLoading(false)
        rankings.layoutSubtreeIfNeeded()
        XCTAssertFalse(songs.isLoadingForTesting)
        XCTAssertFalse(artists.isLoadingForTesting)
        XCTAssertTrue(visibleTexts(in: rankings).contains { $0.contains("available for All Time") })
    }
}
