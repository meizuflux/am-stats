import AppKit
import XCTest
@testable import ListeningHistory

final class YearPeriodNavigationTests: XCTestCase {
    @MainActor
    private func makeController(
        sessionStore: SessionStateStore = .shared,
        settings: AppSettings = .shared
    ) throws -> (DashboardWindowController, NSWindow, NSView, URL) {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("year-period-nav-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var rows: [[String: Any]] = []
        for year in 2020...2024 {
            for month in 1...12 {
                let date = CivilDate(year: year, month: month, day: 15)
                if date.isoString > "2024-03-15" { continue }
                rows.append([
                    "date": date.isoString, "artist": "Artist A", "genre": "Pop",
                    "milliseconds": 600_000
                ])
            }
        }
        rows.append([
            "date": "2024-02-15", "artist": "Artist B", "genre": "Rock",
            "milliseconds": 300_000
        ])
        let json: [String: Any] = ["schemaVersion": 1, "endDate": "2024-03-15", "rows": rows]
        try JSONSerialization.data(withJSONObject: json).write(to: dir.appendingPathComponent("dashboard.json"))
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store, sessionStore: sessionStore, settings: settings)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        return (controller, window, content, dir)
    }

    @MainActor
    func testBackThroughSectionsRestoresCalendarAndForwardBranch() throws {
        let (controller, window, _, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        let shell = try XCTUnwrap(window as? DashboardWindow)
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
    }

    @MainActor
    func testForwardRestoresMonthAndDayUntilNewRange() throws {
        let (controller, window, _, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        controller.setCustomRange(days: 180)
        let dateButton = try XCTUnwrap(controller.unifiedTopBar?.dateButton)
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
        let week = try XCTUnwrap(dateButton.menu?.item(withTag: 7))
        controller.chooseDateRange(week)
        XCTAssertEqual(controller.store.selectedRange, .days7)
        XCTAssertFalse(controller.stepForward())
    }

    @MainActor
    func testSavedHomeYearIsIndependentOfYearsSelection() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sessions = SessionStateStore(defaults: defaults)
        let (first, window, _, dir) = try makeController(sessionStore: sessions)
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        let firstDateButton = try XCTUnwrap(first.unifiedTopBar?.dateButton)
        first.chooseHomeYear(try XCTUnwrap(firstDateButton.menu?.item(withTag: 2023)))
        XCTAssertEqual(firstDateButton.item(at: 0)?.title, "2023")
        XCTAssertFalse(try XCTUnwrap(first.navigation.button(for: .years)).isHidden)
        let calendar = try XCTUnwrap(firstDateButton.menu?.item(withTitle: "Browse Calendar…"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(calendar.action), to: calendar.target, from: calendar))
        XCTAssertEqual(first.currentSection, .years)
        XCTAssertEqual(first.store.period?.startYear, 2023)
        XCTAssertFalse(try XCTUnwrap(first.navigation.button(for: .years)).isHidden)
        first.drillIntoYear(2022)
        first.saveSessionState()
        let (second, other, _, otherDir) = try makeController(sessionStore: sessions)
        defer { other.close(); try? FileManager.default.removeItem(at: otherDir) }
        XCTAssertEqual(second.store.period?.startYear, 2022)
        second.navigation.select(.overview)
        XCTAssertEqual(second.store.period?.startYear, 2023)
        second.resetView()
        second.navigation.select(.years)
        second.navigation.select(.overview)
        XCTAssertEqual(second.store.period?.startYear, 2023)
        XCTAssertEqual(second.store.selectedRange, .allTime)
    }

    @MainActor
    func testDirectMonthFromOverviewReturnsWithoutInventingYear() throws {
        let (controller, window, _, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        controller.setCustomRange(days: 180)
        controller.drillIntoMonth(year: 2024, month: 2)
        XCTAssertEqual(controller.store.period?.kind, .month)
        XCTAssertTrue(controller.stepBack())
        XCTAssertNil(controller.store.period)
        XCTAssertEqual(controller.store.customDayCount, 180)
        XCTAssertFalse(controller.stepBack())
    }

    @MainActor
    private func descendants<T: NSView>(of view: NSView, as type: T.Type) -> [T] {
        var result: [T] = []
        if let match = view as? T { result.append(match) }
        for sub in view.subviews { result.append(contentsOf: descendants(of: sub, as: type)) }
        return result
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
    func testDayToMonthToYearReturnAndBackButtonShareClearDayOrder() throws {
        let (controller, window, content, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }

        controller.navigation.select(.years, preferredYear: 2023)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .years)
        XCTAssertEqual(controller.store.period?.title, "2023")
        XCTAssertFalse(controller.calendarJournalView.isHidden)
        controller.calendarJournalView.onSelectMonth?(2023, 2)
        XCTAssertEqual(controller.store.period?.title, "Feb 2023")
        XCTAssertTrue(controller.selectDay("2023-02-15"))
        XCTAssertTrue(controller.calendarJournalView.isInspectorOpen)

        let escape = escapeEvent(window: window)
        window.keyDown(with: escape)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertFalse(controller.calendarJournalView.inspectorView.selectedDayISO != nil)
        XCTAssertEqual(controller.store.period?.title, "Feb 2023")

        window.keyDown(with: escape)
        XCTAssertEqual(controller.store.period?.title, "2023")

        // Stepping back via controller shares the same day -> month -> year sequence.
        controller.calendarJournalView.onSelectMonth?(2023, 2)
        XCTAssertEqual(controller.store.period?.title, "Feb 2023")
        XCTAssertTrue(controller.selectDay("2023-02-15"))
        XCTAssertTrue(controller.stepBack())
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertEqual(controller.store.period?.title, "Feb 2023")
        XCTAssertTrue(controller.stepBack())
        XCTAssertEqual(controller.store.period?.title, "2023")
    }

    @MainActor
    func testCalendarEscapeClearsDayThenReturnsToYearBeforeArtistFilter() throws {
        let (controller, window, content, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }

        controller.navigation.select(.years)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .years)
        let journal = controller.calendarJournalView

        journal.onSelectMonth?(2024, 2)
        XCTAssertEqual(controller.store.period?.title, "Feb 2024")
        XCTAssertTrue(controller.selectDay("2024-02-15"))
        controller.toggleArtist("Artist A")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist A")

        let escape = escapeEvent(window: window)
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
        XCTAssertEqual(controller.store.period?.title, "2024")
    }

    @MainActor
    func testEmptyMonthKeepsArtistContextAndBackToYear() throws {
        let (controller, window, content, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }

        controller.navigation.select(.years)
        content.layoutSubtreeIfNeeded()
        let journal = controller.calendarJournalView

        journal.onSelectMonth?(2024, 2)
        controller.toggleArtist("Artist B")
        XCTAssertEqual(controller.store.period?.title, "Feb 2024")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist B")
        content.layoutSubtreeIfNeeded()

        // Artist B has no listening in January; the filter and calendar context stay.
        journal.onSelectMonth?(2024, 1)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.store.period?.title, "Jan 2024")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist B")
        XCTAssertEqual(controller.store.snapshot.totalMilliseconds, 0)
        XCTAssertEqual(journal.dataset.artistName, "Artist B")

        XCTAssertTrue(controller.stepBack())
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.store.period?.title, "2024")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist B")
        XCTAssertGreaterThan(controller.store.snapshot.totalMilliseconds, 0)
        XCTAssertEqual(journal.dataset.artistName, "Artist B")
        XCTAssertGreaterThan(journal.dataset.scale.maxMilliseconds, 0)
    }

    @MainActor
    func testEscapePrecedenceStillExitsSectionBeforeClearingDayAndFilter() throws {
        let (controller, window, _, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }

        controller.toggleArtist("Artist A")
        XCTAssertTrue(controller.selectDay("2024-03-15"))
        controller.navigation.select(.songs)
        XCTAssertEqual(controller.currentSection, .songs)

        let escape = escapeEvent(window: window)
        window.keyDown(with: escape)
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertEqual(controller.selectedDayISO, "2024-03-15")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist A")

        window.keyDown(with: escape)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist A")

        window.keyDown(with: escape)
        XCTAssertNil(controller.store.snapshot.selectedArtist)
    }

    @MainActor
    func testOverviewCustomRangeAndArtistRestoreAfterCalendarVisit() throws {
        let (controller, window, _, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }

        controller.setCustomRange(days: 1200)
        controller.toggleArtist("Artist B")
        XCTAssertEqual(controller.store.snapshot.chartGranularity, .year)
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist B")

        // Visiting Calendar switches to a year period where Artist B has no time.
        controller.navigation.select(.years, preferredYear: 2023)
        XCTAssertEqual(controller.store.period?.title, "2023")
        XCTAssertNil(controller.store.snapshot.selectedArtist)

        // Returning Home restores the custom range and artist filter intact.
        controller.navigation.select(.overview)
        XCTAssertNil(controller.store.period)
        XCTAssertEqual(controller.store.selectedRange, .custom)
        XCTAssertEqual(controller.store.customDayCount, 1200)
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist B")
        XCTAssertEqual(controller.store.snapshot.totalMilliseconds, 300_000)
    }

    @MainActor
    func testMonthDrillPersistsParentYearAcrossSessionRestore() throws {
        let suite = "YearPeriodNavigationTests.session.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settingsSuite = "YearPeriodNavigationTests.settings.\(UUID().uuidString)"
        let settingsDefaults = UserDefaults(suiteName: settingsSuite)!
        defer { settingsDefaults.removePersistentDomain(forName: settingsSuite) }
        let sessionStore = SessionStateStore(defaults: defaults)
        let settings = AppSettings(defaults: settingsDefaults)

        let (first, window, content, dir) = try makeController(sessionStore: sessionStore, settings: settings)
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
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

        let (second, secondWindow, _, secondDir) = try makeController(sessionStore: sessionStore, settings: settings)
        defer { secondWindow.close(); try? FileManager.default.removeItem(at: secondDir) }
        XCTAssertEqual(second.currentSection, .years)
        XCTAssertEqual(second.store.period?.title, "2024")
        XCTAssertEqual(second.store.period?.kind, .year)
    }

    @MainActor
    func testRangeAndResetClearDrilledPeriodAndBackButton() throws {
        let (controller, window, _, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }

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
        XCTAssertEqual(controller.store.period?.title, "Feb 2023")
        controller.resetView()
        if let homeYear = controller.homeYear {
            XCTAssertEqual(controller.store.period, homeYear)
        } else {
            XCTAssertNil(controller.store.period)
        }
        XCTAssertEqual(controller.store.selectedRange, .allTime)
        XCTAssertFalse(controller.periodNavigation.drilledFromOverview)
    }

    @MainActor
    func testForwardRestoresSeeAllWithQueryAndEscapePopsPriorSection() throws {
        let (controller, window, _, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        let shell = try XCTUnwrap(window as? DashboardWindow)

        // Escape pops priorSections instead of jumping directly to Overview.
        controller.navigation.select(.songs)
        controller.navigation.select(.library)
        XCTAssertEqual(controller.currentSection, .library)
        XCTAssertTrue(controller.handleEscape())
        XCTAssertEqual(controller.currentSection, .songs)
        XCTAssertTrue(controller.handleEscape())
        XCTAssertEqual(controller.currentSection, .overview)

        // Collapsing "See all" via Back and pressing Forward re-expands with the same query.
        let songs = [
            SongRecord(id: "s1", title: "Track One", artist: "Artist Alpha", months: [
                SongMonth(month: "2024-03", plays: 10, skips: 0, milliseconds: 60_000)
            ]),
            SongRecord(id: "s2", title: "Track Two", artist: "Artist Beta", months: [
                SongMonth(month: "2024-03", plays: 5, skips: 0, milliseconds: 60_000)
            ])
        ]
        controller.homeRankings.load(SongsArchive(schemaVersion: 1, through: "2024-03-15", songs: songs))
        controller.setRange(.allTime)
        controller.homeRankings.expand(.songs, query: "alpha")
        XCTAssertEqual(controller.homeRankings.expanded, .songs)
        XCTAssertEqual(controller.homeRankings.expandedQuery, "alpha")
        XCTAssertTrue(shell.onNavigateBack?() == true)
        XCTAssertNil(controller.homeRankings.expanded)
        XCTAssertTrue(controller.navigation.forwardButton.isEnabled)
        XCTAssertTrue(shell.onNavigateForward?() == true)
        XCTAssertEqual(controller.homeRankings.expanded, .songs)
        XCTAssertEqual(controller.homeRankings.expandedQuery, "alpha")
    }

    @MainActor
    func testBackToDiscardedSongsViewReplaysQuerySortAndSelectionWhenArchiveLoads() async throws {
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = SongTestSupport.archive()
        try SongTestSupport.write(archive, to: dir)
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        defer { window.close() }

        controller.navigation.select(.songs)
        let initialSongs = try XCTUnwrap(controller.songsView)
        let loaded = await InsightTestSupport.waitUntil { initialSongs.explorer.archive != nil }
        XCTAssertTrue(loaded)
        initialSongs.explorer.setSort(.skips)
        initialSongs.explorer.setSearchQuery("track 00")
        let targetID = try XCTUnwrap(initialSongs.explorer.displayedSongs.first?.id)
        initialSongs.explorer.selectSong(id: targetID)

        controller.navigation.select(.overview)
        // Simulate discarding the cached Songs view (e.g., snapshot reload).
        controller.songsView?.removeFromSuperview()
        controller.songsView = nil

        XCTAssertTrue(controller.traverseSections(forward: false))
        XCTAssertEqual(controller.currentSection, .songs)
        let rebuilt = try XCTUnwrap(controller.songsView)
        let reloaded = await InsightTestSupport.waitUntil { rebuilt.explorer.archive != nil }
        XCTAssertTrue(reloaded)
        XCTAssertEqual(rebuilt.explorer.sort, .skips)
        XCTAssertEqual(rebuilt.explorer.query, "track 00")
        XCTAssertEqual(rebuilt.explorer.selectedSongID, targetID)
    }
    @MainActor
    func testSidebarGroupsShowWIPItemsAndReserveAccentForSelection() throws {
        let (controller, window, content, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        content.layoutSubtreeIfNeeded()
        let nav = controller.navigation

        // Experience groups: History (Overview, Calendar, Timeline), Library (Songs, Artists, Albums, Playlists),
        // and Explore (Discovery, Insights, Replay) kept visible as dimmed WIP entries for now.
        XCTAssertEqual(HistorySection.sidebarGroups.map(\.title), ["History", "Library", "Explore"])
        XCTAssertEqual(HistorySection.sidebarGroups[0].sections, [.overview, .years, .eras])
        XCTAssertEqual(HistorySection.sidebarGroups[1].sections, [.songs, .artists, .albums, .library])
        XCTAssertEqual(HistorySection.overview.title, "Overview")
        XCTAssertEqual(nav.sectionButtons.map(\.section), HistorySection.sidebarOrder)

        let headerLabels = InsightTestSupport.allViews(nav)
            .compactMap { $0 as? NSTextField }
            .map(\.stringValue)
        XCTAssertTrue(headerLabels.contains("History"))
        XCTAssertTrue(headerLabels.contains("Library"))
        XCTAssertTrue(headerLabels.contains("Explore"))
        XCTAssertFalse(headerLabels.contains("Your Music"))

        let wipItems: [(HistorySection, String)] = [
            (.eras, "Timeline"), (.discovery, "Discovery"),
            (.insights, "Insights"), (.replay, "Replay")
        ]
        for (section, title) in wipItems {
            let button = try XCTUnwrap(nav.button(for: section), "Missing sidebar item \(title)")
            XCTAssertEqual(button.section.title, title)
            XCTAssertTrue(button.toolTip?.contains("WIP") == true, "\(title) should advertise WIP in its tooltip")
            let caption = InsightTestSupport.allViews(button).compactMap { $0 as? NSTextField }
                .first { $0.stringValue == title }
            XCTAssertNotNil(caption, "\(title) should have a caption")
            XCTAssertLessThan(caption?.textColor?.alphaComponent ?? 1, 0.6, "\(title) should be dimmed")

            button.sendAction(button.action, to: button.target)
            nav.select(section)
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(controller.currentSection, .overview, "\(title) must not navigate")
            XCTAssertEqual(nav.currentSection, .overview)
        }

        // Accent color is reserved for the selected destination; unselected icons stay monochrome.
        let overviewButton = try XCTUnwrap(nav.button(for: .overview))
        let songsButton = try XCTUnwrap(nav.button(for: .songs))
        let selectedIcon = try XCTUnwrap(InsightTestSupport.allViews(overviewButton).compactMap { $0 as? NSImageView }.first)
        let unselectedIcon = try XCTUnwrap(InsightTestSupport.allViews(songsButton).compactMap { $0 as? NSImageView }.first)
        let selectedLabel = try XCTUnwrap(InsightTestSupport.allViews(overviewButton).compactMap { $0 as? NSTextField }.first { $0.stringValue == "Overview" })
        let unselectedLabel = try XCTUnwrap(InsightTestSupport.allViews(songsButton).compactMap { $0 as? NSTextField }.first { $0.stringValue == "Songs" })
        let settingsIcon = try XCTUnwrap(InsightTestSupport.allViews(nav.settingsButton).compactMap { $0 as? NSImageView }.first)

        XCTAssertEqual(selectedIcon.contentTintColor, Theme.raspberry)
        XCTAssertEqual(selectedLabel.textColor, HomeInteractionMetrics.warmWhite)
        XCTAssertEqual(unselectedIcon.contentTintColor, Theme.textSecondary)
        XCTAssertEqual(settingsIcon.contentTintColor, Theme.textSecondary)
        XCTAssertEqual(unselectedLabel.textColor, Theme.textPrimary.withAlphaComponent(0.88))

        let hover = try XCTUnwrap(NSEvent.mouseEvent(
            with: .mouseMoved, location: songsButton.convert(NSPoint.zero, to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 0, pressure: 0
        ))
        songsButton.mouseEntered(with: hover)
        XCTAssertEqual(songsButton.hoverOpacityForTesting, 1)
        XCTAssertEqual(unselectedIcon.contentTintColor, Theme.textSecondary)
        XCTAssertEqual(unselectedLabel.textColor, Theme.textPrimary.withAlphaComponent(0.88))
        XCTAssertEqual(selectedIcon.contentTintColor, Theme.raspberry)
        songsButton.mouseExited(with: hover)

        // Darker sidebar sits below canvas luminance.
        let sidebarRGB = Theme.sidebar.usingColorSpace(.sRGB)!
        let canvasRGB = Theme.canvas.usingColorSpace(.sRGB)!
        XCTAssertLessThan(sidebarRGB.brightnessComponent, canvasRGB.brightnessComponent)
    }

    @MainActor
    func testSidebarArchiveSummaryShowsStaticHoursArtistsSongs() throws {
        let (controller, window, content, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        content.layoutSubtreeIfNeeded()
        let nav = controller.navigation

        let expected = try XCTUnwrap(SidebarArchiveSummary.build(from: controller.store))
        let summaryView = try XCTUnwrap(nav.archiveSummaryView)
        XCTAssertEqual(summaryView.accessibilityRole(), .group, "Archive quick stats must be static")
        XCTAssertNil(summaryView.toolTip)
        XCTAssertTrue(summaryView.trackingAreas.isEmpty)
        XCTAssertEqual(summaryView.summary, expected)
        XCTAssertGreaterThan(expected.totalMilliseconds, 0)
        XCTAssertEqual(expected.lines.count, 2)
        XCTAssertTrue(expected.lines[0].unit == "hour" || expected.lines[0].unit == "hours")
        XCTAssertTrue(expected.lines[1].unit == "artist" || expected.lines[1].unit == "artists")
        XCTAssertFalse(summaryView.isHiddenOrHasHiddenAncestor)

        // Updating song count adds the third "songs" line.
        nav.updateArchiveSongCount(1234)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(summaryView.summary.lines.count, 3)
        XCTAssertEqual(summaryView.summary.lines[2].value, "1,234")
        XCTAssertEqual(summaryView.summary.lines[2].unit, "songs")

        // Collapsing hides the archive block cleanly.
        nav.setSidebarCollapsed(true, animated: false)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(summaryView.isHiddenOrHasHiddenAncestor)

        // Expanding brings it back.
        nav.setSidebarCollapsed(false, animated: false)
        content.layoutSubtreeIfNeeded()
        XCTAssertFalse(summaryView.isHiddenOrHasHiddenAncestor)
    }

    @MainActor
    func testUnifiedToolbarTitleAndDateSelectorFollowActiveSection() throws {
        let (controller, window, content, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }

        let topBar = try XCTUnwrap(controller.unifiedTopBar)
        XCTAssertEqual(topBar.toolbar.centeredItemIdentifiers.count, 1)
        XCTAssertEqual(topBar.toolbar.items.map(\.itemIdentifier).count, 5)
        XCTAssertEqual(topBar.sectionTitleForTesting, "Overview")
        XCTAssertEqual(topBar.sectionTitleLabel.stringValue, "Overview")
        XCTAssertTrue(topBar.isDateSelectorVisible)
        XCTAssertFalse(topBar.dateButton.isHidden)

        // Left cluster no longer renders the redundant brand badge or "Listening History" label.
        if let leftView = topBar.toolbar.items.first?.view {
            let labels = descendants(of: leftView, as: NSTextField.self).map(\.stringValue)
            XCTAssertFalse(labels.contains(MenuContent.appName))
            let badges = descendants(of: leftView, as: BrandBadgeView.self)
            XCTAssertTrue(badges.isEmpty)
        } else {
            XCTFail("Expected left toolbar item view")
        }

        let rightStack = try XCTUnwrap(topBar.toolbar.items.last?.view as? NSStackView)
        XCTAssertTrue(rightStack.detachesHiddenViews)
        content.layoutSubtreeIfNeeded()
        let overviewRightWidth = rightStack.fittingSize.width

        let sections: [(HistorySection, String)] = [
            (.years, "Calendar"),
            (.songs, "Songs"),
            (.artists, "Artists"),
            (.albums, "Albums"),
            (.library, "Playlists")
        ]
        for (section, expectedTitle) in sections {
            controller.navigation.select(section)
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(controller.currentSection, section)
            XCTAssertEqual(topBar.sectionTitleForTesting, expectedTitle)
            XCTAssertEqual(topBar.sectionTitleLabel.stringValue, expectedTitle)
            XCTAssertFalse(topBar.isDateSelectorVisible, "Date selector must be hidden on \(expectedTitle)")
            XCTAssertTrue(topBar.dateButton.isHidden, "Date button must be hidden on \(expectedTitle)")
            XCTAssertLessThan(rightStack.fittingSize.width, overviewRightWidth, "Hidden date pill must collapse gap on \(expectedTitle)")
        }

        controller.navigation.select(.overview)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(topBar.sectionTitleForTesting, "Overview")
        XCTAssertTrue(topBar.isDateSelectorVisible)
        XCTAssertFalse(topBar.dateButton.isHidden)
        XCTAssertEqual(rightStack.fittingSize.width, overviewRightWidth, accuracy: 0.5)
    }

    @MainActor
    func testRangeShortcutsApplyOnOverviewAndAreIgnoredOnCalendar() throws {
        let (controller, window, _, dir) = try makeController()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        let shell = try XCTUnwrap(window as? DashboardWindow)
        let onShortcut = try XCTUnwrap(shell.onShortcut)

        controller.setRange(.allTime)
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertEqual(controller.store.selectedRange, .allTime)

        let cases: [(TimeRange, TimeRange)] = [
            (.days7, .days7),
            (.days30, .days30),
            (.days90, .days90),
            (.allTime, .allTime)
        ]
        for (shortcutRange, expected) in cases {
            XCTAssertTrue(onShortcut(.range(shortcutRange)))
            XCTAssertEqual(controller.store.selectedRange, expected)
            XCTAssertEqual(controller.currentSection, .overview)
        }

        // Leave Overview in a known range, then switch to Calendar and send Cmd+1..4.
        XCTAssertTrue(onShortcut(.range(.days30)))
        XCTAssertEqual(controller.store.selectedRange, .days30)

        controller.navigation.select(.years, preferredYear: 2023)
        XCTAssertEqual(controller.currentSection, .years)
        let calendarPeriod = controller.store.period

        for range in [TimeRange.days7, .days30, .days90, .allTime] {
            XCTAssertFalse(onShortcut(.range(range)), "Range shortcut \(range) must be ignored on Calendar")
            XCTAssertEqual(controller.currentSection, .years)
            XCTAssertEqual(controller.store.period, calendarPeriod)
        }

        // Verify the preserved Overview range was not mutated while on Calendar.
        controller.navigation.select(.overview)
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertNil(controller.store.period)
        XCTAssertEqual(controller.store.selectedRange, .days30)
    }

}
