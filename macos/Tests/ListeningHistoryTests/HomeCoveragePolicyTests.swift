import XCTest
@testable import ListeningHistory

final class HomeCoveragePolicyTests: XCTestCase {
    private func date(_ day: Int) -> String { CivilDate(year: 2024, month: 1, day: day).isoString }

    private func state(activity: ClosedRange<Int>?, tracks: ClosedRange<Int>?,
                       gap: Int? = nil, priorArtist: String = "A", empty: Bool = false,
                       priorStart: Int = 1) -> HomeDatabaseState {
        let request = HomeDatabaseRequest(sourcePath: "synthetic", startDate: date(4), endDate: date(6),
            priorStartDate: date(priorStart), priorEndDate: date(priorStart + 2),
            priorLabel: "Prior", priorSuffix: "vs prior", artist: "A")
        let metadata = ListeningDatabaseCoverage(
            activityStartDate: activity.map { date($0.lowerBound) },
            activityEndDate: activity.map { date($0.upperBound) },
            dailyTracksAvailable: tracks != nil,
            dailyTracksStartDate: tracks.map { date($0.lowerBound) },
            dailyTracksThroughDate: tracks.map { date($0.upperBound) })
        func summary(_ first: Int, artist: String) -> ListeningSummary {
            let query = ListeningQuery(startDate: date(first), endDate: date(first + 2), artist: artist)
            let a = metadata.activityCoverage(for: query)
            let t = metadata.dailyTracksCoverage(for: query)
            let days = (first...(first + 2)).map { i in
                ListeningDayActivity(date: date(i),
                    milliseconds: activity?.contains(i) == true ? (empty ? 0 : 10) : nil,
                    plays: tracks?.contains(i) == true && i != gap ? (empty ? 0 : Int64(i)) : nil)
            }
            return ListeningSummary(query: query, coverage: metadata, activityCoverage: a, dailyTracksCoverage: t,
                durationMilliseconds: a == .none ? nil : days.compactMap(\.milliseconds).reduce(0, +),
                plays: t == .none ? nil : days.compactMap(\.plays).reduce(0, +),
                distinctArtists: a == .none ? nil : (empty ? 0 : 1),
                distinctSongs: a == .none ? nil : (empty ? 0 : 1), topSongs: [], topArtists: [],
                dailyActivity: days, heatmap: .empty(coverage: a))
        }
        return HomeDatabaseState(request: request, current: summary(4, artist: "A"),
                                 prior: summary(priorStart, artist: priorArtist))
    }

    func testStaggeredBoundariesMatchOnlySharedElapsedDays() {
        let result = state(activity: 1...6, tracks: 2...5)
        let policy = result.coveragePolicy
        XCTAssertEqual(policy.activity.comparison, .full)
        XCTAssertEqual(policy.dailyTracks.comparison, .matched(IndexSet(integersIn: 1...1)))
        XCTAssertEqual(policy.dailyTracks.current, .partial)
        XCTAssertEqual(policy.dailyTracks.prior, .partial)
        XCTAssertEqual(policy.dailyTracks.dailyAverage(result.current.plays), 4.5)
        XCTAssertEqual(result.playsDelta()?.priorValue, 2)
    }

    func testIndependentSourcesAndDisjointOffsets() {
        let daily = state(activity: nil, tracks: 1...6)
        XCTAssertEqual(daily.coveragePolicy.activity.current, .none)
        XCTAssertNil(daily.coveragePolicy.activity.dailyAverage(nil))
        XCTAssertNotNil(daily.playsDelta())
        let activity = state(activity: 1...6, tracks: nil)
        XCTAssertNotNil(activity.songsDelta())
        XCTAssertNil(activity.playsDelta())
        let disjoint = state(activity: 4...6, tracks: 3...4)
        XCTAssertEqual(disjoint.coveragePolicy.activity.prior, .none)
        XCTAssertEqual(disjoint.coveragePolicy.dailyTracks.comparison, .unavailable)
        XCTAssertNil(disjoint.playsDelta())
    }

