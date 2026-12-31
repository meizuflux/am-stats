import AppKit
import DuckDB
import XCTest
@testable import ListeningHistory

final class YearPeriodNavigationTests: XCTestCase {
    private static let sharedDashboardURL: URL = {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("year-period-nav-shared-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var rows: [DashboardRow] = []
        for year in 2020...2024 {
            for month in 1...12 {
                let date = CivilDate(year: year, month: month, day: 15)
                if date.isoString > "2024-03-15" { continue }
                rows.append(DashboardRow(date: date.isoString, artist: "Artist A", genre: "Pop", milliseconds: 600_000))
            }
        }
        rows.append(DashboardRow(date: "2024-02-15", artist: "Artist B", genre: "Rock", milliseconds: 300_000))
        let dbURL = dir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        try! DuckDBTestFixture.writeDashboardDatabase(to: dbURL, endDate: "2024-03-15", rows: rows)
        return dbURL
    }()

    @MainActor
    private func makeController(
        sessionStore: SessionStateStore = .shared,
        settings: AppSettings = .shared
    ) throws -> (DashboardWindowController, NSWindow, NSView, URL) {
        _ = NSApplication.shared
        let dbURL = Self.sharedDashboardURL
        let unusedDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("year-period-nav-unused-\(UUID().uuidString)", isDirectory: true)
        let store = DashboardStore.load(path: dbURL.path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store, sessionStore: sessionStore, settings: settings)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        return (controller, window, content, unusedDir)
    }

    @MainActor
    func testYearMonthDayNavigationEscapeBackForwardAndShortcuts() throws {
        // Run all stateless navigation invariants on one controller to avoid 10 redundant window setups.
        let (controller, window, content, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        let shell = try XCTUnwrap(window as? DashboardWindow)
        let escape = escapeEvent(window: window)
        let dateButton = controller.homeHeaderView.dateButton
        let onShortcut = try XCTUnwrap(shell.onShortcut)

        // 1. Back/forward across sections, month, and day.
        controller.setCustomRange(days: 180)
        controller.drillIntoMonth(year: 2024, month: 2, selectDayISO: "2024-02-15")
        controller.navigation.select(.songs)
        controller.navigation.select(.library)
        XCTAssertTrue(controller.navigation.backButton.isEnabled)
        XCTAssertFalse(controller.navigation.forwardButton.isEnabled)
        controller.navigation.backButton.performClick(nil)
        XCTAssertTrue(controller.navigation.forwardButton.isEnabled)
        XCTAssertEqual(controller.currentSection, .songs)
        XCTAssertTrue(shell.onNavigateBack?() == true)
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertEqual(controller.store.period?.startMonth, 2)
        XCTAssertEqual(controller.selectedDayISO, "2024-02-15")
        XCTAssertTrue(shell.onNavigateBack?() == true)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertTrue(shell.onNavigateForward?() == true)
        XCTAssertEqual(controller.selectedDayISO, "2024-02-15")
        XCTAssertTrue(shell.onNavigateForward?() == true)
        XCTAssertEqual(controller.currentSection, .songs)
        controller.navigation.select(.artists)
        XCTAssertFalse(shell.onNavigateForward?() == true)

        // 2. Forward restores month/day until a new range is picked.
        controller.navigation.select(.overview)
        controller.setCustomRange(days: 180)
        XCTAssertFalse(dateButton.isHidden)
        controller.drillIntoMonth(year: 2024, month: 2, selectDayISO: "2024-02-15")
        XCTAssertTrue(controller.stepBack())
        XCTAssertTrue(controller.stepBack())
        XCTAssertEqual(controller.store.customDayCount, 180)
        XCTAssertTrue(controller.stepForward())
        XCTAssertEqual(controller.store.period?.startMonth, 2)
        XCTAssertNil(controller.makeMusicOrigin().selectedDayISO)
        XCTAssertTrue(controller.stepForward())
        XCTAssertEqual(controller.makeMusicOrigin().selectedDayISO, "2024-02-15")
        XCTAssertTrue(controller.stepBack())
        controller.chooseDateRange(try XCTUnwrap(dateButton.menu?.item(withTag: 7)))
        XCTAssertEqual(controller.store.selectedRange, .days7)
        XCTAssertFalse(controller.stepForward())

        // 3. Direct month from Overview returns without inventing a year.
        controller.setCustomRange(days: 180)
        controller.drillIntoMonth(year: 2024, month: 2)
        XCTAssertEqual(controller.store.period?.kind, .month)
        XCTAssertTrue(controller.stepBack())
        XCTAssertNil(controller.store.period)
        XCTAssertEqual(controller.store.customDayCount, 180)
        XCTAssertFalse(controller.stepBack())

        // 4. Day -> month -> year Escape and Back share order.
        controller.navigation.select(.years, preferredYear: 2023)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .years)
        XCTAssertEqual(controller.store.period?.title, "2023")
        XCTAssertFalse(controller.calendarJournalView.isHidden)
        controller.calendarJournalView.onSelectMonth?(2023, 2)
        XCTAssertEqual(controller.store.period?.title, "Feb 2023")
        XCTAssertTrue(controller.selectDay("2023-02-15"))
        XCTAssertTrue(controller.calendarJournalView.isInspectorOpen)
        window.keyDown(with: escape)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertFalse(controller.calendarJournalView.inspectorView.selectedDayISO != nil)
        XCTAssertEqual(controller.store.period?.title, "Feb 2023")
        window.keyDown(with: escape)
        XCTAssertEqual(controller.store.period?.title, "2023")
        controller.calendarJournalView.onSelectMonth?(2023, 2)
        XCTAssertTrue(controller.selectDay("2023-02-15"))
        XCTAssertTrue(controller.stepBack())
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertEqual(controller.store.period?.title, "Feb 2023")
        XCTAssertTrue(controller.stepBack())
        XCTAssertEqual(controller.store.period?.title, "2023")

        // 5. Calendar Escape clears day -> year before artist filter.
        controller.navigation.select(.years, preferredYear: 2024)
        let journal = controller.calendarJournalView
        journal.onSelectMonth?(2024, 2)
        XCTAssertTrue(controller.selectDay("2024-02-15"))
        controller.toggleArtist("Artist A")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist A")
        journal.metalView.keyDown(with: escape)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertEqual(controller.store.period?.title, "Feb 2024")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist A")
        journal.metalView.keyDown(with: escape)
        XCTAssertEqual(controller.store.period?.title, "2024")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist A")
        journal.metalView.keyDown(with: escape)
        XCTAssertNil(controller.store.snapshot.selectedArtist)
        XCTAssertEqual(controller.currentSection, .years)

        // 6. Overview custom range + artist survive Calendar visit.
        controller.navigation.select(.overview)
        controller.setCustomRange(days: 1200)
        controller.toggleArtist("Artist B")
        XCTAssertEqual(controller.store.snapshot.chartGranularity, .year)
        controller.navigation.select(.years, preferredYear: 2023)
        XCTAssertNil(controller.store.snapshot.selectedArtist)
        controller.navigation.select(.overview)
        XCTAssertNil(controller.store.period)
        XCTAssertEqual(controller.store.selectedRange, .custom)
        XCTAssertEqual(controller.store.customDayCount, 1200)
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist B")
        XCTAssertEqual(controller.store.snapshot.totalMilliseconds, 300_000)

        // 7. Escape exits section before clearing day and artist.
        controller.toggleArtist("Artist B")
        controller.toggleArtist("Artist A")
        XCTAssertTrue(controller.selectDay("2024-03-15"))
        controller.navigation.select(.songs)
        window.keyDown(with: escape)
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertEqual(controller.selectedDayISO, "2024-03-15")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist A")
        window.keyDown(with: escape)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist A")
        window.keyDown(with: escape)
        XCTAssertNil(controller.store.snapshot.selectedArtist)

        // 8. Range and reset clear drilled period and back state.
        controller.setRange(.allTime)
        controller.drillIntoYear(2023)
        XCTAssertEqual(controller.store.period?.title, "2023")
        controller.setRange(.days7)
        XCTAssertNil(controller.store.period)
        XCTAssertEqual(controller.store.selectedRange, .days7)
        XCTAssertFalse(controller.periodNavigation.drilledFromOverview)
        controller.setRange(.allTime)
        controller.drillIntoYear(2023)
        controller.drillIntoMonth(year: 2023, month: 2)
        controller.resetView()
        XCTAssertEqual(controller.store.period, controller.homeYear)
        XCTAssertEqual(controller.store.selectedRange, .allTime)
        XCTAssertFalse(controller.periodNavigation.drilledFromOverview)

        // 9. Escape pops priorSections and Forward restores See All query.
        controller.navigation.select(.songs)
        controller.navigation.select(.library)
        XCTAssertTrue(controller.handleEscape())
        XCTAssertEqual(controller.currentSection, .songs)
        XCTAssertTrue(controller.handleEscape())
        XCTAssertEqual(controller.currentSection, .overview)
        let songs = [
            SongRecord(id: "s1", title: "Track One", artist: "Artist Alpha", months: [
                SongMonth(month: "2024-03", plays: 10, skips: 0, milliseconds: 60_000)
            ]),
            SongRecord(id: "s2", title: "Track Two", artist: "Artist Beta", months: [
                SongMonth(month: "2024-03", plays: 5, skips: 0, milliseconds: 60_000)
            ])
        ]
        controller.homeRankings.load(SongsArchive(schemaVersion: 2, through: "2024-03-15", songs: songs))
        controller.setRange(.allTime)
        controller.homeRankings.expand(.songs, query: "alpha")
        XCTAssertTrue(shell.onNavigateBack?() == true)
        XCTAssertNil(controller.homeRankings.expanded)
        XCTAssertTrue(shell.onNavigateForward?() == true)
        XCTAssertEqual(controller.homeRankings.expanded, .songs)
        XCTAssertEqual(controller.homeRankings.expandedQuery, "alpha")

        // 10. Range shortcuts apply on Overview and are ignored on Calendar.
        _ = shell.onNavigateBack?()
        for (shortcutRange, expected) in [(TimeRange.days7, TimeRange.days7), (.days30, .days30), (.days90, .days90), (.allTime, .allTime)] {
            XCTAssertTrue(onShortcut(.range(shortcutRange)))
            XCTAssertEqual(controller.store.selectedRange, expected)
            XCTAssertEqual(controller.currentSection, .overview)
        }
        XCTAssertTrue(onShortcut(.range(.days30)))
        controller.navigation.select(.years, preferredYear: 2023)
        let calendarPeriod = controller.store.period
        for range in [TimeRange.days7, .days30, .days90, .allTime] {
            XCTAssertFalse(onShortcut(.range(range)))
            XCTAssertEqual(controller.currentSection, .years)
            XCTAssertEqual(controller.store.period, calendarPeriod)
        }
        controller.navigation.select(.overview)
        XCTAssertNil(controller.store.period)
        XCTAssertEqual(controller.store.selectedRange, .days30)
    }

    @MainActor
    private func escapeEvent(window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        )!
    }

