import DuckDB
import Darwin
import Foundation
import XCTest
@testable import ListeningHistory

/// Synthetic fixtures only: dates and artists are invented.
final class SubscriptionScopeTests: XCTestCase {
    private var savedSetting: Any?
    private var lockFD: Int32 = -1

    override func setUp() {
        super.setUp()
        // SwiftPM runs test cases in parallel processes that share the standard
        // defaults domain; serialize this class's preference mutations.
        let path = NSTemporaryDirectory() + "amstats-subscription-scope-tests.lock"
        let fd = open(path, O_CREAT | O_RDWR, 0o600)
        if fd >= 0, flock(fd, LOCK_EX) == 0 { lockFD = fd } else if fd >= 0 { close(fd) }
        savedSetting = UserDefaults.standard.object(forKey: SubscriptionScope.settingKey)
        UserDefaults.standard.removeObject(forKey: SubscriptionScope.settingKey)
    }

    override func tearDown() {
        if let savedSetting {
            UserDefaults.standard.set(savedSetting, forKey: SubscriptionScope.settingKey)
        } else {
            UserDefaults.standard.removeObject(forKey: SubscriptionScope.settingKey)
        }
        ListeningDatabase.invalidateReadOnlyCache()
        if lockFD >= 0 {
            flock(lockFD, LOCK_UN)
            close(lockFD)
            lockFD = -1
        }
        super.tearDown()
    }

    private func makeDatabase(withSubscription: Bool = true) throws -> URL {
        let url = DuckDBTestFixture.temporaryDatabaseURL(prefix: "sub-scope")
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try DuckDBTestFixture.writeV2Database(
            to: url,
            activityRows: [
                V2ActivityRow(date: "2020-05-01", artist: "Early Artist", title: "Early", milliseconds: 3_600_000, trackID: 1),
                V2ActivityRow(date: "2024-01-10", hour: 9, artist: "Late Artist", title: "Late", milliseconds: 1_000, trackID: 2),
                V2ActivityRow(date: "2024-01-12", hour: 9, artist: "Late Artist", title: "Late", milliseconds: 2_000, trackID: 2)
            ],
            countRows: [
                V2DailyCountRow(sourceDay: "2020-05-01", localDay: nil, artist: "Early Artist", title: "Early", plays: 5, skips: 0, trackID: 1),
                V2DailyCountRow(sourceDay: "2024-01-10", localDay: nil, artist: "Late Artist", title: "Late", plays: 2, skips: 0, trackID: 2)
            ]
        )
        if withSubscription {
            try DuckDBTestFixture.executeSQL("""
                CREATE TABLE export_subscription_states (
                    product_type VARCHAR, subscription_state VARCHAR,
                    subscription_state_start_time TIMESTAMP);
                INSERT INTO export_subscription_states VALUES
                    ('AppStore', 'FULL_PAID', TIMESTAMP '2019-01-01 00:00:00'),
                    ('AppleMusic', 'EXPIRED', TIMESTAMP '2019-06-01 00:00:00'),
                    ('AppleMusic', 'INTRO_PRICE', TIMESTAMP '2024-01-10 02:00:00'),
                    ('AppleMusic', 'EXPIRED', TIMESTAMP '2024-02-01 00:00:00');
                """, on: url)
        }
        ListeningDatabase.invalidateReadOnlyCache()
        return url
    }

    func testStoreStartsAtFirstSubscriptionDayAndReportsHiddenListening() throws {
        let url = try makeDatabase()
        let store = DashboardStore.load(path: url.path)
        XCTAssertNil(store.loadError)
        XCTAssertTrue(store.isSubscriptionScoped)
        XCTAssertEqual(CivilDate.fromDayNumber(store.allTimeStartDayNumber).isoString, "2024-01-10")
        XCTAssertEqual(store.computeTotalMilliseconds(for: .allTime), 3_000)
        let info = try XCTUnwrap(store.subscriptionScope)
        XCTAssertEqual(info.firstDay, "2024-01-10")
        XCTAssertEqual(info.hiddenMilliseconds, 3_600_000)
        XCTAssertEqual(info.hiddenEventCount, 1)
        XCTAssertEqual(info.hiddenDayCount, 1)
    }

