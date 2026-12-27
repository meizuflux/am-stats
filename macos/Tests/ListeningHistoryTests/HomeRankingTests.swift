import AppKit
import XCTest
@testable import ListeningHistory

final class HomeRankingTests: XCTestCase {
    private func recording(_ id: String, artist: String, previous: Int, current: Int) -> SongRecord {
        SongRecord(id: id, title: "Same title", artist: artist, months: [
            SongMonth(month: "2024-12", plays: previous, skips: 0, milliseconds: 60000),
            SongMonth(month: "2025-01", plays: current, skips: 0, milliseconds: 60000)
        ])
    }

    func testRankedSongsPreserveIdentityAndCalendarBoundaries() {
        let archive = SongsArchive(schemaVersion: 1, through: "2025-01-15", songs: [
            recording("a", artist: "A", previous: 18, current: 1),
            recording("b", artist: "B", previous: 1, current: 8)
        ])
        let year = HomeSongScope.year(2025).ranked(archive)
        XCTAssertEqual(year.map(\.route), [
            .song(id: "b", title: "Same title", artist: "B"),
            .song(id: "a", title: "Same title", artist: "A")
        ])
        XCTAssertEqual(year.map(\.value), ["8 plays", "1 play"])
        XCTAssertEqual(HomeSongScope.all.ranked(archive).first?.value, "19 plays")
        XCTAssertEqual(HomeSongScope.month(2024, 12).ranked(archive).first?.song?.id, "a")
        XCTAssertTrue(HomeSongScope.month(2025, 2).ranked(archive).isEmpty)
    }

    @MainActor
    func testSongButtonRoutesToExactRecordingAndSeeAllPreservesOrder() throws {
        _ = NSApplication.shared
        let songs = (1...6).map { recording(String($0), artist: "Artist", previous: 0, current: $0) }
        let archive = SongsArchive(schemaVersion: 1, through: "2025-01-15", songs: songs)
        let items = HomeSongScope.all.ranked(archive)
        let column = HomeRankingColumn(title: "Top songs")
        var route: MusicRoute?
        column.onSelect = { route = $0 }
        column.update(items: items, limit: 3, covers: nil)
        XCTAssertEqual(column.accessibilityLabelsForTesting.count, 3)
        column.selectRow(at: 0)
        XCTAssertEqual(route, .song(id: "6", title: "Same title", artist: "Artist"))
        column.update(items: items, limit: 100, covers: nil)
        column.selectRow(at: 5)
        XCTAssertEqual(route, .song(id: "1", title: "Same title", artist: "Artist"))
    }

    @MainActor
    func testUnwiredColumnHidesSeeAllAndMakesRowsNonInteractive() throws {
        _ = NSApplication.shared
        let songs = (1...6).map { recording(String($0), artist: "Artist", previous: 0, current: $0) }
        let archive = SongsArchive(schemaVersion: 1, through: "2025-01-15", songs: songs)
        let items = HomeSongScope.all.ranked(archive)
        let column = HomeRankingColumn(title: "Top songs")
        column.update(items: items, limit: 5, covers: nil)

        XCTAssertFalse(column.showsSeeAllForTesting)
        XCTAssertFalse(column.isInteractiveForTesting)
        XCTAssertEqual(column.accessibilityLabelsForTesting.count, 5)

        var selected: MusicRoute?
        column.onSelect = { selected = $0 }
        XCTAssertTrue(column.isInteractiveForTesting)
        column.selectRow(at: 0)
        XCTAssertEqual(selected, .song(id: "6", title: "Same title", artist: "Artist"))
    }
}
