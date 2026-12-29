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
        XCTAssertTrue(activity.listeningHelp.contains("across 30 observed days"))
    }

    func testOnlySongArchiveCountsCanProducePlaysPerSong() throws {
        let stats = StatisticsTestSupport.archive()
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2023-12-16", artist: "A", genre: nil, milliseconds: 60_000),
            DashboardRow(date: stats.through, artist: "B", genre: nil, milliseconds: 30_000)
        ], endDate: try XCTUnwrap(CivilDate.parseISO(stats.through)))
        store.setRange(.allTime)
        let songs = SongsArchive(schemaVersion: 2, through: stats.through, songs: [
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

}
