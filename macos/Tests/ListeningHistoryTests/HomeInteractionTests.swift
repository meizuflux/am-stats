import AppKit
import XCTest
@testable import ListeningHistory

@MainActor
final class HomeInteractionTests: XCTestCase {
    private func host(_ view: NSView, size: NSSize, frame: NSRect? = nil) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let container = FlippedView(frame: NSRect(origin: .zero, size: size))
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = frame ?? NSRect(origin: .zero, size: size)
        container.addSubview(view)
        window.contentView = container
        window.orderFrontRegardless()
        container.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return window
    }

    func testOpeningRevealWaitsForDataAndPassesThroughClicks() throws {
        guard MetalChartEngine.shared?.importPipeline != nil, !Motion.systemReduceMotion else {
            throw XCTSkip("Animated reveal requires Metal and motion enabled")
        }
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2024-01-04", artist: "A", genre: nil, milliseconds: 120_000)
        ], endDate: try XCTUnwrap(CivilDate.parseISO("2024-01-04")))
        let charts = HomeChartsPairView(frame: .zero)
        let window = host(charts, size: NSSize(width: 960, height: HomeChartsPairView.chartHeight))
        defer { window.close() }
        charts.update(snapshot: store.snapshot, period: nil, selectedDayISO: nil, loading: true)
        charts.revealOnOpen()
        charts.layoutSubtreeIfNeeded()
        XCTAssertFalse(charts.subviews.contains { $0 is ImportFlowView })
        charts.applyDatabase(nil, loading: false)
        charts.layoutSubtreeIfNeeded()
        let overlay = try XCTUnwrap(charts.subviews.compactMap { $0 as? ImportFlowView }.first)
        XCTAssertNil(overlay.hitTest(CGPoint(x: 120, y: 100)))
        XCTAssertTrue(overlay.renderOffscreen(size: charts.bounds.size))
        charts.isHidden = true
        XCTAssertNil(overlay.superview)
    }

    func testBucketPlaysOnlySumWhenEveryDayIsCovered() {
        let snapshot = DashboardStore.load(path: InsightTestSupport.dashboardFixtureURL.path).snapshot
        let count = snapshot.dayCount
        let covered = (0..<count).map { _ in ListeningDayActivity(date: "2025-01-01", milliseconds: 60_000, plays: 2) }
        let full = HomeActivitySeriesBuilder.build(snapshot: snapshot, period: nil, trimLeadingSparse: false, dailyActivity: covered)
        XCTAssertEqual(full.granularity, .day)
        XCTAssertEqual(full.buckets.count, count)
        XCTAssertTrue(full.buckets.allSatisfy { $0.plays == 2 })
        var partial = covered
        partial[count / 2] = ListeningDayActivity(date: "2025-01-01", milliseconds: 60_000, plays: nil)
        let missingDay = snapshot.windowStartDayNumber + count / 2
        let gapped = HomeActivitySeriesBuilder.build(snapshot: snapshot, period: nil, trimLeadingSparse: false, dailyActivity: partial)
        XCTAssertTrue(gapped.buckets.contains { $0.startDayNumber <= missingDay && missingDay <= $0.endDayNumber && $0.plays == nil })
        XCTAssertTrue(gapped.buckets.contains { !($0.startDayNumber <= missingDay && missingDay <= $0.endDayNumber) && $0.plays == 2 })
    }

    func testOverviewHomeIsIsolatedWithoutOutboundNavigationOrLinks() async throws {
        _ = NSApplication.shared
        let suiteName = "HomeIsolationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = DashboardStore.load(path: InsightTestSupport.dashboardFixtureURL.path)
        let controller = DashboardWindowController(store: store, sessionStore: SessionStateStore(defaults: defaults))
        defer { controller.window?.close() }
        controller.setRange(.allTime)

        // Populate rankings with >5 songs so "See all" would appear if enabled.
        let songs = (1...6).map { i in
            SongRecord(id: "s\(i)", title: "Song \(i)", artist: "Artist \(i)", months: [
                SongMonth(month: "2024-03", plays: i * 2, skips: 0, milliseconds: 60_000)
            ])
        }
        controller.homeRankings.load(SongsArchive(schemaVersion: 1, through: "2024-03-15", songs: songs))
        try await Task.sleep(nanoseconds: 200_000_000)

        // Populate playlists so "Library" link would appear if enabled and a row exists.
        let summary = ListeningSummary(
            query: ListeningQuery(startDate: "2024-01-01", endDate: "2024-03-15"),
            coverage: ListeningDatabaseCoverage(activityStartDate: "2024-01-01", activityEndDate: "2024-03-15", dailyTracksAvailable: false, dailyTracksStartDate: nil, dailyTracksThroughDate: nil),
            activityCoverage: .full, dailyTracksCoverage: .none, durationMilliseconds: 600_000, plays: nil,
            distinctArtists: 1, distinctSongs: 1, topSongs: [], topArtists: [], dailyActivity: [],
            heatmap: ListeningHeatmap(values: Array(repeating: Array<Int64?>(repeating: 0, count: 24), count: 7), coverage: .full)
        )
        let req = HomeDatabaseRequest(sourcePath: "synthetic", startDate: "2024-01-01", endDate: "2024-03-15", priorStartDate: nil, priorEndDate: nil, priorLabel: nil, priorSuffix: nil, artist: nil)
        let dbState = HomeDatabaseState(request: req, current: summary, prior: nil, playlists: [HomePlaylist(title: "Mix One", listenedMs: 300_000)])
        controller.homePlaylistsView.apply(dbState, loading: false, covers: nil)
        let libraryInsights = LibraryInsights(
            schemaVersion: 1,
            throughDate: "2024-03-15",
            summary: .init(tracks: 1, albums: 1, artists: 1, playlists: 2, importedTracks: 0, favoritePlaylists: 0, favorites: 0, tracksInPlaylists: 1, tracksInNoPlaylist: 0, playlistOnlyTracks: 0, playlistItemReferences: 1, playlistsWithItems: 1),
            additions: .init(tracksByYear: [], tracksByMonth: [], albumsByYear: [], albumsByMonth: [], artistsByYear: [], playlistsByYear: [], playlistsByMonth: [], earliestTrackAdded: nil, latestTrackAdded: nil, earliestAlbumAdded: nil, latestAlbumAdded: nil),
            playlists: .init(total: 2, withItems: 1, totalItems: 1, averageItems: 1, byType: [], largest: [], recentlyAdded: [], topByPlayTime: nil),
            favorites: .init(total: 0, byType: [], byYear: [], byMonth: []),
            activity: .init(byYear: [], byMonth: [], firstDate: nil, lastDate: nil, transactionTypes: [], addedTracks: 0, removedTracks: 0, addedPlaylists: 0, removedPlaylists: 0),
            listening: .init(inLibraryMs: 0, notInLibraryMs: 0, inLibraryShare: 0, topArtists: [], libraryTracksPlayed: 0, libraryTracksUnplayed: 0),
            limitations: [],
            extended: nil
        )
        controller.homePlaylistsView.update(insights: libraryInsights, covers: nil, resolved: true)

        // 1. Metric cards are unwired and non-interactive while preserving labels.
        XCTAssertNil(controller.homeMetricsRow.onOpenPlays)
        XCTAssertNil(controller.homeMetricsRow.onOpenArtists)
        XCTAssertNil(controller.homeMetricsRow.onOpenSongs)
        let metricLabels = controller.homeMetricsRow.accessibilityLabelsForTesting
        XCTAssertEqual(metricLabels.count, 4)
        XCTAssertTrue(metricLabels.allSatisfy { !$0.isEmpty })

        // 2. Activity chart has no Calendar button or outbound handlers and inspection-only help.
        let chart = controller.homeChartsPair.activityChart
        XCTAssertNil(chart.onSelectBucket)
        XCTAssertNil(chart.onOpenCalendar)
        XCTAssertFalse((chart.accessibilityHelp() ?? "").localizedCaseInsensitiveContains("Calendar"))
        let chartButtons = InsightTestSupport.allViews(chart).compactMap { $0 as? NSButton }
        XCTAssertFalse(chartButtons.contains { !$0.isHidden && ($0.title == "Calendar" || $0.accessibilityLabel() == "Open Calendar") })

        // 3. Rankings open song and artist detail in the inspector while staying on Overview.
        XCTAssertNotNil(controller.homeRankings.onOpen)
        let columns = InsightTestSupport.allViews(controller.homeRankings).compactMap { $0 as? HomeRankingColumn }
        XCTAssertEqual(columns.count, 2)
        for column in columns {
            XCTAssertFalse(column.showsSeeAllForTesting)
            XCTAssertTrue(column.isInteractiveForTesting)
        }

        // 4. Playlists section has no "Library" link.
        XCTAssertNil(controller.homePlaylistsView.onSeeAll)
        XCTAssertEqual(controller.currentSection, .overview)

        // 5. Genre rows on Home do not navigate away.
        for genreRow in controller.genreRowViews {
            XCTAssertNil(genreRow.onSelectGenre)
        }

        // 6. Sidebar navigation still works for every destination.
        for section in [HistorySection.years, .songs, .artists, .albums, .library, .overview] {
            controller.navigation.select(section)
            XCTAssertEqual(controller.currentSection, section)
        }
    }
}