    func testDisablingTheSettingShowsFullHistoryButKeepsScopeInfo() throws {
        UserDefaults.standard.set(false, forKey: SubscriptionScope.settingKey)
        let url = try makeDatabase()
        let store = DashboardStore.load(path: url.path)
        XCTAssertFalse(store.isSubscriptionScoped)
        XCTAssertEqual(CivilDate.fromDayNumber(store.allTimeStartDayNumber).isoString, "2020-05-01")
        XCTAssertEqual(store.computeTotalMilliseconds(for: .allTime), 3_603_000)
        XCTAssertEqual(store.subscriptionScope?.firstDay, "2024-01-10")
    }

    func testMissingSubscriptionTableLeavesHistoryUnscoped() throws {
        let url = try makeDatabase(withSubscription: false)
        let store = DashboardStore.load(path: url.path)
        XCTAssertNil(store.subscriptionScope)
        XCTAssertFalse(store.isSubscriptionScoped)
        XCTAssertEqual(store.computeTotalMilliseconds(for: .allTime), 3_603_000)
    }

    func testDistinctArtistsCountFollowsScope() throws {
        let url = try makeDatabase()
        let scoped = try ListeningDatabase.distinctArtistsCount(
            at: url, startDate: "2024-01-10", endDate: "2024-01-12")
        XCTAssertEqual(scoped, 1)
        let full = try ListeningDatabase.distinctArtistsCount(
            at: url, startDate: "2020-05-01", endDate: "2024-01-12")
        XCTAssertEqual(full, 2)
    }

    func testSongsAndDayDetailReadersStartAtScope() throws {
        let url = try makeDatabase()
        let archive = try XCTUnwrap(try SongsDatabaseReader.read(url))
        let withListening = archive.songs.filter { $0.totalMilliseconds > 0 || $0.totalPlays > 0 }
        XCTAssertFalse(archive.songs.contains { $0.title == "Early" })
        XCTAssertEqual(withListening.map(\.title), ["Late"])
        XCTAssertEqual(withListening.first?.totalMilliseconds, 3_000)
        let days = try XCTUnwrap(try DayDetailDatabaseReader.readAll(at: url))
        XCTAssertEqual(days.days.keys.sorted(), ["2024-01-10", "2024-01-12"])
        let earlyDay = try XCTUnwrap(try DayDetailDatabaseReader.readDay(at: url, isoDay: "2020-05-01"))
        XCTAssertTrue(earlyDay.rows.isEmpty, "a day before the subscription scope is hidden")
        let lateDay = try XCTUnwrap(try DayDetailDatabaseReader.readDay(at: url, isoDay: "2024-01-10"))
        XCTAssertEqual(lateDay.rows.count, 1)
    }

    @MainActor func testSettingsCopyNamesDateAndHiddenAmountOrExplainsUnavailable() {
        let info = SubscriptionScopeInfo(
            subscriptionStartUTC: "2024-01-10 02:00:00", firstDay: "2024-01-10",
            unscopedStartDay: "2020-05-01", hiddenMilliseconds: 3_600_000,
            hiddenEventCount: 1, hiddenDayCount: 1)
        let on = GeneralSettingsSection.subscriptionDetail(scope: info, enabled: true)
        XCTAssertTrue(on.contains("2024-01-10") && on.contains("1h") && on.contains("not deleted"))
        XCTAssertTrue(GeneralSettingsSection.isToggleAvailable(info))
        XCTAssertFalse(GeneralSettingsSection.isToggleAvailable(nil))
        XCTAssertTrue(GeneralSettingsSection.subscriptionDetail(scope: nil, enabled: true).contains("Unavailable"))
    }
}

final class HomeFixesTests: XCTestCase {
    func testRapMergesIntoHipHopRap() {
        XCTAssertEqual(HomeMetricsBuilder.canonicalGenreName("Rap"), "Hip-Hop/Rap")
        XCTAssertEqual(HomeMetricsBuilder.canonicalGenreName(" rap "), "Hip-Hop/Rap")
        XCTAssertEqual(HomeMetricsBuilder.canonicalGenreName("Rock"), "Rock")
    }

    func testDurationsUseThousandsSeparator() {
        XCTAssertEqual(FormatSupport.formatDuration(minutes: 1_707 * 60 + 26), "1,707h 26m")
        XCTAssertEqual(FormatSupport.formatDuration(minutes: 2_000 * 60), "2,000h")
        XCTAssertEqual(FormatSupport.formatDuration(minutes: 59), "59m")
    }

    func testPlaysSparseOnlyBelowHalfOfWindow() {
        XCTAssertTrue(ListeningDatabase.playsCoverageIsSparse(coveredDays: 2, windowDays: 7))
        XCTAssertFalse(ListeningDatabase.playsCoverageIsSparse(coveredDays: 4, windowDays: 7))
        XCTAssertFalse(ListeningDatabase.playsCoverageIsSparse(coveredDays: 0, windowDays: 7))
    }