    @MainActor
    func testSavedHomeYearAndMonthDrillPersistAcrossSessionRestore() throws {
        let suite = "YearPeriodNavigationTests.session.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settingsSuite = "YearPeriodNavigationTests.settings.\(UUID().uuidString)"
        let settingsDefaults = try XCTUnwrap(UserDefaults(suiteName: settingsSuite))
        defer { settingsDefaults.removePersistentDomain(forName: settingsSuite) }
        let sessions = SessionStateStore(defaults: defaults)
        let settings = AppSettings(defaults: settingsDefaults)

        let (first, window, content, dir) = try makeController(sessionStore: sessions, settings: settings)
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        let firstDateButton = first.homeHeaderView.dateButton
        first.chooseHomeYear(try XCTUnwrap(firstDateButton.menu?.item(withTag: 2023)))
        XCTAssertEqual(firstDateButton.item(at: 0)?.title, "2023")
        let calendar = try XCTUnwrap(firstDateButton.menu?.item(withTitle: "Browse Calendar…"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(calendar.action), to: calendar.target, from: calendar))
        XCTAssertEqual(first.currentSection, .years)
        XCTAssertEqual(first.store.period?.startYear, 2023)
        first.drillIntoYear(2022)
        first.saveSessionState()

        let (second, other, _, otherDir) = try makeController(sessionStore: sessions, settings: settings)
        defer { other.close(); try? FileManager.default.removeItem(at: otherDir) }
        XCTAssertEqual(second.store.period?.startYear, 2022)
        second.navigation.select(.overview)
        XCTAssertEqual(second.store.period?.startYear, 2023)
        second.resetView()
        second.navigation.select(.years)
        second.navigation.select(.overview)
        XCTAssertEqual(second.store.period?.startYear, 2023)
        XCTAssertEqual(second.store.selectedRange, .allTime)

        // Month drill persists parent year across session restore.
        first.navigation.select(.years)
        content.layoutSubtreeIfNeeded()
        first.calendarJournalView.onSelectMonth?(2024, 2)
        XCTAssertEqual(first.store.period?.title, "Feb 2024")
        let parent = try XCTUnwrap(ListeningPeriod.year(2024, in: first.store))
        let state = try XCTUnwrap(first.currentSessionState())
        XCTAssertEqual(state.overviewPeriod?.kind, "year")
        XCTAssertEqual(state.overviewPeriod?.lowerDay, parent.days.lowerBound)
        XCTAssertEqual(state.overviewPeriod?.upperDay, parent.days.upperBound)
        first.saveSessionState()

        let (third, thirdWindow, _, thirdDir) = try makeController(sessionStore: sessions, settings: settings)
        defer { thirdWindow.close(); try? FileManager.default.removeItem(at: thirdDir) }
        XCTAssertEqual(third.currentSection, .years)
        XCTAssertEqual(third.store.period?.title, "2024")
        XCTAssertEqual(third.store.period?.kind, .year)
    }

