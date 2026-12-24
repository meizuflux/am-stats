import AppKit
import XCTest
@testable import ListeningHistory

/// Regression coverage for the performance-focused caches, indexes, and
/// view-reuse paths. Synthetic fixtures only; no private listening data.
final class PerformanceCacheRegressionTests: XCTestCase {
    func testStoreCachedSnapshotsMatchFreshStoresAcrossNavigation() throws {
        let path = InsightTestSupport.dashboardFixtureURL.path
        let cached = DashboardStore.load(path: path)
        let fresh = DashboardStore.load(path: path)

        for range in [TimeRange.days7, .days90, .allTime, .days30, .days7, .days30] {
            cached.setRange(range)
            fresh.setRange(range)
            XCTAssertEqual(cached.snapshot.range, fresh.snapshot.range)
            XCTAssertEqual(cached.snapshot.totalMilliseconds, fresh.snapshot.totalMilliseconds)
            XCTAssertEqual(cached.snapshot.windowTotalMilliseconds, fresh.snapshot.windowTotalMilliseconds)
            XCTAssertEqual(cached.snapshot.chartBuckets, fresh.snapshot.chartBuckets)
            XCTAssertEqual(cached.snapshot.visibleArtists, fresh.snapshot.visibleArtists)
            XCTAssertEqual(cached.snapshot.genreBreakdown, fresh.snapshot.genreBreakdown)
        }

        cached.setRange(.days30)
        fresh.setRange(.days30)
        let artist = try XCTUnwrap(cached.snapshot.visibleArtists.first?.index)
        XCTAssertTrue(cached.toggleArtist(index: artist))
        XCTAssertTrue(fresh.toggleArtist(index: artist))
        XCTAssertEqual(cached.snapshot.totalMilliseconds, fresh.snapshot.totalMilliseconds)
        XCTAssertEqual(cached.snapshot.rankedArtists, fresh.snapshot.rankedArtists)
        XCTAssertTrue(cached.toggleArtist(index: artist))
        XCTAssertTrue(fresh.toggleArtist(index: artist))
        XCTAssertEqual(cached.snapshot.totalMilliseconds, fresh.snapshot.totalMilliseconds)

        // Year-period snapshots are cached by period bounds, not just range.
        let years = ListeningPeriod.years(in: cached)
        XCTAssertGreaterThan(years.count, 1)
        for year in years {
            cached.selectPeriod(year)
            fresh.selectPeriod(year)
            XCTAssertEqual(cached.snapshot.endDayNumber, fresh.snapshot.endDayNumber)
            XCTAssertEqual(cached.snapshot.totalMilliseconds, fresh.snapshot.totalMilliseconds)
            XCTAssertEqual(cached.snapshot.dailySeries.count, fresh.snapshot.dailySeries.count)
        }
        // Re-selecting the same period is a no-op and keeps the cached snapshot valid.
        cached.selectPeriod(years[years.count - 1])
        XCTAssertEqual(cached.snapshot.totalMilliseconds, fresh.snapshot.totalMilliseconds)
    }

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
    func testCachedDiscoveryViewReusesInstanceAndPreservesState() throws {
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
}
