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
        let archive = SongsArchive(schemaVersion: 2, through: "2025-01-15", songs: [
            recording("a", artist: "A", previous: 18, current: 1),
            recording("b", artist: "B", previous: 1, current: 8)
        ])
        let year = HomeSongScope.year(2025).ranked(archive)
        XCTAssertEqual(year.map(\.route), [
            .song(recordingID: nil, trackID: nil, id: "b", title: "Same title", artist: "B"),
            .song(recordingID: nil, trackID: nil, id: "a", title: "Same title", artist: "A")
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
        let archive = SongsArchive(schemaVersion: 2, through: "2025-01-15", songs: songs)
        let items = HomeSongScope.all.ranked(archive)
        let column = HomeRankingColumn(title: "Top songs")
        var route: MusicRoute?
        column.onSelect = { route = $0 }
        column.update(items: items, limit: 3, covers: nil)
        XCTAssertEqual(column.accessibilityLabelsForTesting.count, 3)
        column.selectRow(at: 0)
        XCTAssertEqual(route, .song(recordingID: nil, trackID: nil, id: "6", title: "Same title", artist: "Artist"))
        column.update(items: items, limit: 100, covers: nil)
        column.selectRow(at: 5)
        XCTAssertEqual(route, .song(recordingID: nil, trackID: nil, id: "1", title: "Same title", artist: "Artist"))
    }

    @MainActor
    func testUnwiredColumnHidesSeeAllAndMakesRowsNonInteractive() throws {
        _ = NSApplication.shared
        let songs = (1...6).map { recording(String($0), artist: "Artist", previous: 0, current: $0) }
        let archive = SongsArchive(schemaVersion: 2, through: "2025-01-15", songs: songs)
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
        XCTAssertEqual(selected, .song(recordingID: nil, trackID: nil, id: "6", title: "Same title", artist: "Artist"))
    }
    @MainActor
    private func waitUntilRankings(timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !Task.isCancelled {
            if condition() { return }
            await Task.yield()
        }
    }

    @MainActor
    func testRankingsExposeMeasuresTimeFallbackPartialCoverageAndScopedSeeAll() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ranking-measures-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try ScopedOverviewTestSupport.writeDatabase(to: url, dailyAvailable: false)
        let store = DashboardStore.load(path: url.path)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        defer { window.close() }
        controller.prepareForScreenshotCapture()
        controller.setCustomRange(days: 5)
        await waitUntilRankings {
            controller.homeDatabaseCoordinator.state?.request.endDate == "2024-01-05"
        }
        XCTAssertEqual(controller.homeRankings.songsMeasureSubtitleForTesting, "Listening time")
        XCTAssertEqual(controller.homeRankings.artistsMeasureSubtitleForTesting, "Listening time")
        let columns = InsightTestSupport.allViews(controller.homeRankings).compactMap { $0 as? HomeRankingColumn }
        XCTAssertEqual(columns.count, 2)
        XCTAssertTrue(columns.allSatisfy(\.showsSeeAllForTesting))
        controller.homeRankings.onSeeAll?(.songs)
        await waitUntilRankings {
            let explorer = controller.songsView?.explorer
            return explorer?.scopedSelection?.measure == .songs && explorer?.scopedLoadingForTesting == false
        }
        let explorer = try XCTUnwrap(controller.songsView).explorer
        XCTAssertEqual(explorer.displayedSongs.map(\.title), ["Song 2", "Song 4", "Song 3", "Song 1", "Song 5", "Song 6", "Unknown Song"])

        let partialDir = dir.appendingPathComponent("partial", isDirectory: true)
        try FileManager.default.createDirectory(at: partialDir, withIntermediateDirectories: true)
        let partialURL = partialDir.appendingPathComponent("listening.duckdb")
        try ScopedOverviewTestSupport.writeDatabase(to: partialURL, dailyStart: "2024-01-03")
        let partialStore = DashboardStore.load(path: partialURL.path)
        let partial = DashboardWindowController(store: partialStore)
        let partialWindow = try XCTUnwrap(partial.window)
        partialWindow.setContentSize(NSSize(width: 1140, height: 854))
        defer { partialWindow.close() }
        partial.prepareForScreenshotCapture()
        partial.setCustomRange(days: 5)
        await waitUntilRankings {
            partial.homeDatabaseCoordinator.state?.request.endDate == "2024-01-05"
        }
        XCTAssertEqual(partial.homeRankings.songsMeasureSubtitleForTesting, "Plays · partial")
    }

}