    @MainActor
    func testBackToDiscardedSongsViewReplaysQuerySortAndSelectionWhenArchiveLoads() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("year-period-songs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = SongTestSupport.archive(count: 10)
        let dbURL = dir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        let doc = try JSONDecoder().decode(
            DashboardDocument.self,
            from: Data(contentsOf: InsightTestSupport.dashboardJSONFixtureURL)
        )
        try DuckDBTestFixture.writeDashboardDatabase(
            to: dbURL,
            endDate: doc.endDate,
            rows: doc.rows,
            songs: (through: try XCTUnwrap(archive.through), records: archive.songs)
        )
        let store = DashboardStore.load(path: dbURL.path)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        defer { window.close() }

        controller.navigation.select(.songs)
        let initialSongs = try XCTUnwrap(controller.songsView)
        if initialSongs.explorer.archive == nil {
            let loaded = expectation(description: "initial songs archive loaded")
            let previous = initialSongs.explorer.onArchiveUpdated
            initialSongs.explorer.onArchiveUpdated = { archive in
                previous?(archive)
                loaded.fulfill()
            }
            await fulfillment(of: [loaded], timeout: 5)
            initialSongs.explorer.onArchiveUpdated = previous
        }
        XCTAssertNotNil(initialSongs.explorer.archive)
        initialSongs.explorer.setSort(.skips)
        initialSongs.explorer.setSearchQuery("track 00")
        let targetID = try XCTUnwrap(initialSongs.explorer.displayedSongs.first?.id)
        initialSongs.explorer.selectSong(id: targetID)

        controller.navigation.select(.overview)
        controller.songsView?.removeFromSuperview()
        controller.songsView = nil

        XCTAssertTrue(controller.traverseSections(forward: false))
        XCTAssertEqual(controller.currentSection, .songs)
        let rebuilt = try XCTUnwrap(controller.songsView)
        if rebuilt.explorer.archive == nil {
            let reloaded = expectation(description: "rebuilt songs archive loaded")
            let previous = rebuilt.explorer.onArchiveUpdated
            rebuilt.explorer.onArchiveUpdated = { archive in
                previous?(archive)
                reloaded.fulfill()
            }
            await fulfillment(of: [reloaded], timeout: 5)
            rebuilt.explorer.onArchiveUpdated = previous
        }
        XCTAssertNotNil(rebuilt.explorer.archive)
        XCTAssertEqual(rebuilt.explorer.sort, .skips)
        XCTAssertEqual(rebuilt.explorer.query, "track 00")
        XCTAssertEqual(rebuilt.explorer.selectedSongID, targetID)
    }

}