    func testPriorGapAndIncompatibleWindows() {
        let gap = state(activity: 1...6, tracks: 1...6, gap: 2)
        XCTAssertEqual(gap.coveragePolicy.dailyTracks.prior, .partial)
        XCTAssertEqual(gap.coveragePolicy.dailyTracks.comparison, .matched(IndexSet([0, 2])))
        XCTAssertFalse(gap.coveragePolicy.dailyTracks.isContiguousComparison)
        XCTAssertEqual(gap.playsDelta()?.priorValue, 4) // days 1 and 3
        XCTAssertNotNil(gap.songsDelta())
        for result in [state(activity: 1...6, tracks: 1...6, priorArtist: "B"),
                       state(activity: 1...6, tracks: 1...6, priorStart: 2)] {
            XCTAssertNil(result.songsDelta())
            XCTAssertNil(result.playsDelta())
        }
    }

    func testNonContiguousInternalGapPreservesCoveredDaysAndDistinguishesOutsideRange() {
        let request = HomeDatabaseRequest(
            sourcePath: "synthetic", startDate: date(3), endDate: date(7),
            priorStartDate: nil, priorEndDate: nil, priorLabel: nil, priorSuffix: nil, artist: nil
        )
        let metadata = ListeningDatabaseCoverage(
            activityStartDate: date(4), activityEndDate: date(6),
            dailyTracksAvailable: false, dailyTracksStartDate: nil, dailyTracksThroughDate: nil
        )
        let query = request.currentQuery
        let days = [
            ListeningDayActivity(date: date(3), milliseconds: nil, plays: nil),
            ListeningDayActivity(date: date(4), milliseconds: 100, plays: nil),
            ListeningDayActivity(date: date(5), milliseconds: nil, plays: nil),
            ListeningDayActivity(date: date(6), milliseconds: 200, plays: nil),
            ListeningDayActivity(date: date(7), milliseconds: nil, plays: nil)
        ]
        let summary = ListeningSummary(
            query: query, coverage: metadata, activityCoverage: .partial, dailyTracksCoverage: .none,
            durationMilliseconds: 300, plays: nil, distinctArtists: 1, distinctSongs: 1,
            topSongs: [], topArtists: [], dailyActivity: days, heatmap: .empty(coverage: .partial)
        )
        let home = HomeDatabaseState(request: request, current: summary, prior: nil)
        let activity = home.coveragePolicy.activity
        XCTAssertEqual(activity.current, .partial)
        XCTAssertEqual(activity.coveredDays, 2)
        XCTAssertEqual(activity.dailyAverage(300), 150)
        XCTAssertEqual(activity.observedOffsets, IndexSet([1, 3]))
        XCTAssertEqual(activity.unverifiedGapOffsets, IndexSet([2]))
        XCTAssertEqual(activity.outsideRangeOffsets, IndexSet([0, 4]))
        XCTAssertTrue(activity.hasUnverifiedGaps)
        XCTAssertEqual(activity.dayStates, [
            .outsideObservedRange, .observedSubtotal, .unverifiedGap, .observedSubtotal, .outsideObservedRange
        ])
    }

