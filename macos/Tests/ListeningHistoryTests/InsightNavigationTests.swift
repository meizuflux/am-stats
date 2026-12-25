import AppKit
import XCTest
@testable import ListeningHistory

final class InsightNavigationTests: XCTestCase {
    @MainActor
    private func waitForDiscoveryView(
        _ controller: DashboardWindowController,
        timeoutNanoseconds: UInt64 = 5_000_000_000
    ) async -> DiscoveryView? {
        let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds
        while controller.discoveryView == nil, DispatchTime.now().uptimeNanoseconds < deadline {
            await Task.yield()
        }
        return controller.discoveryView
    }

    @MainActor
    private func makeController(
        size: NSSize = NSSize(width: 1140, height: 854),
        directory: URL
    ) throws -> (DashboardWindowController, NSWindow, NSView, HistoryNavigation, NSScrollView) {
        _ = NSApplication.shared
        let store = DashboardStore.load(path: directory.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(size)
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let nav = try XCTUnwrap(content.subviews.compactMap { $0 as? HistoryNavigation }.first)
        let scroll = try XCTUnwrap((window as? DashboardWindow)?.dashboardScrollView)
        return (controller, window, content, nav, scroll)
    }

    @MainActor
    private func keyEvent(
        _ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags,
        window: NSWindow
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        )!
    }

    @MainActor
    func testNavigationIndicesAndPersistentInsightsSection() async throws {
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (controller, window, content, nav, scroll) = try makeController(directory: dir)
        defer { window.close() }

        XCTAssertEqual(nav.sectionButtons.filter { !$0.isHidden }.count, 8)
        XCTAssertEqual(nav.sectionButtons.count, 11)
        XCTAssertEqual(nav.sectionButtons.map(\.section), HistorySection.allCases)
        XCTAssertEqual(nav.sectionButtons.map { $0.section.title }, [
            "Home", "Years", "Listening eras", "Insights", "Replay", "Statistics", "Songs", "Discovery", "Library", "Artists", "Albums"
        ])
        XCTAssertEqual(nav.currentSection, .overview)
        XCTAssertFalse(scroll.isHidden)
        XCTAssertFalse(nav.artist.isHidden)
        XCTAssertEqual(controller.currentSection, .overview)

        // Collapsible sidebar toggles cleanly at minimum width and preserves state.
        XCTAssertFalse(nav.isSidebarCollapsed)
        nav.toggleSidebar(animated: false)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(nav.isSidebarCollapsed)
        XCTAssertEqual(nav.frame.width, HistoryNavigation.collapsedWidth, accuracy: 1)
        nav.toggleSidebar(animated: false)
        content.layoutSubtreeIfNeeded()
        XCTAssertFalse(nav.isSidebarCollapsed)
        XCTAssertEqual(nav.frame.width, HistoryNavigation.expandedWidth, accuracy: 1)

        nav.select(.insights)
        XCTAssertFalse(try XCTUnwrap(nav.button(for: .statistics)).isHidden)
        XCTAssertFalse(try XCTUnwrap(nav.button(for: .eras)).isHidden)
        content.layoutSubtreeIfNeeded()
        let insightsReady = await InsightTestSupport.waitUntil { controller.insightsView != nil }
        XCTAssertTrue(insightsReady, "Insights did not become ready before timeout")
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .insights)
        XCTAssertEqual(nav.currentSection, .insights)
        XCTAssertTrue(scroll.isHidden)
        XCTAssertTrue(nav.artist.isHidden)
        XCTAssertTrue(nav.previews.isHidden)
        let view = try XCTUnwrap(controller.insightsView)
        XCTAssertNil(view.missingStateView)
        XCTAssertEqual(view.selectedPeriodKey, "2024-03")
        let host = try XCTUnwrap(view.superview)
        XCTAssertEqual(host.frame.width, content.bounds.width - nav.frame.width, accuracy: 1)
        XCTAssertEqual(host.frame.height, content.bounds.height, accuracy: 1)
        XCTAssertEqual(host.convert(host.bounds, to: content).minX, nav.frame.maxX, accuracy: 1)
        XCTAssertEqual(view.frame, host.bounds)

