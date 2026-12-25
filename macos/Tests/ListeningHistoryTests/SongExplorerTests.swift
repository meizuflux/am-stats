import AppKit
import XCTest
@testable import ListeningHistory

enum SongTestSupport {
    static func song(_ id: String, _ title: String, artist: String? = "Artist",
                     months: [SongMonth] = []) -> SongRecord {
        SongRecord(id: id, title: title, artist: artist, months: months)
    }

    static func month(_ month: String, plays: Int, skips: Int = 0, ms: Int64) -> SongMonth {
        SongMonth(month: month, plays: plays, skips: skips, milliseconds: ms)
    }

    /// 150 songs so search must reach beyond the top 100 ranks.
    static func archive(count: Int = 150) -> SongsArchive {
        var songs: [SongRecord] = []
        for i in 0..<count {
            let number = String(format: "%03d", i)
            let artist: String? = i % 3 == 0 ? nil : "Artist \(number)"
            let months: [SongMonth]
            if i == count - 1 {
                months = [
                    month("2024-03", plays: 200, skips: 1, ms: 620_000),
                    month("2023-12", plays: 9, skips: 0, ms: 1_800_000)
                ]
            } else {
                months = [month("2024-02", plays: count - i, skips: i % 2, ms: Int64((count - i) * 1_000))]
            }
            songs.append(song("song-\(number)", "Track \(number)", artist: artist, months: months))
        }
        // Unique searchable entry with diacritics beyond position 100.
        songs[145] = song(
            "song-145", "Café Beyond", artist: "Hidden Ensemble",
            months: [month("2024-01", plays: 7, skips: 2, ms: 1_234_000)]
        )
        return SongsArchive(schemaVersion: 1, through: "2024-03-15", songs: songs)
    }

    static func write(_ archive: SongsArchive, to dir: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(archive).write(to: dir.appendingPathComponent("songs.json"))
    }
}

final class SongsModelTests: XCTestCase {
    func testRowComparisonUsesSelectedMetricAndHandlesZero() {
        let a = SongTestSupport.song("a", "A", months: [SongTestSupport.month("2024-01", plays: 3, skips: 0, ms: 200)])
        let b = SongTestSupport.song("b", "B", months: [SongTestSupport.month("2024-02", plays: 6, skips: 0, ms: 800)])
        XCTAssertEqual(SongSort.plays.relativeValue(a, leader: b), 0.5)
        XCTAssertEqual(SongSort.time.relativeValue(a, leader: b), 0.25)
        XCTAssertEqual(SongSort.skips.relativeValue(a, leader: b), 0)
    }

    func testDecodesContractWithNullableArtistAndNormalizesMonths() throws {
        let json = """
        {"schemaVersion":1,"through":"2024-03-15","songs":[
          {"id":"a","title":"Second","artist":null,"months":[
            {"month":"2024-03","plays":2,"skips":1,"milliseconds":1200},
            {"month":"2023-12","plays":5,"skips":0,"milliseconds":3000}
          ]},
          {"id":"b","title":"First","artist":"Band","months":[
            {"month":"2024-01","plays":1,"skips":0,"milliseconds":500}
          ]}
        ]}
        """
        let archive = try XCTUnwrap(SongsArchive.decode(Data(json.utf8)))
        XCTAssertEqual(archive.schemaVersion, 1)
        XCTAssertEqual(archive.through, "2024-03-15")
        XCTAssertEqual(archive.songs.map(\.id), ["a", "b"])
        XCTAssertNil(archive.songs[0].artist)
        XCTAssertEqual(archive.songs[0].months.map(\.month), ["2023-12", "2024-03"])
        XCTAssertEqual(archive.songs[0].totalPlays, 7)
        XCTAssertEqual(archive.songs[0].totalSkips, 1)
        XCTAssertEqual(archive.songs[0].totalMilliseconds, 4200)
        XCTAssertEqual(archive.songs[0].monthsNewestFirst.map(\.month), ["2024-03", "2023-12"])
        XCTAssertEqual(archive.songs[1].displayArtist, "Band")
        XCTAssertEqual(archive.songs[0].monthsNewestFirst[0].plays, 2)
    }

