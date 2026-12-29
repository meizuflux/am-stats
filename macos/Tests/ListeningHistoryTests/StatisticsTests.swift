import AppKit
import XCTest
@testable import ListeningHistory

enum StatisticsTestSupport {
    static let through = "2024-03-15"

    static func rank(_ name: String, plays: Int, skips: Int = 0, ms: Int64) -> StatisticsRank {
        StatisticsRank(name: name, plays: plays, skips: skips, milliseconds: ms)
    }

    static func archive() -> StatisticsArchive {
        let allArtists = [
            rank("Artist 01", plays: 50, skips: 3, ms: 4_000_000),
            rank("Artist 02", plays: 40, skips: 2, ms: 3_000_000),
            rank("Artist 03", plays: 30, skips: 8, ms: 2_000_000)
        ]
        let allSongs = [
            rank("Song 01", plays: 22, skips: 2, ms: 1_800_000),
            rank("Song 02", plays: 18, skips: 1, ms: 1_500_000)
        ]
        return StatisticsArchive(
            schemaVersion: 1,
            through: through,
            periods: [
                StatisticsPeriod(key: "2024-03", firstDay: "2024-03-01", lastDay: "2024-03-15",
                                 plays: 45, skips: 4, milliseconds: 3_500_000, activeDays: 6,
                                 artists: Array(allArtists.prefix(2)), songs: Array(allSongs.prefix(1))),
                StatisticsPeriod(key: "all", firstDay: "2023-12-16", lastDay: "2024-03-15",
                                 plays: 150, skips: 12, milliseconds: 12_000_000, activeDays: 20,
                                 artists: allArtists, songs: allSongs),
                StatisticsPeriod(key: "2024", firstDay: "2024-01-01", lastDay: "2024-03-15",
                                 plays: 105, skips: 8, milliseconds: 8_500_000, activeDays: 14,
                                 artists: allArtists, songs: allSongs)
            ]
        )
    }

    static func write(_ archive: StatisticsArchive = archive(), to dir: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(archive).write(to: dir.appendingPathComponent("statistics.json"))
    }

    static func makeDirectory(includeStatistics: Bool = true) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("statistics-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try DuckDBTestFixture.writeDatabaseFromSnapshotJSON(
            InsightTestSupport.dashboardJSONFixtureURL,
            to: dir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        )
        if includeStatistics { try write(to: dir) }
        return dir
    }
}

final class StatisticsModelTests: XCTestCase {
    func testLoadsSiblingV1AndNormalizesOrdering() throws {
        let dir = try StatisticsTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent(ListeningDatabaseLocation.fileName).path
        let archive = try XCTUnwrap(StatisticsArchive.load(beside: dashboard))
        XCTAssertEqual(archive.through, "2024-03-15")
        XCTAssertEqual(archive.periods.map(\.key), ["all", "2024", "2024-03"])
        XCTAssertEqual(archive.periods[0].plays, 150)
        XCTAssertEqual(archive.periods[0].skips, 12)
        XCTAssertEqual(archive.periods[0].milliseconds, 12_000_000)
        XCTAssertEqual(archive.periods[0].activeDays, 20)
        XCTAssertEqual(StatisticsPresentation.periodTitle(for: "all"), "All time")
        XCTAssertEqual(StatisticsPresentation.periodTitle(for: "2024"), "2024")
        XCTAssertEqual(StatisticsPresentation.periodTitle(for: "2024-03"), "Mar 2024")
        XCTAssertEqual(StatisticsPresentation.rangeLabel(for: archive.periods[0]), "Dec 16, 2023 – Mar 15, 2024")

        XCTAssertNil(StatisticsArchive.load(beside: nil))
        XCTAssertNil(StatisticsArchive.load(beside: dir.appendingPathComponent("other.json").path))
    }

