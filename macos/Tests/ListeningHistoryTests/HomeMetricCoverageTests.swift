import AppKit
import XCTest
@testable import ListeningHistory

@MainActor
final class HomeMetricCoverageTests: XCTestCase {
    private func coverage(dailyStart: String = "2024-01-01") -> ListeningDatabaseCoverage {
        ListeningDatabaseCoverage(activityStartDate: "2024-01-01", activityEndDate: "2024-01-30", dailyTracksAvailable: true, dailyTracksStartDate: dailyStart, dailyTracksThroughDate: "2024-01-30")
    }
    private func request(end: String = "2024-01-30") -> HomeDatabaseRequest {
        HomeDatabaseRequest(sourcePath: "synthetic", startDate: "2024-01-01", endDate: end, priorStartDate: nil, priorEndDate: nil, priorLabel: nil, priorSuffix: nil, artist: nil)
    }
    private func summary(queryEnd: String = "2024-01-30", coverage: ListeningDatabaseCoverage, plays: Int64?, songs: Int?) -> ListeningSummary {
        let query = ListeningQuery(startDate: "2024-01-01", endDate: queryEnd)
        let activity = coverage.activityCoverage(for: query), daily = coverage.dailyTracksCoverage(for: query)
        let start = CivilDate(year: 2024, month: 1, day: 1).dayNumber, end = CivilDate.parseISO(queryEnd)!.dayNumber
        let days = (0..<(end - start + 1)).map { offset -> ListeningDayActivity in
            let iso = CivilDate.fromDayNumber(start + offset).isoString
            let covered = iso >= (coverage.dailyTracksStartDate ?? "") && iso <= (coverage.dailyTracksThroughDate ?? "")
            return ListeningDayActivity(date: iso, milliseconds: activity == .none ? nil : 1000, plays: daily == .none || !covered ? nil : 6)
        }
        return ListeningSummary(query: query, coverage: coverage, activityCoverage: activity, dailyTracksCoverage: daily, durationMilliseconds: 30_000, plays: plays, distinctArtists: 1, distinctSongs: songs, topSongs: [], topArtists: [], dailyActivity: days, heatmap: .empty(coverage: activity))
    }
    private func build(_ current: ListeningSummary, request: HomeDatabaseRequest? = nil) throws -> HomeMetricsData {
        let req = request ?? self.request(); let end = try XCTUnwrap(CivilDate.parseISO(req.endDate))
        let store = DashboardStore(rawRows: [DashboardRow(date: req.endDate, artist: "Synthetic", genre: "Pop", milliseconds: 60_000)], endDate: end)
        let state = HomeDatabaseState(request: req, current: current, prior: nil)
        return HomeMetricsBuilder.build(store: store, snapshot: store.snapshot, effectivePeriod: nil, scope: .all, statsArchive: nil, songsArchive: nil, database: state)
    }
    func testDatabaseRatioFailsClosedOnCoverageAndScopeMismatch() throws {
        let mismatch = try build(summary(coverage: coverage(dailyStart: "2024-01-22"), plays: 55, songs: 91))
        XCTAssertEqual(mismatch.totalPlays, "55"); XCTAssertEqual(mismatch.uniqueSongs, "91")
        XCTAssertEqual(mismatch.playsFootnote, "6.1 / day · partial")
        XCTAssertEqual(mismatch.songsFootnote, "Open songs")
        XCTAssertFalse(mismatch.songsFootnote.contains("plays / song"))
        let scoped = try build(summary(queryEnd: "2024-01-29", coverage: coverage(), plays: 55, songs: 11), request: request())
        XCTAssertEqual(scoped.totalPlays, "—")
        XCTAssertEqual(scoped.uniqueSongs, "—")
        XCTAssertEqual(scoped.songsFootnote, "Not covered")
    }
    func testDatabaseRatioUnavailableEvenWithMatchingDatesOrZeroDenominator() throws {
        let valid = try build(summary(coverage: coverage(), plays: 180, songs: 60))
        XCTAssertEqual(valid.totalPlays, "180"); XCTAssertEqual(valid.uniqueSongs, "60"); XCTAssertEqual(valid.songsFootnote, "Open songs")
        let zero = try build(summary(coverage: coverage(), plays: 180, songs: 0))
        XCTAssertEqual(zero.totalPlays, "180"); XCTAssertEqual(zero.uniqueSongs, "0"); XCTAssertEqual(zero.songsFootnote, "Open songs")
    }
    func testDatabaseSourcesRemainIndependent() throws {
        let dailyOnly = ListeningDatabaseCoverage(activityStartDate: nil, activityEndDate: nil,
            dailyTracksAvailable: true, dailyTracksStartDate: "2024-01-01", dailyTracksThroughDate: "2024-01-30")
        let daily = try build(summary(coverage: dailyOnly, plays: 180, songs: nil))
        XCTAssertEqual(daily.playsFootnote, "6.0 / day")
        XCTAssertEqual(daily.listeningTime, "—")
        XCTAssertEqual(daily.uniqueArtists, "—")
        XCTAssertFalse(daily.songsAvailable)
        let activityOnly = ListeningDatabaseCoverage(activityStartDate: "2024-01-01", activityEndDate: "2024-01-30",
            dailyTracksAvailable: false, dailyTracksStartDate: nil, dailyTracksThroughDate: nil)
        let activity = try build(summary(coverage: activityOnly, plays: nil, songs: 12))
        XCTAssertFalse(activity.playsAvailable)
        XCTAssertEqual(activity.uniqueSongs, "12")
        XCTAssertEqual(activity.songsFootnote, "Open songs")
        XCTAssertTrue(activity.listeningHelp.contains("across 30 days"))
    }

