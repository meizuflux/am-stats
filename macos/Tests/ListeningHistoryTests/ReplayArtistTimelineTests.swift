import XCTest
@testable import ListeningHistory

final class ReplayArtistTimelineTests: XCTestCase {
    private func period(_ key: String, _ names: [String]) -> ReplayPeriod {
        let artists = names.enumerated().map { index, name in
            ReplayRank(name: name, milliseconds: Int64(300 - 40 * index), plays: 1)
        }
        return ReplayPeriod(key: key, firstDay: key + "-01", lastDay: key + "-14",
                            partial: true, milliseconds: 1200, plays: 12, skips: 0,
                            activeDays: 7, artistCount: names.count, songCount: 1,
                            streakDays: 2, streakStart: nil, streakEnd: nil,
                            artists: artists, songs: [ReplayRank(name: "Song", milliseconds: 80, plays: 1)],
                            albums: [], genres: [], daily: [], genreMilliseconds: 0)
    }

    func testCrossingRanksStayWithArtistAndGapsBreakThePath() throws {
        let periods = [period("2025-02", ["B", "A"]), period("2025-01", ["A", "B"]),
                       period("2025-04", ["B", "A"]), period("2025-05", ["A"]),
                       period("2025-06", ["B"]), period("2024-03", ["A"])]
        let model = try XCTUnwrap(ReplayArtistTimeline(year: "2025", periods: periods))
        XCTAssertEqual(model.months.count, 12)
        XCTAssertNil(model.months[2])
        XCTAssertEqual(model.links.map(\.startMonth), [0, 0, 3])
        let crossing = try XCTUnwrap(model.links.first)
        XCTAssertEqual(crossing.start.name, "B")
        XCTAssertEqual(crossing.start.rank, 2)
        XCTAssertEqual(crossing.end.rank, 1)
        XCTAssertEqual(crossing.end.name, crossing.start.name)
        XCTAssertEqual(crossing.end.share, 0.25)
        XCTAssertEqual(model.months[5]?.artists.first?.milliseconds, 300)
        XCTAssertEqual(model.months[5]?.topSong, "Song")
        XCTAssertEqual(model.months[5]?.partial, true)
        XCTAssertEqual(model.colorIndices.count, 2)
        XCTAssertNil(ReplayArtistTimeline(year: "2024", periods: periods))
        XCTAssertNil(ReplayArtistTimeline(year: "2025-01", periods: periods))
    }
}