        // Tab and content persist through resize.
        window.setContentSize(NSSize(width: 900, height: 660))
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(nav.currentSection, .insights)
        XCTAssertEqual(controller.currentSection, .insights)
        XCTAssertEqual(host.frame.width, content.bounds.width - nav.frame.width, accuracy: 1)
        XCTAssertEqual(host.frame.height, content.bounds.height, accuracy: 1)
        XCTAssertEqual(view.frame, host.bounds)
        XCTAssertFalse(controller.insightsView!.hasAmbiguousLayout)

        nav.select(.overview)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertEqual(nav.currentSection, .overview)
        XCTAssertFalse(scroll.isHidden)
        XCTAssertFalse(nav.artist.isHidden)
        XCTAssertNotNil(controller.insightsView)
        XCTAssertTrue(controller.insightsView!.superview!.isHidden)

        // Years still behaves as before.
        nav.select(.years)
        XCTAssertEqual(controller.store.period?.title, "2024")
        nav.select(.overview)
        XCTAssertNil(controller.store.period)
    }

    @MainActor
    func testOpenReplayAtCorrespondingPeriodAndCacheInstanceOnEntry() async throws {
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (controller, window, content, nav, scroll) = try makeController(directory: dir)
        defer { window.close() }

        nav.select(.insights)
        content.layoutSubtreeIfNeeded()
        let insightsReady = await InsightTestSupport.waitUntil { controller.insightsView != nil }
        XCTAssertTrue(insightsReady, "Insights did not become ready before timeout")
        content.layoutSubtreeIfNeeded()
        let insights = try XCTUnwrap(controller.insightsView)
        insights.selectPeriod(key: "2024-02")
        insights.openReplayButton.performClick(nil)
        content.layoutSubtreeIfNeeded()
        let replayReady = await InsightTestSupport.waitUntil { controller.replayView != nil }
        XCTAssertTrue(replayReady, "Replay did not become ready before timeout")
        content.layoutSubtreeIfNeeded()

        XCTAssertEqual(controller.currentSection, .replay)
        XCTAssertEqual(nav.currentSection, .replay)
        XCTAssertTrue(scroll.isHidden)
        XCTAssertTrue(nav.artist.isHidden)
        let firstReplay = try XCTUnwrap(controller.replayView as? ReplayView)
        XCTAssertEqual(controller.activeReplayInitialPeriod, "2024-02")
        XCTAssertEqual(firstReplay.selectedPeriodKey, "2024-02")
        let replayHost = try XCTUnwrap(firstReplay.superview)
        XCTAssertFalse(replayHost.isHidden)
        XCTAssertEqual(replayHost.frame.width, content.bounds.width - nav.frame.width, accuracy: 1)
        XCTAssertEqual(replayHost.frame.height, content.bounds.height, accuracy: 1)
        XCTAssertEqual(replayHost.convert(replayHost.bounds, to: content).minX, nav.frame.maxX, accuracy: 1)
        XCTAssertEqual(firstReplay.frame, replayHost.bounds)
        firstReplay.jumpToChapter(2)
        firstReplay.finishAnimations()
        XCTAssertEqual(firstReplay.chapterIndex, 2)

        // Entering again from Insights reuses the cached deck and jumps to
        // the requested period (resetting the chapter to that period's overview).
        nav.select(.insights)
        content.layoutSubtreeIfNeeded()
        let secondInsights = try XCTUnwrap(controller.insightsView)
        secondInsights.selectPeriod(key: "2024-01")
        secondInsights.openReplayButton.performClick(nil)
        content.layoutSubtreeIfNeeded()
        let secondReplay = try XCTUnwrap(controller.replayView as? ReplayView)
        XCTAssertTrue(secondReplay === firstReplay, "Replay deck should be cached across section switches")
        XCTAssertEqual(controller.activeReplayInitialPeriod, "2024-01")
        XCTAssertEqual(secondReplay.selectedPeriodKey, "2024-01")
        XCTAssertEqual(secondReplay.chapterIndex, 0)
        secondReplay.jumpToChapter(3)
        secondReplay.finishAnimations()
        XCTAssertEqual(secondReplay.chapterIndex, 3)

        // Direct tab entry reuses the same cached deck and preserves the current
        // period/chapter context instead of resetting to the default period.
        nav.select(.overview)
        content.layoutSubtreeIfNeeded()
        nav.select(.replay)
        content.layoutSubtreeIfNeeded()
        let thirdReplay = try XCTUnwrap(controller.replayView as? ReplayView)
        XCTAssertTrue(thirdReplay === secondReplay)
        XCTAssertNil(controller.activeReplayInitialPeriod)
        XCTAssertEqual(thirdReplay.selectedPeriodKey, "2024-01")
        XCTAssertEqual(thirdReplay.chapterIndex, 3)
    }

    @MainActor
    func testMissingReplayAndInsightsShowJustReplayCommand() async throws {
        let dir = try InsightTestSupport.makeDirectory(replay: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (controller, window, content, nav, scroll) = try makeController(directory: dir)
        defer { window.close() }

        nav.select(.insights)
        content.layoutSubtreeIfNeeded()
        let insightsReady = await InsightTestSupport.waitUntil { controller.insightsView != nil }
        XCTAssertTrue(insightsReady, "Insights did not become ready before timeout")
        content.layoutSubtreeIfNeeded()
        let insights = try XCTUnwrap(controller.insightsView)
        let insightMissing = try XCTUnwrap(insights.missingStateView)
        XCTAssertEqual(insightMissing.commandLabel.stringValue, "just replay")
        XCTAssertTrue(insights.subviews.contains { $0 === insightMissing })
        XCTAssertGreaterThan(insightMissing.frame.width, 800)

        nav.select(.replay)
        content.layoutSubtreeIfNeeded()
        let replaySettled = await InsightTestSupport.waitUntil { !controller.loadingSections.contains(.replay) }
        XCTAssertTrue(replaySettled, "Replay missing state did not become ready before timeout")
        content.layoutSubtreeIfNeeded()
        XCTAssertNil(controller.replayView)
        XCTAssertNil(controller.activeReplayInitialPeriod)
        let replayMissing = try XCTUnwrap(
            content.subviews.flatMap(\.subviews).flatMap(\.subviews).compactMap { $0 as? InsightMissingStateView }.first
        )
        XCTAssertEqual(replayMissing.commandLabel.stringValue, "just replay")
        XCTAssertTrue(replayMissing.titleText.contains("Replay"))
        XCTAssertGreaterThan(replayMissing.frame.width, 700)
        XCTAssertTrue(scroll.isHidden)

        nav.select(.overview)
        content.layoutSubtreeIfNeeded()
        XCTAssertFalse(scroll.isHidden)
        XCTAssertNil(controller.replayView)
    }

    @MainActor
    func testArchiveWithoutInsightsShowsMissingState() async throws {
        let dir = try InsightTestSupport.makeDirectory(includeInsights: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (controller, window, content, nav, _) = try makeController(directory: dir)
        defer { window.close() }
        nav.select(.insights)
        content.layoutSubtreeIfNeeded()
        let insightsReady = await InsightTestSupport.waitUntil { controller.insightsView != nil }
        XCTAssertTrue(insightsReady, "Insights did not become ready before timeout")
        content.layoutSubtreeIfNeeded()
        let insights = try XCTUnwrap(controller.insightsView)
        XCTAssertEqual(insights.missingStateView?.commandLabel.stringValue, "just replay")
        XCTAssertTrue(insights.missingStateView?.titleText.contains("No ranked insights") ?? false)
    }

    @MainActor
    func testHiddenDashboardDoesNotStealWheelOrKeyboardAndAllowsReturn() throws {
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (controller, window, content, nav, scroll) = try makeController(directory: dir)
        defer { window.close() }
        content.layoutSubtreeIfNeeded()
        let clip = scroll.contentView
        let initialY = clip.bounds.minY

        nav.select(.insights)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(scroll.isHidden)

        // A wheel event in the old dashboard area must not move the hidden dashboard.
        let chartStart = controller.barChartView.convert(.zero as NSPoint, to: content).y
        for delta in [-18, -18, 18] {
            let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                wheelCount: 1, wheel1: Int32(delta), wheel2: 0, wheel3: 0))
            let point = NSPoint(x: 500, y: 300)
            cg.location = CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - point.y)
            let event = try XCTUnwrap(NSEvent(cgEvent: cg))
            window.sendEvent(event)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
            XCTAssertEqual(clip.bounds.minY, initialY, accuracy: 0.5)
            XCTAssertEqual(controller.barChartView.convert(.zero as NSPoint, to: content).y, chartStart, accuracy: 0.5)
        }
        XCTAssertTrue(scroll.isHidden)

        // Command-F doesn't reach the hidden artist search while Insights is active.
        let cmdF = keyEvent("f", keyCode: 3, modifiers: .command, window: window)
        XCTAssertFalse(window.performKeyEquivalent(with: cmdF))
        XCTAssertNil(nav.artist.currentEditor())

        // Escape returns to Overview.
        let escape = keyEvent("\u{1b}", keyCode: 53, modifiers: [], window: window)
        window.keyDown(with: escape)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertEqual(nav.currentSection, .overview)
        XCTAssertFalse(scroll.isHidden)
        XCTAssertFalse(nav.artist.isHidden)
        XCTAssertTrue(window.performKeyEquivalent(with: cmdF))

        // Range shortcuts work from Replay and bring the dashboard back.
        nav.select(.replay)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .replay)
        let cmd1 = keyEvent("1", keyCode: 18, modifiers: .command, window: window)
        XCTAssertTrue(window.performKeyEquivalent(with: cmd1))
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertEqual(nav.currentSection, .overview)
        XCTAssertFalse(scroll.isHidden)
        XCTAssertEqual(controller.store.snapshot.range, .days7)

        nav.select(.insights)
        content.layoutSubtreeIfNeeded()
        window.keyDown(with: escape)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertFalse(scroll.isHidden)
    }

    @MainActor
    func testReplayAndInsightsLayoutAtMinimumAndDefaultWindowSizes() async throws {
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        for size in [NSSize(width: 900, height: 660), NSSize(width: 1140, height: 854)] {
            let (controller, window, content, nav, scroll) = try makeController(size: size, directory: dir)
            defer { window.close() }
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(content.bounds.size.width, size.width, accuracy: 1)
            XCTAssertEqual(content.bounds.size.height, size.height, accuracy: 1)
            XCTAssertEqual(nav.frame.width, HistoryNavigation.expandedWidth, accuracy: 1)
            XCTAssertEqual(nav.frame.height, content.bounds.height, accuracy: 1)

            nav.select(.insights)
            content.layoutSubtreeIfNeeded()
            let insightsReady = await InsightTestSupport.waitUntil { controller.insightsView != nil }
            XCTAssertTrue(insightsReady, "Insights did not become ready before timeout")
            content.layoutSubtreeIfNeeded()
            let insights = try XCTUnwrap(controller.insightsView)
            let insightHost = try XCTUnwrap(insights.superview)
            XCTAssertEqual(insightHost.convert(insightHost.bounds, to: content).minX, nav.frame.maxX, accuracy: 1)
            XCTAssertEqual(insightHost.frame.height, content.bounds.height, accuracy: 1)
            XCTAssertEqual(insights.frame.size, insightHost.bounds.size)
            let clip = insights.scrollView.contentView
            let doc = try XCTUnwrap(insights.scrollView.documentView)
            XCTAssertEqual(doc.frame.width, clip.bounds.width, accuracy: 1)
            XCTAssertFalse(insights.cards.isEmpty)
            for card in insights.cards {
                XCTAssertLessThanOrEqual(card.convert(card.bounds, to: doc).maxY, doc.frame.height + 1)
                XCTAssertGreaterThan(card.frame.width, 600)
                XCTAssertLessThanOrEqual(card.frame.maxX, doc.frame.width + 0.5)
                XCTAssertGreaterThan(card.titleLabel.frame.height, 15)
                XCTAssertGreaterThan(card.titleLabel.frame.height, 12)
                XCTAssertGreaterThan(card.disclosureButton.frame.height, 8)
            }

            nav.select(.replay)
            content.layoutSubtreeIfNeeded()
            let replayReady = await InsightTestSupport.waitUntil { controller.replayView != nil }
            XCTAssertTrue(replayReady, "Replay did not become ready before timeout")
            content.layoutSubtreeIfNeeded()
            let replay = try XCTUnwrap(controller.replayView)
            let replayHost = try XCTUnwrap(replay.superview)
            XCTAssertEqual(replayHost.convert(replayHost.bounds, to: content).minX, nav.frame.maxX, accuracy: 1)
            XCTAssertEqual(replayHost.frame.height, content.bounds.height, accuracy: 1)
            XCTAssertEqual(replay.frame.size, replayHost.bounds.size)

            nav.select(.overview)
            content.layoutSubtreeIfNeeded()
            XCTAssertFalse(scroll.isHidden)
            let dashboardDoc = try XCTUnwrap(scroll.documentView)
            XCTAssertEqual(dashboardDoc.frame.width, scroll.contentView.bounds.width, accuracy: 1)
            XCTAssertGreaterThan(dashboardDoc.frame.height, scroll.contentView.bounds.height)
        }
    }

    @MainActor
    func testInsightCardOpensItsOwnPeriodEvenAfterBrowsing() async throws {
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (controller, window, content, nav, _) = try makeController(directory: dir)
        defer { window.close() }
        nav.select(.insights)
        content.layoutSubtreeIfNeeded()
        let insightsReady = await InsightTestSupport.waitUntil { controller.insightsView != nil }
        XCTAssertTrue(insightsReady, "Insights did not become ready before timeout")
        content.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(controller.insightsView)
        view.selectPeriod(key: "2024-02")
        XCTAssertEqual(view.cards.map(\.insight.period), ["2024-02"])
        view.openReplayButton.performClick(nil)
        let replayReady = await InsightTestSupport.waitUntil { controller.replayView != nil }
        XCTAssertTrue(replayReady, "Replay did not become ready before timeout")
        XCTAssertEqual(controller.currentSection, .replay)
        XCTAssertEqual(controller.activeReplayInitialPeriod, "2024-02")
    }

    @MainActor
    func testOverviewContextAndExploreCachesSurviveSectionSwitches() async throws {
        let dir = try InsightTestSupport.makeDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(DiscoveryTestSupport.archive()).write(to: dir.appendingPathComponent("discovery.json"))
        defer { try? FileManager.default.removeItem(at: dir) }
        let (controller, window, content, nav, scroll) = try makeController(directory: dir)
        defer { window.close() }
        content.layoutSubtreeIfNeeded()

        // Establish an Overview context: 90 days + an artist filter.
        controller.setRange(.days90)
        let artist = try XCTUnwrap(controller.store.snapshot.rankedArtists.first)
        controller.toggleArtist(index: artist.index)
        XCTAssertEqual(controller.store.snapshot.range, .days90)
        XCTAssertEqual(controller.store.selectedArtistIndex, artist.index)

        // Explore each section and give it its own mutable state.
        nav.select(.insights)
        content.layoutSubtreeIfNeeded()
        let insightsReady = await InsightTestSupport.waitUntil { controller.insightsView != nil }
        XCTAssertTrue(insightsReady, "Insights did not become ready before timeout")
        content.layoutSubtreeIfNeeded()
        let insights = try XCTUnwrap(controller.insightsView)
        insights.selectPeriod(key: "2024-02")
        XCTAssertEqual(insights.selectedPeriodKey, "2024-02")

        nav.select(.discovery)
        content.layoutSubtreeIfNeeded()
        let loadedDiscovery = await waitForDiscoveryView(controller)
        let discovery = try XCTUnwrap(loadedDiscovery, "Discovery did not become ready before timeout")
        discovery.setSearchQuery("aurora")
        discovery.selectSeed(id: "a")
        XCTAssertEqual(discovery.selectedSeedID, "a")

        nav.select(.replay)
        content.layoutSubtreeIfNeeded()
        let replayReady = await InsightTestSupport.waitUntil { controller.replayView != nil }
        XCTAssertTrue(replayReady, "Replay did not become ready before timeout")
        content.layoutSubtreeIfNeeded()
        let replay = try XCTUnwrap(controller.replayView as? ReplayView)
        replay.selectPeriod("2024-03", animated: false)
        replay.jumpToChapter(1)
        replay.finishAnimations()
        XCTAssertEqual(replay.chapterIndex, 1)

        nav.select(.statistics)
        content.layoutSubtreeIfNeeded()
        let statistics = try XCTUnwrap(controller.statisticsView)

        // Returning to Overview must not reset its 90-day range or artist filter.
        nav.select(.overview)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertFalse(scroll.isHidden)
        XCTAssertNil(controller.store.period)
        XCTAssertEqual(controller.store.snapshot.range, .days90)
        XCTAssertEqual(controller.store.selectedArtistIndex, artist.index)

        // Re-entering each Explore section reuses the cached view and its state.
        nav.select(.insights)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(controller.insightsView === insights)
        XCTAssertEqual(insights.selectedPeriodKey, "2024-02")

        nav.select(.discovery)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(controller.discoveryView === discovery)
        XCTAssertEqual(discovery.searchQuery, "aurora")
        XCTAssertEqual(discovery.searchField.stringValue, "aurora")
        XCTAssertEqual(discovery.selectedSeedID, "a")

        nav.select(.replay)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(controller.replayView === replay)
        XCTAssertEqual(replay.selectedPeriodKey, "2024-03")
        XCTAssertEqual(replay.chapterIndex, 1)

        nav.select(.statistics)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(controller.statisticsView === statistics)

        // Years -> select 2024 -> Overview discards year context and restores
        // Overview's own range/filter independent of the period selection.
        nav.select(.overview)
        content.layoutSubtreeIfNeeded()
        nav.select(.years)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.store.period?.title, "2024")
        nav.select(.overview)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertNil(controller.store.period)
        XCTAssertEqual(controller.store.snapshot.range, .days90)
        XCTAssertEqual(controller.store.selectedArtistIndex, artist.index)

        // Explicit Reset clears Overview's range/filter...
        controller.resetView()
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertEqual(controller.store.snapshot.range, .days30)
        XCTAssertNil(controller.store.selectedArtistIndex)

        // ...and Cmd+0 does too even from an Explore section.
        controller.setRange(.days90)
        controller.toggleArtist(index: artist.index)
        nav.select(.insights)
        content.layoutSubtreeIfNeeded()
        let cmd0 = keyEvent("0", keyCode: 29, modifiers: .command, window: window)
        XCTAssertTrue(window.performKeyEquivalent(with: cmd0))
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertEqual(nav.currentSection, .overview)
        XCTAssertEqual(controller.store.snapshot.range, .days30)
        XCTAssertNil(controller.store.selectedArtistIndex)
    }

    @MainActor
    func testEscapeInArtistComboFieldEditorClearsFilterAndEndsEditing() throws {
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (controller, window, content, nav, _) = try makeController(directory: dir)
        defer { window.close() }
        content.layoutSubtreeIfNeeded()

        let artist = try XCTUnwrap(controller.store.snapshot.rankedArtists.first)
        controller.toggleArtist(index: artist.index)
        XCTAssertEqual(controller.store.selectedArtistIndex, artist.index)

        // Focus the combo's field editor as happens while typing or after Return.
        window.makeFirstResponder(nav.artist)
        nav.artist.selectText(nil)
        let editor = try XCTUnwrap(nav.artist.currentEditor() as? NSTextView)
        XCTAssertTrue(window.firstResponder === editor)
        editor.string = artist.name
        let escape = keyEvent("\u{1b}", keyCode: 53, modifiers: [], window: window)
        editor.keyDown(with: escape)
        content.layoutSubtreeIfNeeded()

        XCTAssertNil(controller.store.selectedArtistIndex)
        XCTAssertNil(controller.store.period)
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertNil(nav.artist.currentEditor())
        XCTAssertFalse(window.firstResponder === editor)
        XCTAssertNotEqual(nav.artist.stringValue, artist.name)

        // Window-level Escape paths remain intact: close a selected day, then exit Replay.
        XCTAssertTrue(controller.selectDay("2024-03-15"))
        XCTAssertNotNil(controller.selectedDayISO)
        window.keyDown(with: escape)
        XCTAssertNil(controller.selectedDayISO)
        nav.select(.replay)
        content.layoutSubtreeIfNeeded()
        window.keyDown(with: escape)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .overview)
    }

    @MainActor
    func testArtistRowsAndUnassignedBucketExposeAccessibleButtonsAndPress() throws {
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (controller, window, content, _, _) = try makeController(directory: dir)
        defer { window.close() }
        content.layoutSubtreeIfNeeded()

        let views = InsightTestSupport.allViews(content)
        let rows = views.compactMap { $0 as? ArtistRowControl }.filter { !$0.isHidden }
        let row = try XCTUnwrap(rows.first)
        XCTAssertTrue(row.isAccessibilityElement())
        XCTAssertEqual(row.accessibilityRole(), .button)
        let rowLabel = try XCTUnwrap(row.accessibilityLabel())
        XCTAssertTrue(rowLabel.contains(controller.store.snapshot.rankedArtists[0].name))
        XCTAssertEqual(row.isAccessibilitySelected(), false)

        XCTAssertTrue(row.accessibilityPerformPress())
        XCTAssertEqual(controller.store.selectedArtistIndex, controller.store.snapshot.rankedArtists[0].index)
        XCTAssertEqual(row.isAccessibilitySelected(), true)

        // Clear and verify the unassigned bucket is also an accessible button.
        XCTAssertTrue(controller.clearArtistFilter())
        controller.navigation.layoutSubtreeIfNeeded()
        let unassigned = try XCTUnwrap(
            InsightTestSupport.allViews(content).compactMap { $0 as? UnassignedArtistRowControl }.first { $0.superview != nil }
        )
        XCTAssertFalse(unassigned.isHidden)
        XCTAssertTrue(unassigned.isAccessibilityElement())
        XCTAssertEqual(unassigned.accessibilityRole(), .button)
        let unassignedLabel = try XCTUnwrap(unassigned.accessibilityLabel())
        XCTAssertTrue(unassignedLabel.contains(UnassignedArtistStat.displayName))
        XCTAssertTrue(unassigned.accessibilityPerformPress())
        XCTAssertTrue(controller.store.snapshot.selectedArtistIsUnknown)
        XCTAssertTrue(unassigned.isAccessibilitySelected())
    }
}