    func testOnlySongArchiveCountsCanProducePlaysPerSong() throws {
        let stats = StatisticsTestSupport.archive()
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2023-12-16", artist: "A", genre: nil, milliseconds: 60_000),
            DashboardRow(date: stats.through, artist: "B", genre: nil, milliseconds: 30_000)
        ], endDate: try XCTUnwrap(CivilDate.parseISO(stats.through)))
        store.setRange(.allTime)
        let songs = SongsArchive(schemaVersion: 1, through: stats.through, songs: [
            SongTestSupport.song("a", "A", months: [SongTestSupport.month("2024-03", plays: 3, ms: 1000)])
        ])
        func metrics(_ statistics: StatisticsArchive?) -> HomeMetricsData {
            HomeMetricsBuilder.build(store: store, snapshot: store.snapshot, effectivePeriod: nil, scope: .all,
                statsArchive: statistics, songsArchive: songs, songScopeIndex: HomeMetricsBuilder.buildSongScopeIndex(from: songs))
        }
        XCTAssertEqual(metrics(nil).songsFootnote, "3.0 plays / song")
        XCTAssertEqual(metrics(stats).totalPlays, "150")
        XCTAssertEqual(metrics(stats).songsFootnote, "Open songs")
        XCTAssertTrue(store.toggleArtist(named: "B"))
        XCTAssertFalse(metrics(stats).playsAvailable)
        XCTAssertFalse(metrics(nil).songsAvailable)
    }

    func testFilteredIndexComparisonUsesOnlyThePriorSelectedArtist() throws {
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2024-01-01", artist: "A", genre: nil, milliseconds: 60_000),
            DashboardRow(date: "2024-01-02", artist: "B", genre: nil, milliseconds: 900_000),
            DashboardRow(date: "2024-01-04", artist: "A", genre: nil, milliseconds: 120_000)
        ], endDate: try XCTUnwrap(CivilDate.parseISO("2024-01-04")))
        store.setCustomRange(days: 2)
        XCTAssertTrue(store.toggleArtist(named: "A"))
        let data = HomeMetricsBuilder.build(store: store, snapshot: store.snapshot, effectivePeriod: nil,
            scope: nil, statsArchive: nil, songsArchive: nil)
        XCTAssertEqual(data.listeningDelta?.text, "+100% vs prior 2d")
        XCTAssertFalse(data.playsAvailable)
        XCTAssertFalse(data.songsAvailable)
    }

    func testHomeKeepsSparseLeadingYearsInTheRequestedWindow() throws {
        _ = NSApplication.shared
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2014-01-01", artist: "A", genre: nil, milliseconds: 1),
            DashboardRow(date: "2024-12-31", artist: "B", genre: nil, milliseconds: 600_000)
        ], endDate: try XCTUnwrap(CivilDate.parseISO("2024-12-31")))
        let controller = DashboardWindowController(store: store)
        defer { controller.window?.close() }
        store.setRange(.allTime)
        controller.render(store.snapshot)
        let buckets = controller.homeChartsPair.activityChart.series.buckets
        XCTAssertEqual(buckets.first?.startDayNumber, store.allTimeStartDayNumber)
        XCTAssertEqual(buckets.last?.endDayNumber, store.endDayNumber)
    }

    func testHomeMetricsRowFitsFullTextAcrossLoadResizeAndHover() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 78), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let row = HomeMetricsRow(frame: NSRect(x: 0, y: 0, width: 820, height: 78))
        row.onOpenPlays = {}
        row.translatesAutoresizingMaskIntoConstraints = true
        window.contentView?.addSubview(row)
        defer { window.close() }
        let up = HomeMetricDelta(text: "+12%", direction: .up), down = HomeMetricDelta(text: "−4%", direction: .down)
        let loaded = HomeMetricsData(listeningTime: "1,234h 56m", listeningFootnote: "4h 17m / day · 31 active days", listeningDelta: down, listeningHelp: "help", totalPlays: "2,137", playsFootnote: "88 / day · partial", playsDelta: up, playsAvailable: true, playsHelp: "help", uniqueArtists: "1,024", artistsFootnote: "39 genres", artistsDelta: up, artistsHelp: "help", uniqueSongs: "9,876", songsFootnote: "Open songs · partial", songsDelta: down, songsAvailable: true, songsHelp: "help", activeArtistFilter: nil)
        let placeholder = HomeMetricsData(listeningTime: "—", listeningFootnote: "Open breakdown", listeningDelta: nil, listeningHelp: "help", totalPlays: "—", playsFootnote: "Not covered", playsDelta: nil, playsAvailable: false, playsHelp: "help", uniqueArtists: "—", artistsFootnote: "Not covered", artistsDelta: nil, artistsHelp: "help", uniqueSongs: "—", songsFootnote: "Open songs", songsDelta: nil, songsAvailable: false, songsHelp: "help", activeArtistFilter: nil)
        row.update(data: placeholder); row.layoutSubtreeIfNeeded()
        row.update(data: loaded); row.layoutSubtreeIfNeeded()
        window.setContentSize(NSSize(width: 1154, height: 78))
        row.frame = NSRect(x: 0, y: 0, width: 1154, height: 78)
        row.layoutSubtreeIfNeeded()
        let metrics = row.metricsForTesting
        XCTAssertEqual(metrics.count, 4)
        func frames(_ m: HomeMetricButton) -> [NSRect] {
            [m.titleFrameForTesting, m.valueFrameForTesting, m.comparisonFrameForTesting, m.footnoteFrameForTesting]
        }
        func assertFullFit() {
            for m in metrics {
                XCTAssertGreaterThanOrEqual(m.titleFrameForTesting.width, m.titleRequiredWidthForTesting - 0.01)
                XCTAssertGreaterThanOrEqual(m.valueFrameForTesting.width, m.valueRequiredWidthForTesting - 0.01)
                XCTAssertGreaterThanOrEqual(m.comparisonFrameForTesting.width, m.comparisonRequiredWidthForTesting - 0.01)
                XCTAssertGreaterThanOrEqual(m.footnoteFrameForTesting.width, m.footnoteRequiredWidthForTesting - 0.01)
                XCTAssertLessThanOrEqual(m.footnoteFrameForTesting.maxX, m.contentFrameForTesting.maxX)
                XCTAssertLessThanOrEqual(m.valueFrameForTesting.maxX, m.contentFrameForTesting.maxX)
                XCTAssertLessThanOrEqual(m.comparisonFrameForTesting.maxX, m.contentFrameForTesting.maxX)
                XCTAssertGreaterThanOrEqual(m.footnoteFrameForTesting.minY, 0)
                XCTAssertLessThanOrEqual(m.footnoteFrameForTesting.maxY, m.bounds.maxY)
            }
            for (a, b) in zip(metrics, metrics.dropFirst()) {
                XCTAssertEqual(a.titleBaselineForTesting, b.titleBaselineForTesting, accuracy: 0.01)
                XCTAssertEqual(a.valueBaselineForTesting, b.valueBaselineForTesting, accuracy: 0.01)
                XCTAssertEqual(a.footnoteBaselineForTesting, b.footnoteBaselineForTesting, accuracy: 0.01)
            }
        }
        assertFullFit()
        let beforeHover = metrics.map(frames)
        let plays = metrics[1]
        plays.environmentOverride = HomeInteractionEnvironment(reduceMotion: true, reduceTransparency: false, increaseContrast: false)
        let center = NSPoint(x: plays.bounds.midX, y: plays.bounds.midY)
        let hoverEvent = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: plays.convert(center, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        plays.mouseEntered(with: hoverEvent)
        row.layoutSubtreeIfNeeded()
        XCTAssertEqual(plays.backingOpacityForTesting, 1)
        XCTAssertGreaterThanOrEqual(plays.contentFrameForTesting.minX - plays.backingFrameForTesting.minX, 14)
        XCTAssertGreaterThanOrEqual(plays.backingFrameForTesting.maxX - plays.chevronFrameForTesting.maxX, 14)
        XCTAssertGreaterThanOrEqual(plays.contentFrameForTesting.minY - plays.backingFrameForTesting.minY, 9)
        XCTAssertGreaterThanOrEqual(plays.backingFrameForTesting.maxY - plays.contentFrameForTesting.maxY, 9)
        assertFullFit()
        XCTAssertEqual(metrics.map(frames), beforeHover)
        plays.mouseExited(with: hoverEvent)
        row.layoutSubtreeIfNeeded()
        XCTAssertEqual(plays.backingOpacityForTesting, 0)
        assertFullFit()
        XCTAssertEqual(metrics.map(frames), beforeHover)
        let long = HomeMetricsData(listeningTime: "1,234h", listeningFootnote: "41h / day", listeningDelta: up, listeningHelp: "help", totalPlays: "1,234,567,890", playsFootnote: "41,152 / day", playsDelta: up, playsAvailable: true, playsHelp: "help", uniqueArtists: "12,345", artistsFootnote: "1,234 genres", artistsDelta: nil, artistsHelp: "help", uniqueSongs: "98,765,432", songsFootnote: "Open songs · partial", songsDelta: down, songsAvailable: true, songsHelp: "help", activeArtistFilter: nil)
        row.update(data: long); row.layoutSubtreeIfNeeded()
        let longPlays = metrics[1]
        XCTAssertLessThan(longPlays.valueFrameForTesting.width, longPlays.valueRequiredWidthForTesting)
        XCTAssertLessThanOrEqual(longPlays.valueFrameForTesting.maxX, longPlays.contentFrameForTesting.maxX)
        XCTAssertTrue(longPlays.accessibilityLabel()?.contains("1,234,567,890") == true)
    }
}