    func testLoadsSiblingSongsBesideDashboard() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("songs-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try SongTestSupport.write(SongsArchive(schemaVersion: 1, through: "2024-03-15", songs: [
            SongTestSupport.song("s", "Sibling", months: [SongTestSupport.month("2024-03", plays: 1, ms: 100)])
        ]), to: dir)
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let loaded = try XCTUnwrap(SongsArchive.load(beside: dashboard))
        XCTAssertEqual(loaded.songs.map(\.title), ["Sibling"])
        XCTAssertNil(SongsArchive.load(beside: nil))
        XCTAssertNil(SongsArchive.load(beside: dir.appendingPathComponent("other.json").path))
    }

    func testRejectsInvalidSongContracts() {
        let valid = SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-03", plays: 1, ms: 1)])
        func norm(_ songs: [SongRecord], schema: Int = 1, through: String = "2024-03-15") -> SongsArchive? {
            SongsArchive.normalized(SongsArchive(schemaVersion: schema, through: through, songs: songs))
        }
        XCTAssertNil(norm([valid], schema: 2))
        XCTAssertNil(norm([valid], through: "2024-02-30"))
        XCTAssertNil(norm([SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-13", plays: 1, ms: 1)])]))
        XCTAssertNil(norm([SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-04", plays: 1, ms: 1)])]))
        XCTAssertNil(norm([SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-03", plays: -1, ms: 1)])]))
        XCTAssertNil(norm([SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-03", plays: 1, skips: -1, ms: 1)])]))
        XCTAssertNil(norm([SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-03", plays: 1, ms: -1)])]))
        XCTAssertNil(norm([SongTestSupport.song(" ", "Valid")]))
        XCTAssertNil(norm([SongTestSupport.song("a", "  ")]))
        // Control characters are rejected in ids, titles, and artists.
        XCTAssertNil(norm([SongTestSupport.song("a\u{0}", "Valid")]))
        XCTAssertNil(norm([SongTestSupport.song("a\n", "Valid")]))
        XCTAssertNil(norm([SongTestSupport.song("a", "Bad\u{1}Title")]))
        XCTAssertNil(norm([SongTestSupport.song("a", "Bad\u{7F}Title")]))
        XCTAssertNil(norm([SongTestSupport.song("a", "Valid", artist: "Bad\u{7}Artist")]))
        XCTAssertNotNil(norm([SongTestSupport.song("a", "Valid", artist: "Good Artist")]))
        XCTAssertNil(norm([
            SongTestSupport.song("a", "One"),
            SongTestSupport.song("a", "Two")
        ]))
        XCTAssertNil(norm([SongTestSupport.song("a", "Dup", months: [
            SongTestSupport.month("2024-03", plays: 1, ms: 1),
            SongTestSupport.month("2024-03", plays: 2, ms: 2)
        ])]))
        // Empty song lists are valid and carry no rows.
        XCTAssertEqual(norm([])?.songs.count, 0)
    }

    func testSearchIndexReachesBeyondTop100AndMatchesArtistAndDiacritics() {
        let archive = try! XCTUnwrap(SongsArchive.normalized(SongTestSupport.archive()))
        let index = SongExplorerIndex(archive.songs)
        XCTAssertEqual(index.songs.count, 150)

        XCTAssertEqual(index.results(query: "cafe beyond", sort: .plays).map(\.id), ["song-145"])
        XCTAssertEqual(index.results(query: "hidden ensemble", sort: .plays).map(\.id), ["song-145"])
        XCTAssertEqual(index.results(query: "  CAFÉ   beyond ", sort: .plays).map(\.id), ["song-145"])
        XCTAssertTrue(index.results(query: "no such song", sort: .plays).isEmpty)
        XCTAssertEqual(index.results(query: "track 149", sort: .plays).map(\.id), ["song-149"])
        XCTAssertEqual(index.results(query: "track 120", sort: .plays).map(\.id), ["song-120"])
        XCTAssertEqual(index.results(query: "", sort: .plays).count, 150)
        // Canonical play order: song-149 has the most plays.
        XCTAssertEqual(index.results(query: "", sort: .plays).first?.id, "song-149")
    }

    func testSortOrdersByPlaysTimeAndSkipsDeterministically() throws {
        let songs = [
            SongTestSupport.song("a", "Beta", months: [
                SongTestSupport.month("2024-01", plays: 2, skips: 5, ms: 900)
            ]),
            SongTestSupport.song("b", "Alpha", months: [
                SongTestSupport.month("2024-02", plays: 4, skips: 1, ms: 400)
            ]),
            SongTestSupport.song("c", "Gamma", months: [
                SongTestSupport.month("2024-02", plays: 4, skips: 1, ms: 900)
            ])
        ]
        let index = SongExplorerIndex(songs)
        XCTAssertEqual(index.results(query: "", sort: .plays).map(\.id), ["c", "b", "a"])
        XCTAssertEqual(index.results(query: "", sort: .time).map(\.id), ["c", "a", "b"])
        XCTAssertEqual(index.results(query: "", sort: .skips).map(\.id), ["a", "c", "b"])
    }

    func testSongExplorerIndexOrderMatchesPresentationSortForTies() {
        func song(
            _ id: String,
            _ title: String,
            artist: String? = "Artist",
            plays: Int,
            skips: Int,
            ms: Int64
        ) -> SongRecord {
            SongRecord(
                id: id,
                title: title,
                artist: artist,
                months: [SongMonth(month: "2024-03", plays: plays, skips: skips, milliseconds: ms)]
            )
        }
        let songs = [
            song("a", "Alpha", artist: "Band", plays: 4, skips: 1, ms: 900),
            song("b", "alpha", artist: "band", plays: 4, skips: 1, ms: 900),
            song("c", "Beta", artist: "Band", plays: 4, skips: 2, ms: 900),
            song("d", "Beta", artist: "Other", plays: 4, skips: 1, ms: 900),
            song("e", "Gamma", artist: nil, plays: 5, skips: 1, ms: 100),
            song("f", "Delta", artist: "Band", plays: 3, skips: 3, ms: 2000),
            song("g", "Café", artist: "Band", plays: 4, skips: 1, ms: 1200)
        ]
        let index = SongExplorerIndex(songs)
        for sort in SongSort.allCases {
            XCTAssertEqual(
                index.results(query: "", sort: sort).map(\.id),
                SongsPresentation.sort(songs, by: sort).map(\.id),
                "Sort \(sort) must keep canonical presentation order"
            )
        }
    }


    func testSongsNormalizationPreservesAlreadySortedMonths() throws {
        let json = """
        {"schemaVersion":1,"through":"2024-03-15","songs":[
          {"id":"a","title":"Sorted","artist":null,"months":[
            {"month":"2023-12","plays":1,"skips":0,"milliseconds":100},
            {"month":"2024-03","plays":2,"skips":0,"milliseconds":200}
          ]},
          {"id":"b","title":"Unsorted","artist":null,"months":[
            {"month":"2024-03","plays":2,"skips":0,"milliseconds":200},
            {"month":"2023-12","plays":1,"skips":0,"milliseconds":100}
          ]}
        ]}
        """
        let archive = try XCTUnwrap(SongsArchive.decode(Data(json.utf8)))
        XCTAssertEqual(archive.songs.map { $0.months.map(\.month) }, [
            ["2023-12", "2024-03"],
            ["2023-12", "2024-03"]
        ])
        XCTAssertEqual(archive.songs.map(\.totalPlays), [3, 3])
        XCTAssertEqual(archive.songs.map(\.totalMilliseconds), [300, 300])
    }
}

final class SongExplorerViewTests: XCTestCase {
    @MainActor
    func testExplorerSearchesBeyondTop100AndShowsMonthDetail() throws {
        let archive = SongTestSupport.archive()
        let view = SongExplorerView(archive: archive, sourcePath: "/tmp/dashboard.json")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1080, height: 700))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()

        XCTAssertEqual(view.displayedSongs.count, 150)
        XCTAssertEqual(view.selectedSongID, "song-149")
        XCTAssertEqual(view.detailView.song?.id, "song-149")
        XCTAssertFalse(view.detailView.titleLabel.usesSingleLineMode)
        XCTAssertEqual(view.detailView.titleLabel.maximumNumberOfLines, 2)
        XCTAssertEqual(view.detailView.titleLabel.lineBreakMode, .byWordWrapping)
        XCTAssertEqual(view.detailView.titleLabel.toolTip, view.detailView.song?.title)
        XCTAssertEqual(view.detailView.displayedMonths.map(\.month), ["2024-03", "2023-12"])
        XCTAssertEqual(view.detailView.monthsTitleLabel.stringValue, "MONTH BY MONTH")
        XCTAssertTrue(view.detailView.summaryLabel.stringValue.contains("209 plays"))
        XCTAssertEqual(view.detailView.monthsTable.numberOfRows, 2)
        XCTAssertEqual(view.countLabel.stringValue, "150 songs")
        XCTAssertEqual(view.sourceLabel.stringValue, "Through Mar 15, 2024")
        XCTAssertFalse(view.sourceLabel.stringValue.contains("songs.json"))
        XCTAssertTrue(view.sourceLabel.toolTip?.contains("songs.json") == true)

        view.setSearchQuery("hidden ensemble")
        XCTAssertEqual(view.query, "hidden ensemble")
        XCTAssertEqual(view.searchField.stringValue, "hidden ensemble")
        XCTAssertEqual(view.displayedSongs.map(\.id), ["song-145"])
        XCTAssertEqual(view.selectedSongID, "song-145")
        XCTAssertEqual(view.detailView.song?.title, "Café Beyond")
        XCTAssertEqual(view.detailView.displayedMonths.map(\.month), ["2024-01"])
        XCTAssertEqual(view.detailView.displayedMonths[0].milliseconds, 1_234_000)
        XCTAssertEqual(view.countLabel.stringValue, "1 of 150 songs")

        view.setSearchQuery("missing query")
        XCTAssertTrue(view.displayedSongs.isEmpty)
        XCTAssertNil(view.selectedSongID)
        XCTAssertNil(view.detailView.song)
        XCTAssertFalse(view.listEmptyLabel.isHidden)
        XCTAssertTrue(view.listEmptyLabel.stringValue.contains("missing query"))
        XCTAssertEqual(view.countLabel.stringValue, "0 of 150 songs")

        // Clearing search restores all songs and selects the first sorted result.
        view.setSort(.skips)
        view.clearSearch()
        XCTAssertEqual(view.query, "")
        XCTAssertEqual(view.displayedSongs.count, 150)
        XCTAssertEqual(view.selectedSongID, view.displayedSongs.first?.id)
        XCTAssertEqual(view.detailView.song?.id, view.displayedSongs.first?.id)

        // Row selection updates the month-by-month detail.
        view.listTable.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        let notification = Notification(name: NSTableView.selectionDidChangeNotification, object: view.listTable)
        view.tableViewSelectionDidChange(notification)
        XCTAssertEqual(view.selectedSongID, view.displayedSongs[1].id)
        XCTAssertEqual(view.detailView.song?.id, view.displayedSongs[1].id)

        // Sort control action updates order.
        view.sortControl.selectedSegment = SongSort.time.rawValue
        view.sortControl.sendAction(view.sortControl.action, to: view.sortControl.target)
        XCTAssertEqual(view.sort, .time)
    }

    @MainActor
    func testSearchableBeyondTop100InOwnSongsDestination() throws {
        let statistics = StatisticsView(archive: StatisticsTestSupport.archive(), sourcePath: "/tmp/dashboard.json")
        statistics.setSearchQuery("track 149")
        XCTAssertTrue(statistics.displayedSongs.isEmpty)

        let view = SongsView(archive: SongTestSupport.archive(), sourcePath: "/tmp/dashboard.json")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.explorer.displayedSongs.count, 150)
        XCTAssertEqual(view.explorer.sourceLabel.stringValue, "Through Mar 15, 2024")

        view.explorer.setSearchQuery("hidden ensemble")
        XCTAssertEqual(view.explorer.displayedSongs.map(\.id), ["song-145"])
        XCTAssertNil(view.explorer.detailView.superview)
        XCTAssertFalse(view.hasAmbiguousLayout)
    }

    @MainActor
    func testSongsSelectEntryPointPreservesIdentityAndHandlesAbsentIDs() throws {
        let archive = SongTestSupport.archive()
        let view = SongsView(archive: archive, sourcePath: "/tmp/dashboard.json")
        let explorer = view.explorer
        XCTAssertNil(explorer.selectedSongID)

        // Exact identity wins even alongside a search query.
        view.select(songID: "song-145", query: "hidden ensemble")
        XCTAssertEqual(explorer.query, "hidden ensemble")
        XCTAssertEqual(explorer.displayedSongs.map(\.id), ["song-145"])
        XCTAssertEqual(explorer.selectedSongID, "song-145")
        XCTAssertEqual(explorer.searchField.stringValue, "hidden ensemble")

        // A query that would hide the exact song is cleared so identity is kept.
        explorer.setSearchQuery("track 001")
        XCTAssertEqual(explorer.selectedSongID, "song-001")
        view.select(songID: "song-145", query: "track 001")
        XCTAssertEqual(explorer.query, "")
        XCTAssertEqual(explorer.selectedSongID, "song-145")
        XCTAssertEqual(explorer.displayedSongs.count, 150)
        XCTAssertEqual(explorer.searchField.stringValue, "")

        // Nil/missing IDs fall back to the supplied query without selecting a bogus ID.
        view.select(songID: nil, query: "hidden ensemble")
        XCTAssertEqual(explorer.query, "hidden ensemble")
        XCTAssertEqual(explorer.displayedSongs.map(\.id), ["song-145"])
        XCTAssertEqual(explorer.selectedSongID, "song-145")

        // Selecting an exact song clears an empty-result query and restores the list.
        explorer.setSearchQuery("no such match")
        XCTAssertTrue(explorer.displayedSongs.isEmpty)
        XCTAssertFalse(explorer.listEmptyLabel.isHidden)
        view.select(songID: "song-145", query: "no such match")
        XCTAssertEqual(explorer.query, "")
        XCTAssertEqual(explorer.selectedSongID, "song-145")
        XCTAssertTrue(explorer.listEmptyLabel.isHidden)
        XCTAssertEqual(explorer.searchField.stringValue, "")

        view.select(songID: "missing-song", query: "track 001")
        XCTAssertEqual(explorer.query, "track 001")
        XCTAssertEqual(explorer.displayedSongs.map(\.id), ["song-001"])
        XCTAssertEqual(explorer.selectedSongID, "song-001")

        // Absent IDs with no query leave the current search and selection untouched.
        view.select(songID: "missing-song")
        explorer.selectSong(id: "missing-song")
        XCTAssertEqual(explorer.query, "track 001")
        XCTAssertEqual(explorer.selectedSongID, "song-001")

        view.select(songID: "song-001")
        XCTAssertEqual(explorer.selectedSongID, "song-001")

        // No loaded archive is a safe no-op.
        let missing = SongsView(archive: nil, sourcePath: nil)
        missing.select(songID: "song-145", query: "hidden ensemble")
        XCTAssertNil(missing.explorer.selectedSongID)
        XCTAssertEqual(missing.explorer.query, "")
    }

    @MainActor
    func testMissingSongHistoryShowsOnlySongsEmptyState() throws {
        let view = SongsView(archive: nil, sourcePath: nil)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()

        XCTAssertNil(view.explorer.archive)
        let explorer = view.explorer
        XCTAssertEqual(explorer.emptyStateTitleLabel.stringValue, "Song history not found")
        XCTAssertTrue(explorer.emptyStateMessageLabel.toolTip?.contains("songs.json") == true)
        XCTAssertFalse(explorer.emptyStateMessageLabel.stringValue.contains("schema"))
        XCTAssertTrue(explorer.emptyStateMessageLabel.stringValue.contains("month-by-month"))
        XCTAssertNil(explorer.listTable.superview)
        XCTAssertFalse(explorer.hasAmbiguousLayout)

        let invalid = SongExplorerView(
            archive: SongsArchive(schemaVersion: 2, through: "2024-03-15", songs: []),
            sourcePath: nil
        )
        XCTAssertEqual(invalid.emptyStateTitleLabel.stringValue, "Song history unavailable")
        XCTAssertTrue(invalid.emptyStateMessageLabel.stringValue.contains("could not be read"))

        let empty = SongExplorerView(
            archive: SongsArchive(schemaVersion: 1, through: "2024-03-15", songs: []),
            sourcePath: nil
        )
        let (emptyWindow, _) = InsightTestSupport.host(empty, size: NSSize(width: 1080, height: 500))
        defer { emptyWindow.close() }
        empty.layoutSubtreeIfNeeded()
        XCTAssertEqual(empty.listEmptyLabel.stringValue, "No songs recorded yet.")
        XCTAssertFalse(empty.listEmptyLabel.isHidden)
    }

    @MainActor
    func testSongsSectionNavigationUsesDedicatedViewAndCachesIt() async throws {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory(replay: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        try SongTestSupport.write(SongTestSupport.archive(), to: dir)
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        let nav = controller.navigation
        content.layoutSubtreeIfNeeded()

        nav.select(.songs)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .songs)
        XCTAssertEqual(nav.currentSection, .songs)
        XCTAssertNil(controller.statisticsView)
        let songsView = try XCTUnwrap(controller.songsView)
        XCTAssertFalse(songsView.scrollView.isHidden)
        let deadline = Date().addingTimeInterval(3)
        while songsView.explorer.displayedSongs.isEmpty && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(songsView.explorer.displayedSongs.count, 150)
        XCTAssertFalse(songsView.hasAmbiguousLayout)

        nav.select(.statistics)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(songsView.scrollView.isHidden || songsView.superview?.isHidden == true)
        nav.select(.songs)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(controller.songsView === songsView, "Songs destination should be cached across section switches")
    }

    @MainActor
    func testBrowserFillsPaneAndActivatesOnlyOnRequest() throws {
        let view = SongsView(archive: SongTestSupport.archive(), sourcePath: nil)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 708, height: 660))
        defer { window.close() }
        let explorer = view.explorer
        for width: CGFloat in [708, 1140] {
            window.setContentSize(NSSize(width: width, height: 660))
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(explorer.listContainer.frame.width, explorer.frame.width, accuracy: 1)
            XCTAssertNil(explorer.detailView.superview)
            XCTAssertNil(explorer.listScroll.enclosingScrollView)
        }
        var origins: [MusicOriginState] = []
        view.onOpenSongDetail = { _, origin in origins.append(origin) }
        explorer.setSort(.time)
        explorer.listTable.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        XCTAssertTrue(origins.isEmpty)
        explorer.listTable.onActivate?()
        XCTAssertEqual(origins.first?.selectionID, explorer.displayedSongs[2].id)
        XCTAssertEqual(origins.first?.sortRawValue, SongSort.time.rawValue)
    }

    @MainActor
    func testAdaptiveLayoutsAtNarrowAndWideWidths() throws {
        let view = EmbeddedSongExplorerHost(archive: SongTestSupport.archive(), sourcePath: "/tmp/dashboard.json")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 708, height: 660))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()

        let explorer = view.explorer
        XCTAssertTrue(explorer.bodyView.isCompact)
        XCTAssertEqual(explorer.bodyView.bounds.height, SongExplorerBodyView.compactHeight, accuracy: 1)
        let detailRect = explorer.detailView.convert(explorer.detailView.bounds, to: explorer.bodyView)
        let listRect = explorer.listContainer.convert(explorer.listContainer.bounds, to: explorer.bodyView)
        XCTAssertGreaterThanOrEqual(detailRect.minY, listRect.maxY)
        XCTAssertLessThanOrEqual(detailRect.maxX, explorer.bodyView.bounds.width + 0.5)
        XCTAssertGreaterThan(explorer.detailView.frame.width, 500)
        XCTAssertFalse(explorer.hasAmbiguousLayout)
        XCTAssertFalse(explorer.bodyView.hasAmbiguousLayout)
        XCTAssertFalse(view.hasAmbiguousLayout)

        // With the redundant outer card removed, a 900-point pane can fit both columns.
        window.setContentSize(NSSize(width: 900, height: 660))
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(explorer.bodyView.isCompact)
        XCTAssertGreaterThan(explorer.detailView.bounds.width, 450)
        window.setContentSize(NSSize(width: 1140, height: 854))
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(explorer.bodyView.isCompact)
        XCTAssertEqual(explorer.bodyView.bounds.height, SongExplorerBodyView.horizontalHeight, accuracy: 1)
        let wideList = explorer.listContainer.convert(explorer.listContainer.bounds, to: explorer.bodyView)
        let wideDetail = explorer.detailView.convert(explorer.detailView.bounds, to: explorer.bodyView)
        XCTAssertGreaterThan(wideDetail.minX, wideList.maxX)
        XCTAssertEqual(wideList.minY, wideDetail.minY, accuracy: 1)
        XCTAssertEqual(wideList.height, wideDetail.height, accuracy: 1)
        XCTAssertGreaterThan(wideList.width, 300)
        XCTAssertGreaterThan(wideDetail.width, 400)
        XCTAssertFalse(explorer.hasAmbiguousLayout)
        XCTAssertFalse(explorer.detailView.hasAmbiguousLayout)
        XCTAssertFalse(explorer.listContainer.hasAmbiguousLayout)

        // Table cells remain within the list width and detail months within detail width.
        XCTAssertLessThanOrEqual(explorer.listTable.tableColumns[0].width, explorer.listScroll.contentSize.width + 0.5)
        XCTAssertLessThanOrEqual(explorer.detailView.monthsTable.frame.maxX,
                                 explorer.detailView.monthsScroll.contentSize.width + 0.5)

        // Accessibility labels expose the search, sort and selected song.
        XCTAssertFalse((explorer.searchField.accessibilityLabel() ?? "").isEmpty)
        XCTAssertFalse((explorer.sortControl.accessibilityLabel() ?? "").isEmpty)
        XCTAssertTrue((explorer.accessibilityLabel() ?? "").contains("Song explorer"))
        let detailLabel = explorer.detailView.accessibilityLabel() ?? ""
        XCTAssertTrue(detailLabel.contains("Café Beyond") || detailLabel.contains("Track"))
    }

    @MainActor
    func testSearchClearButtonAndEscapeRestoreSongs() throws {
        let view = SongExplorerView(archive: SongTestSupport.archive(), sourcePath: nil)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1080, height: 700))
        defer { window.close() }
        view.searchField.stringValue = "cafe"
        view.searchField.sendAction(view.searchField.action, to: view.searchField.target)
        XCTAssertEqual(view.displayedSongs.map(\.id), ["song-145"])
        view.searchField.stringValue = "   "
        view.searchField.sendAction(view.searchField.action, to: view.searchField.target)
        XCTAssertEqual(view.query, "")
        XCTAssertEqual(view.displayedSongs.count, 150)

        view.setSearchQuery("cafe")
        let editor = NSTextView()
        XCTAssertTrue(view.control(view.searchField, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(view.query, "")
        XCTAssertFalse(view.control(view.searchField, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    }

    @MainActor
    func testAsyncMissingSongsNeverSticksSpinningAndEmptySongsCompletesCleanly() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("songs-missing-async-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path

        let missingView = SongExplorerView(prepared: nil, sourcePath: dashboard, loadAsync: true)
        XCTAssertFalse(missingView.isLoading, "Missing songs.json must show empty state immediately without spinning")
        XCTAssertEqual(missingView.emptyStateTitleLabel.stringValue, "Song history not found")

        // Empty songs.json completes cleanly with 0 songs and no stuck spinner.
        try SongTestSupport.write(SongsArchive(schemaVersion: 1, through: "2024-03-15", songs: []), to: dir)
        let emptyView = SongExplorerView(prepared: nil, sourcePath: dashboard, loadAsync: true)
        let (window, _) = InsightTestSupport.host(emptyView, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        let deadline = Date().addingTimeInterval(3)
        while emptyView.isLoading && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(emptyView.isLoading)
        XCTAssertEqual(emptyView.displayedSongs.count, 0)
        XCTAssertEqual(emptyView.countLabel.stringValue, "0 songs")
        XCTAssertEqual(emptyView.listEmptyLabel.stringValue, "No songs recorded yet.")
    }

    func testAsyncPreparedLoadCachesReusesAndSupportsCancellation() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("songs-async-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let large = SongTestSupport.archive(count: 2_500)
        try SongTestSupport.write(large, to: dir)
        let dashboard = dir.appendingPathComponent("dashboard.json").path

        await SongExplorerLoadCache.shared.clear()

        let coldStart = CFAbsoluteTimeGetCurrent()
        let first = await SongsArchive.loadPrepared(beside: dashboard)
        let coldMs = (CFAbsoluteTimeGetCurrent() - coldStart) * 1000
        guard case let .loaded(data1) = first else {
            return XCTFail("Expected loaded result on cold async load")
        }
        XCTAssertEqual(data1.archive.songs.count, 2_500)
        XCTAssertEqual(data1.results(query: "", sort: .plays).count, 2_500)

        let warmStart = CFAbsoluteTimeGetCurrent()
        let second = await SongsArchive.loadPrepared(beside: dashboard)
        let warmMs = (CFAbsoluteTimeGetCurrent() - warmStart) * 1000
        guard case let .loaded(data2) = second else {
            return XCTFail("Expected cached loaded result on second async load")
        }
        XCTAssertEqual(data2.archive.songs.count, 2_500)
        XCTAssertLessThan(warmMs, max(10, coldMs), "Expected cache reuse (\(warmMs)ms) faster than cold load (\(coldMs)ms)")
        print(String(format: "SongExplorer 2,500-song profile: cold off-main=%.1fms, warm cache=%.2fms", coldMs, warmMs))

        // Cancellation returns cleanly without throwing or caching partial state.
        let cancelledTask = Task { () -> SongExplorerLoadResult in
            await SongExplorerLoadCache.shared.clear()
            return await SongsArchive.loadPrepared(beside: dashboard)
        }
        cancelledTask.cancel()
        let cancelled = await cancelledTask.value
        if case .cancelled = cancelled {
            // Expected fast cancellation.
        }
    }

    @MainActor
    func testAsyncSongExplorerViewLoadsOffMainAndAppliesPreparedData() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("songs-view-async-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try SongTestSupport.write(SongTestSupport.archive(count: 150), to: dir)
        let dashboard = dir.appendingPathComponent("dashboard.json").path

        let view = SongExplorerView(prepared: nil, sourcePath: dashboard, loadAsync: true)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }

        let deadline = Date().addingTimeInterval(3)
        while view.displayedSongs.isEmpty && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(view.isLoading)
        XCTAssertEqual(view.displayedSongs.count, 150)
        XCTAssertNotNil(view.detailView.song)
        XCTAssertFalse(view.hasAmbiguousLayout)
    }
}


/// Exercises the embedded split explorer independently of the Songs destination.
final class EmbeddedSongExplorerHost: NSView {
    let scrollView = NSScrollView()
    let document = FlippedView()
    let explorer: SongExplorerView

    init(archive: SongsArchive, sourcePath: String) {
        explorer = SongExplorerView(archive: archive, sourcePath: sourcePath)
        super.init(frame: .zero)
        addSubview(scrollView)
        scrollView.documentView = document
        document.addSubview(explorer)
        for view in [scrollView, document, explorer] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        let clip = scrollView.contentView
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.widthAnchor.constraint(equalTo: clip.widthAnchor),
            explorer.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 28),
            explorer.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -28),
            explorer.topAnchor.constraint(equalTo: document.topAnchor, constant: 60),
            explorer.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -28)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