    func testCoveredEmptySelectionAndRatioPopulations() {
        let result = state(activity: 1...6, tracks: 1...6, empty: true)
        XCTAssertEqual(result.coveragePolicy.activity.dailyAverage(result.current.durationMilliseconds), 0)
        XCTAssertEqual(result.coveragePolicy.dailyTracks.dailyAverage(result.current.plays), 0)
        XCTAssertNil(result.playsDelta())
        XCTAssertNil(result.songsDelta())
        XCTAssertNil(HomeCoveragePolicy.playsPerSong(plays: 8, songs: 2, numerator: .dailyTracks, denominator: .activity))
        XCTAssertNil(HomeCoveragePolicy.playsPerSong(plays: 8, songs: 2, numerator: .statsArchive, denominator: .songsArchive))
        XCTAssertEqual(HomeCoveragePolicy.playsPerSong(plays: 8, songs: 2, numerator: .songsArchive, denominator: .songsArchive), 4)
    }
    func testHomeSelectionResolvesInclusiveDatesArtistIdentityAndSourceCoverage() throws {
        let end = CivilDate(year: 2024, month: 1, day: 5)
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2023-12-20", artist: "Artist A", genre: "Pop", milliseconds: 1_000),
            DashboardRow(date: "2024-01-02", artist: "Artist A", genre: "Pop", milliseconds: 2_000),
            DashboardRow(date: "2024-01-03", artist: nil, genre: "Pop", milliseconds: 3_000)
        ], endDate: end)
        store.setCustomRange(days: 10)
        let start = "2023-12-27", finish = "2024-01-05"
        func days() -> [ListeningDayActivity] {
            let a = CivilDate.parseISO(start)!.dayNumber
            let b = CivilDate.parseISO(finish)!.dayNumber
            return (a...b).map { day in
                let iso = CivilDate.fromDayNumber(day).isoString
                return ListeningDayActivity(
                    date: iso,
                    milliseconds: 100,
                    plays: iso >= "2024-01-01" ? 1 : nil
                )
            }
        }
        let coverage = ListeningDatabaseCoverage(
            activityStartDate: "2023-12-20", activityEndDate: "2024-01-05",
            dailyTracksAvailable: true,
            dailyTracksStartDate: "2024-01-01", dailyTracksThroughDate: "2024-01-05"
        )
        func summary(artist: String?) -> ListeningSummary {
            let query = ListeningQuery(startDate: start, endDate: finish, artist: artist)
            return ListeningSummary(
                query: query, coverage: coverage,
                activityCoverage: coverage.activityCoverage(for: query),
                dailyTracksCoverage: coverage.dailyTracksCoverage(for: query),
                durationMilliseconds: 1_000, plays: 5,
                distinctArtists: 1, distinctSongs: 1,
                topSongs: [], topArtists: [], dailyActivity: days(),
                heatmap: .empty(coverage: .full)
            )
        }
        let request = HomeDatabaseRequest(
            sourcePath: "synthetic", startDate: start, endDate: finish,
            priorStartDate: nil, priorEndDate: nil, priorLabel: nil, priorSuffix: nil, artist: nil
        )
        let state = HomeDatabaseState(request: request, current: summary(artist: nil), prior: nil)
        let rolling = HomeSelection.resolve(
            store: store, snapshot: store.snapshot, effectivePeriod: nil,
            database: state, measure: .plays
        )
        XCTAssertEqual(rolling.startDate, start)
        XCTAssertEqual(rolling.endDate, finish)
        XCTAssertEqual(rolling.scope.kind, .dayRange(startISO: start, endISO: finish))
        XCTAssertEqual(rolling.artist, .none)
        XCTAssertEqual(rolling.coverage(for: .plays), .partial)
        XCTAssertEqual(rolling.coverage(for: .songs), .full)
        XCTAssertTrue(rolling.isPartial)
        XCTAssertFalse(rolling.isAvailable == false)

        store.toggleArtist(named: "Artist A")
        let requestA = HomeDatabaseRequest(
            sourcePath: "synthetic", startDate: start, endDate: finish,
            priorStartDate: nil, priorEndDate: nil, priorLabel: nil, priorSuffix: nil, artist: "Artist A"
        )
        let stateA = HomeDatabaseState(request: requestA, current: summary(artist: "Artist A"), prior: nil)
        let filtered = HomeSelection.resolve(
            store: store, snapshot: store.snapshot, effectivePeriod: nil,
            database: stateA, measure: .songs
        )
        XCTAssertEqual(filtered.artist, .named("Artist A"))
        XCTAssertEqual(filtered.coverage(for: .songs), .full)

        let unknownIndex = try XCTUnwrap(store.artistIsUnknown.firstIndex(of: true))
        store.clearArtistFilter()
        store.toggleArtist(index: unknownIndex)
        let unknown = HomeSelection.resolve(
            store: store, snapshot: store.snapshot, effectivePeriod: nil,
            database: nil, measure: .songs
        )
        XCTAssertEqual(unknown.artist, .unknown)
        XCTAssertNotEqual(unknown.artist, .none)
        XCTAssertEqual(unknown.artist.displayName, UnassignedArtistStat.displayName)

        store.clearArtistFilter()
        let year = try XCTUnwrap(ListeningPeriod.year(2024, in: store))
        store.selectPeriod(year)
        let yearly = HomeSelection.resolve(
            store: store, snapshot: store.snapshot, effectivePeriod: year,
            database: nil, measure: .songs
        )
        XCTAssertEqual(yearly.scope.kind, .year(2024))
        XCTAssertEqual(yearly.startDate, "2024-01-01")
        XCTAssertEqual(yearly.endDate, "2024-01-05")

        store.setRange(.allTime)
        let all = HomeSelection.resolve(
            store: store, snapshot: store.snapshot, effectivePeriod: nil,
            database: nil, measure: .listeningTime
        )
        XCTAssertEqual(all.scope, .allTime)
        XCTAssertEqual(all.startDate, "2023-12-20")
        XCTAssertEqual(all.endDate, "2024-01-05")
    }

}
