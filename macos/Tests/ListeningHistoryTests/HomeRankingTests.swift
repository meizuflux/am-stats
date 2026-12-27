import AppKit
import XCTest
@testable import ListeningHistory

final class HomeRankingTests: XCTestCase {
    @MainActor
    func testRankingLayoutSearchAndCollapseOffscreen() async throws {
        _ = NSApplication.shared
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/synthetic_snapshot.json")
        let snapshot = DashboardStore.load(path: fixture.path).snapshot
        let records = (1...6).map { recording(String($0), artist: "Artist \($0)", previous: 0, current: $0) }
        let rankings = HomeRankings(frame: .zero)
        rankings.configure(scope: .all, snapshot: snapshot, catalog: nil, covers: nil)
        rankings.load(SongsArchive(schemaVersion: 1, through: "2025-01-15", songs: records))
        let stacks = rankings.arrangedSubviews.compactMap { $0 as? NSStackView }
        let columns = try XCTUnwrap(stacks.first { $0.arrangedSubviews.first is HomeRankingColumn })
        let songs = try XCTUnwrap(columns.arrangedSubviews.first as? HomeRankingColumn)
        let artists = try XCTUnwrap(columns.arrangedSubviews.last as? HomeRankingColumn)
        for _ in 0..<100 where songs.isHidden {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(songs.isHidden)
        XCTAssertFalse(artists.isHidden)
        let host = NSView()
        host.addSubview(rankings)
        let widthConstraint = rankings.widthAnchor.constraint(equalToConstant: 440)
        NSLayoutConstraint.activate([widthConstraint, rankings.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                                     rankings.topAnchor.constraint(equalTo: host.topAnchor)])
        let (window, _) = InsightTestSupport.host(host, size: NSSize(width: 880, height: 700))
        defer { window.close() }
        for width: CGFloat in [440, 880] {
            widthConstraint.constant = width
            host.layoutSubtreeIfNeeded()
            rankings.needsLayout = true
            rankings.layoutSubtreeIfNeeded()
            XCTAssertEqual(columns.orientation, width == 440 ? .vertical : .horizontal)
            let visibleSongRows = songs.arrangedSubviews.compactMap { $0 as? NSButton }
            XCTAssertEqual(visibleSongRows.count, 5)
            let row = visibleSongRows[0]
            let fields = InsightTestSupport.allViews(row).compactMap { $0 as? NSTextField }
            let title = try XCTUnwrap(fields.first { $0.stringValue == "Same title" })
            let value = try XCTUnwrap(fields.first { $0.stringValue == "6 plays" })
            XCTAssertGreaterThanOrEqual(title.bounds.width + 1, title.intrinsicContentSize.width)
            let alignment = value.alignmentRect(forFrame: value.frame)
            XCTAssertEqual(value.superview?.convert(alignment, to: row).maxX ?? 0, row.bounds.maxX - 4, accuracy: 1)
            rankings.expand(.songs)
            rankings.layoutSubtreeIfNeeded()
            XCTAssertTrue(artists.isHidden)
            XCTAssertEqual(songs.arrangedSubviews.compactMap { $0 as? NSButton }.count, 6)
            let search = try XCTUnwrap(rankings.arrangedSubviews.compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews).compactMap { $0 as? NSSearchField }.first)
            search.stringValue = "artist 2"
            search.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: search))
            XCTAssertEqual(songs.arrangedSubviews.compactMap { $0 as? NSButton }.count, 1)
            var selected: MusicRoute?
            rankings.onOpen = { selected = $0 }
            try XCTUnwrap(songs.arrangedSubviews.last as? NSButton).performClick(nil)
            XCTAssertEqual(selected, .song(id: "2", title: "Same title", artist: "Artist 2"))
            XCTAssertTrue(rankings.collapseIfNeeded())
            XCTAssertEqual(search.stringValue, "")
            XCTAssertFalse(artists.isHidden)
            XCTAssertEqual(songs.arrangedSubviews.compactMap { $0 as? NSButton }.count, 5)
            XCTAssertFalse(rankings.collapseIfNeeded())
        }
    }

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
        let rows = column.arrangedSubviews.compactMap { $0 as? NSButton }
        XCTAssertEqual(rows.count, 3)
        rows[0].performClick(nil)
        XCTAssertEqual(route, .song(id: "6", title: "Same title", artist: "Artist"))
        column.update(items: items, limit: 100, covers: nil)
        let last = try XCTUnwrap(column.arrangedSubviews.last as? NSButton)
        last.performClick(nil)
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

        let seeAllButtons = InsightTestSupport.allViews(column).compactMap { $0 as? NSButton }.filter { $0.title == "See all" }
        XCTAssertTrue(seeAllButtons.allSatisfy(\.isHidden))

        let rows = column.arrangedSubviews.compactMap { $0 as? HomeRankButton }
        XCTAssertEqual(rows.count, 5)
        for row in rows {
            XCTAssertFalse(row.isInteractive)
            XCTAssertFalse(row.acceptsFirstResponder)
            XCTAssertEqual(row.accessibilityRole(), .staticText)
        }

        var selected: MusicRoute?
        column.onSelect = { selected = $0 }
        XCTAssertTrue(rows[0].isInteractive)
        rows[0].performClick(nil)
        XCTAssertEqual(selected, .song(id: "6", title: "Same title", artist: "Artist"))
    }
}