    func testTop100DropsExtraRanksAndTieBreaksByMillisecondsThenName() throws {
        var ranks = [
            StatisticsTestSupport.rank("Zeta", plays: 10, ms: 500),
            StatisticsTestSupport.rank("Alpha", plays: 10, ms: 500),
            StatisticsTestSupport.rank("Long", plays: 10, ms: 900),
            StatisticsTestSupport.rank("Lower", plays: 9, ms: 9999)
        ]
        for i in 0..<105 {
            ranks.append(StatisticsTestSupport.rank(String(format: "Fill %03d", i), plays: 1, ms: Int64(i)))
        }
        let period = StatisticsPeriod(
            key: "all", firstDay: "2024-01-01", lastDay: "2024-03-15",
            plays: 200, skips: 2, milliseconds: 1_000_000, activeDays: 3,
            artists: ranks, songs: ranks
        )
        let archive = StatisticsArchive(schemaVersion: 1, through: "2024-03-15", periods: [period])
        let normalized = try XCTUnwrap(StatisticsArchive.normalized(archive))
        let artists = normalized.periods[0].artists
        XCTAssertEqual(artists.count, 100)
        XCTAssertEqual(Array(artists.prefix(4)).map(\.name), ["Long", "Alpha", "Zeta", "Lower"])
        XCTAssertFalse(artists.contains { $0.name == "Fill 000" })
        XCTAssertEqual(normalized.periods[0].songs.count, 100)
    }

    func testRejectsInvalidContracts() {
        let base = StatisticsTestSupport.archive()
        XCTAssertNil(StatisticsArchive.normalized(StatisticsArchive(schemaVersion: 2, through: base.through, periods: base.periods)))
        XCTAssertNil(StatisticsArchive.normalized(StatisticsArchive(schemaVersion: 1, through: base.through, periods: [])))
        XCTAssertNil(StatisticsArchive.normalized(StatisticsArchive(schemaVersion: 1, through: "2024-02-30", periods: base.periods)))

        func mutate(_ key: String, first: String, last: String, plays: Int = 1, milliseconds: Int64 = 1,
                    artists: [StatisticsRank] = [], through: String = StatisticsTestSupport.through) -> StatisticsArchive? {
            let period = StatisticsPeriod(key: key, firstDay: first, lastDay: last, plays: plays, skips: 0,
                                          milliseconds: milliseconds, activeDays: 1, artists: artists, songs: [])
            return StatisticsArchive.normalized(StatisticsArchive(schemaVersion: 1, through: through, periods: [period]))
        }
        XCTAssertNil(mutate("2024", first: "2023-01-01", last: "2023-12-31"))
        XCTAssertNil(mutate("2024-13", first: "2024-01-01", last: "2024-01-31"))
        XCTAssertNil(mutate("all", first: "2024-03-10", last: "2024-03-01"))
        XCTAssertNil(mutate("all", first: "2024-03-01", last: "2024-03-20"))
        XCTAssertNil(mutate("all", first: "2024-03-01", last: "2024-03-10", plays: -1))
        XCTAssertNil(mutate("all", first: "2024-03-01", last: "2024-03-10", milliseconds: -1))
        XCTAssertNil(mutate("all", first: "2024-03-01", last: "2024-03-10",
                            artists: [StatisticsRank(name: "  ", plays: 1, skips: 0, milliseconds: 1)]))
        // Duplicate period keys are rejected.
        let duplicate = StatisticsArchive(schemaVersion: 1, through: base.through, periods: [base.periods[0], base.periods[0]])
        XCTAssertNil(StatisticsArchive.normalized(duplicate))
    }

    func testSortWithinDisplayedResults() {
        let ranks = [
            StatisticsTestSupport.rank("Beta", plays: 5, skips: 1, ms: 300),
            StatisticsTestSupport.rank("Alpha", plays: 3, skips: 4, ms: 100),
            StatisticsTestSupport.rank("Gamma", plays: 8, skips: 2, ms: 200)
        ]
        XCTAssertEqual(StatisticsPresentation.sort(ranks, by: .plays).map(\.name), ["Gamma", "Beta", "Alpha"])
        XCTAssertEqual(StatisticsPresentation.sort(ranks, by: .time).map(\.name), ["Beta", "Gamma", "Alpha"])
        XCTAssertEqual(StatisticsPresentation.sort(ranks, by: .skips).map(\.name), ["Alpha", "Gamma", "Beta"])
    }
}