    func testPlayCoverageUsesExportBoundsNotDaysWithPlays() {
        let coverage = ListeningDatabaseCoverage(
            activityStartDate: "2023-03-14", activityEndDate: "2026-10-30",
            dailyTracksAvailable: true, dailyTracksStartDate: "2023-03-15", dailyTracksThroughDate: "2026-10-25")
        // A quiet year inside the bounds is fully covered.
        XCTAssertEqual(coverage.dailyTracksDayCount(in: ListeningQuery(startDate: "2024-01-01", endDate: "2024-12-31")), 366)
        XCTAssertEqual(coverage.dailyTracksDayCount(in: ListeningQuery(startDate: "2026-10-24", endDate: "2026-10-30")), 2)
        XCTAssertEqual(coverage.dailyTracksDayCount(in: ListeningQuery(startDate: "2026-10-26", endDate: "2026-10-30")), 0)
    }

    func testActivityCoverageUsesExportBoundsNotActiveDays() {
        let coverage = ListeningDatabaseCoverage(
            activityStartDate: "2023-03-14", activityEndDate: "2026-10-30",
            dailyTracksAvailable: true, dailyTracksStartDate: "2023-03-15", dailyTracksThroughDate: "2026-10-25")
        XCTAssertEqual(coverage.activityDayCount(in: ListeningQuery(startDate: "2023-03-14", endDate: "2026-10-30")), 1327)
        XCTAssertEqual(coverage.activityDayCount(in: ListeningQuery(startDate: "2026-10-24", endDate: "2026-10-30")), 7)
        XCTAssertEqual(coverage.activityDayCount(in: ListeningQuery(startDate: "2017-10-29", endDate: "2026-10-30")), 1327)
    }

    func testHeatScaleOnlyPeakReachesFullAndOutlierDoesNotBlackOutRest() {
        var cells = [[Int64?]](repeating: [Int64?](repeating: nil, count: 24), count: 7)
        // Busy evenings close to each other, plus one outlier 20x larger.
        var value: Int64 = 100
        for day in 0..<7 { for hour in 0..<24 { cells[day][hour] = value; value += 10 } }
        cells[3][20] = 20_000
        let scale = HomeHeatScale(cells: cells, maxMilliseconds: 20_000)
        XCTAssertEqual(scale.position(20_000), 1.0, accuracy: 0.0001)
        let nearTop = cells[6][23]!
        XCTAssertLessThan(scale.position(nearTop), 0.99)
        // Mid-range cells stay visibly lit despite the outlier.
        XCTAssertGreaterThan(scale.position(cells[3][3]!), 0.25)
        // Distinct neighbours near the top still separate.
        XCTAssertLessThan(scale.position(cells[6][21]!), scale.position(cells[6][23]!))
    }

    func testAverageSkipsPartialAndEmptyButKeepsQuietMonths() throws {
        func month(_ y: Int, _ m: Int, days: ClosedRange<Int>? = nil, hours: Int64) -> HomeActivityBucket {
            let dim = HomeMetricsBuilder.daysInMonth(year: y, month: m)
            let range = days ?? 1...dim
            let start = CivilDate(year: y, month: m, day: range.lowerBound).dayNumber
            let end = CivilDate(year: y, month: m, day: range.upperBound).dayNumber
            return HomeActivityBucket(
                key: "\(y)-\(m)", isoStart: "", isoEnd: "", startDayNumber: start, endDayNumber: end,
                shortLabel: "", tooltipLabel: "", milliseconds: hours * 3_600_000, plays: nil,
                topArtist: nil, isGap: hours == 0)
        }
        let buckets = [
            month(2023, 3, days: 14...31, hours: 40),   // partial first month
            month(2023, 4, hours: 100),
            month(2023, 5, hours: 2),                    // quiet, still counts
            month(2023, 6, hours: 120),
            month(2023, 7, hours: 0),                    // empty
            month(2023, 8, hours: 110)
        ]
        let average = try XCTUnwrap(HomeActivitySeriesBuilder.average(buckets: buckets, granularity: .month))
        XCTAssertEqual(average.bucketCount, 4)
        XCTAssertEqual(average.milliseconds, 83 * 3_600_000)
        XCTAssertTrue(average.label.contains("4 months with listening"))
    }
}
