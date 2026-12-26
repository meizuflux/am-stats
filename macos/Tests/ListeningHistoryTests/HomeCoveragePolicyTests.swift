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
        XCTAssertEqual(policy.dailyTracks.comparison, .matched(1...1))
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
        XCTAssertNil(gap.playsDelta())
        XCTAssertNotNil(gap.songsDelta())
        for result in [state(activity: 1...6, tracks: 1...6, priorArtist: "B"),
                       state(activity: 1...6, tracks: 1...6, priorStart: 2)] {
            XCTAssertNil(result.songsDelta())
            XCTAssertNil(result.playsDelta())
        }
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
}
