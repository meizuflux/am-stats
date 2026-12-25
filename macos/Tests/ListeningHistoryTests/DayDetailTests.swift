import AppKit
import XCTest
@testable import ListeningHistory

final class DayDetailTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("day-detail-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeSyntheticDashboardAndDays(to dir: URL, includeDays: Bool = true) throws -> (URL, URL) {
        let dashboard = """
        {
          "schemaVersion": 1,
          "endDate": "2024-10-30",
          "rows": [
            {"date": "2024-10-28", "artist": "Artist Alpha", "genre": "Rock", "milliseconds": 600000},
            {"date": "2024-10-28", "artist": "Artist Beta", "genre": "Jazz", "milliseconds": 240000},
            {"date": "2024-10-28", "artist": null, "genre": null, "milliseconds": 180000},
            {"date": "2024-10-29", "artist": "Artist Alpha", "genre": "Rock", "milliseconds": 300000},
            {"date": "2024-10-30", "artist": "Artist Beta", "genre": "Jazz", "milliseconds": 420000}
          ]
        }
        """
        let days = """
        {
          "schemaVersion": 1,
          "days": {
            "2024-10-28": [
              {"title": "Track One", "album": "Album A", "artist": "Artist Alpha", "genre": "Rock", "reason": null, "milliseconds": 420000},
              {"title": "Track Two", "album": "Album A", "artist": "Artist Alpha", "genre": "Rock", "reason": null, "milliseconds": 180000},
              {"title": "Blue Note", "album": "Night Set", "artist": "Artist Beta", "genre": "Jazz", "reason": null, "milliseconds": 240000},
              {"title": null, "album": null, "artist": null, "genre": null, "reason": "missing_title_or_album", "milliseconds": 120000},
              {"title": "Unmatched Cut", "album": "Loose Single", "artist": null, "genre": null, "reason": "not_in_library", "milliseconds": 60000}
            ],
            "2024-10-29": [
              {"title": "Track One", "album": "Album A", "artist": "Artist Alpha", "genre": "Rock", "reason": null, "milliseconds": 300000}
            ],
            "2024-10-30": [
              {"title": "Outro", "album": "Night Set", "artist": "Artist Beta", "genre": "Jazz", "reason": null, "milliseconds": 420000}
            ]
          }
        }
        """
        let dashURL = dir.appendingPathComponent("dashboard.json")
        let daysURL = dir.appendingPathComponent("days.json")
        try dashboard.write(to: dashURL, atomically: true, encoding: .utf8)
        if includeDays {
            try days.write(to: daysURL, atomically: true, encoding: .utf8)
        }
        return (dashURL, daysURL)
    }

    private func writeLongSpanDashboard(to dir: URL) throws -> URL {
        let dashboard = """
        {
          "schemaVersion": 1,
          "endDate": "2024-10-30",
          "rows": [
            {"date": "2024-01-05", "artist": "Artist Alpha", "genre": "Rock", "milliseconds": 300000},
            {"date": "2024-06-15", "artist": "Artist Alpha", "genre": "Rock", "milliseconds": 300000},
            {"date": "2024-10-28", "artist": "Artist Alpha", "genre": "Rock", "milliseconds": 600000}
          ]
        }
        """
        let dashURL = dir.appendingPathComponent("dashboard.json")
        try dashboard.write(to: dashURL, atomically: true, encoding: .utf8)
        return dashURL
    }

    @MainActor
    private func keyEvent(
        _ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [],
        window: NSWindow
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        )!
    }

    // MARK: - Model validation

    func testDayDetailArchiveValidationPreservesMissingTitles() throws {
        let valid = """
        {
          "schemaVersion": 1,
          "days": {
            "2024-10-28": [
              {"title": null, "album": null, "artist": null, "genre": null, "reason": "missing_title_or_album", "milliseconds": 120000}
            ]
          }
        }
        """
        let archive = try XCTUnwrap(DayDetailArchive.decode(Data(valid.utf8)))
        let row = try XCTUnwrap(archive.rows(for: "2024-10-28")?.first)
        XCTAssertNil(row.title)
        XCTAssertNil(row.album)
        XCTAssertNil(row.artist)
        XCTAssertEqual(row.reason, "missing_title_or_album")
        XCTAssertEqual(row.milliseconds, 120_000)

        // Reject unsupported schema, impossible date, non-positive ms, and newline control chars.
        let invalidPayloads = [
            #"{"schemaVersion": 2, "days": {}}"#,
            #"{"schemaVersion": 1, "days": {"2024-02-30": []}}"#,
            #"{"schemaVersion": 1, "days": {"2024-10-28": [{"title":"A","album":null,"artist":null,"genre":null,"reason":null,"milliseconds":0}]}}"#,
            #"{"schemaVersion": 1, "days": {"2024-10-28": [{"title":"A\nB","album":null,"artist":null,"genre":null,"reason":null,"milliseconds":1000}]}}"#
        ]
        for payload in invalidPayloads {
            XCTAssertNil(DayDetailArchive.decode(Data(payload.utf8)), "Expected rejection for \(payload)")
        }
    }

    // MARK: - Full days.json drilldown, filter preservation, hover independence, Escape

    @MainActor
    func testDailyBarSelectionHoverIndependenceFilterAndEscape() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (dashURL, _) = try writeSyntheticDashboardAndDays(to: dir, includeDays: true)
        let store = DashboardStore.load(path: dashURL.path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        controller.loadDayDetailArchiveSynchronouslyIfPresent()
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        let chart = controller.barChartView
        let oct28Idx = try XCTUnwrap(store.snapshot.chartBuckets.firstIndex(where: { $0.key == "2024-10-28" }))
        let oct29Idx = try XCTUnwrap(store.snapshot.chartBuckets.firstIndex(where: { $0.key == "2024-10-29" }))

        // Select Oct 28.
        XCTAssertTrue(controller.selectDay("2024-10-28"))
        XCTAssertEqual(controller.selectedDayISO, "2024-10-28")
        XCTAssertEqual(chart.selectedIndex, oct28Idx)
        XCTAssertFalse(controller.dayDetailView.isHidden)

        let summary = try XCTUnwrap(controller.dayDetailView.summary)
        XCTAssertEqual(summary.source, .daysFile)
        XCTAssertTrue(summary.totalsMatchDashboard)
        XCTAssertEqual(summary.totalMilliseconds, 1_020_000)
        XCTAssertEqual(summary.dayTotalMilliseconds, 1_020_000)
        XCTAssertEqual(summary.attributedArtistCount, 2)
        XCTAssertEqual(summary.songs.count, 5)
        XCTAssertEqual(summary.missingTitleRowCount, 1)
        XCTAssertTrue(summary.songs.contains(where: { $0.title == nil && $0.reason == "missing_title_or_album" }))
        XCTAssertEqual(summary.unassignedTotalMilliseconds, 180_000)
        XCTAssertEqual(summary.unassignedReasons.count, 2)
        XCTAssertEqual(summary.unassignedReasons.map(\.code), ["missing_title_or_album", "not_in_library"])
        XCTAssertEqual(DayDetailReasonPresentation.label(for: "non_catalog_aggregate"), "Non-catalog aggregate")
        XCTAssertEqual(DayDetailReasonPresentation.label(for: "radio_stream"), "Radio or live stream")

        // Hover another bar, then exit: persistent selection stays on Oct 28!
        chart.setHoveredIndex(oct29Idx)
        XCTAssertEqual(chart.hoveredIndex, oct29Idx)
        XCTAssertEqual(chart.selectedIndex, oct28Idx)
        chart.setHoveredIndex(nil)
        XCTAssertNil(chart.hoveredIndex)
        XCTAssertEqual(chart.selectedIndex, oct28Idx)
        XCTAssertEqual(controller.selectedDayISO, "2024-10-28")

        // Artist filter preserves selected day and updates day detail honestly.
        controller.toggleArtist("Artist Alpha")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist Alpha")
        XCTAssertEqual(controller.selectedDayISO, "2024-10-28")
        XCTAssertEqual(chart.selectedIndex, oct28Idx)
        let filteredSummary = try XCTUnwrap(controller.dayDetailView.summary)
        XCTAssertEqual(filteredSummary.filteredArtistName, "Artist Alpha")
        XCTAssertEqual(filteredSummary.totalMilliseconds, 600_000)
        XCTAssertEqual(filteredSummary.dayTotalMilliseconds, 1_020_000)
        XCTAssertEqual(filteredSummary.songs.count, 2)
        XCTAssertEqual(filteredSummary.unassignedTotalMilliseconds, 0)

        // First Escape clears day detail while preserving the artist filter.
        window.keyDown(with: keyEvent("\u{1b}", keyCode: 53, window: window))
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertTrue(controller.dayDetailView.isHidden)
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist Alpha")

        // Second Escape clears the artist filter.
        window.keyDown(with: keyEvent("\u{1b}", keyCode: 53, window: window))
        XCTAssertNil(controller.store.snapshot.selectedArtist)

        // Keyboard arrows step days and Escape on chart clears selected day.
        XCTAssertTrue(controller.selectDay("2024-10-28"))
        chart.keyDown(with: keyEvent("", keyCode: 124, window: window)) // Right arrow
        XCTAssertEqual(controller.selectedDayISO, "2024-10-29")
        chart.keyDown(with: keyEvent("", keyCode: 123, window: window)) // Left arrow
        XCTAssertEqual(controller.selectedDayISO, "2024-10-28")
        chart.keyDown(with: keyEvent("\u{1b}", keyCode: 53, window: window)) // Escape
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertTrue(controller.dayDetailView.isHidden)

        // Re-clicking same bar via setSelectedIndex toggles off cleanly.
        chart.setSelectedIndex(oct28Idx, notify: true)
        XCTAssertEqual(controller.selectedDayISO, "2024-10-28")
        chart.mouseDown(with: NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: chart.convert(NSPoint(x: 42 + (CGFloat(oct28Idx) + 0.5) * chart.contentSlotWidth - chart.scrollOffset, y: 100), to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertTrue(controller.dayDetailView.isHidden)
    }

    // MARK: - Legacy fallback when days.json is absent

    @MainActor
    func testLegacyFallbackWhenDaysJSONIsMissing() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (dashURL, _) = try writeSyntheticDashboardAndDays(to: dir, includeDays: false)
        let controller = DashboardWindowController(store: DashboardStore.load(path: dashURL.path))
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        XCTAssertNil(controller.dayDetailArchive)
        XCTAssertTrue(controller.selectDay("2024-10-28"))
        XCTAssertFalse(controller.dayDetailView.isHidden)

        let summary = try XCTUnwrap(controller.dayDetailView.summary)
        XCTAssertEqual(summary.source, .legacyFallback)
        XCTAssertEqual(summary.totalMilliseconds, 1_020_000)
        XCTAssertEqual(summary.attributedArtistCount, 2)
        XCTAssertEqual(summary.unassignedTotalMilliseconds, 180_000)
        XCTAssertTrue(summary.songs.isEmpty)
        XCTAssertTrue(controller.dayDetailView.statusBannerLabel.stringValue.contains("days.json"))
        controller.dayDetailView.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(
            controller.dayDetailView.statusBannerLabel.frame.height,
            26,
            "Legacy fallback banner must wrap to full height instead of clipping to one line"
        )
    }

    // MARK: - No false day mapping on monthly bars

    @MainActor
    func testMonthlyBarsNeverMapToDayDetail() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashURL = try writeLongSpanDashboard(to: dir)
        let controller = DashboardWindowController(store: DashboardStore.load(path: dashURL.path))
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        // Select a day in 30D, then switch to All Time (monthly granularity).
        XCTAssertTrue(controller.selectDay("2024-10-28"))
        controller.setRange(.allTime)
        XCTAssertEqual(controller.store.snapshot.chartGranularity, .month)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertNil(controller.barChartView.selectedIndex)
        XCTAssertTrue(controller.dayDetailView.isHidden)

        // Attempt to select a month key or index on monthly chart: rejected.
        XCTAssertFalse(controller.selectDay("2024-10-28"))
        controller.barChartView.setSelectedIndex(0, notify: true)
        XCTAssertNil(controller.barChartView.selectedIndex)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertTrue(controller.dayDetailView.isHidden)
    }

    // MARK: - Skipped busy GPU frame always retries and never loses final redraw

    @MainActor
    func testSkippedBusyFrameRetriesAndLandsFinalRedraw() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (dashURL, _) = try writeSyntheticDashboardAndDays(to: dir, includeDays: true)
        let controller = DashboardWindowController(store: DashboardStore.load(path: dashURL.path))
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
        defer {
            window.orderOut(nil)
            window.close()
        }

        let bar = controller.barChartView
        let donut = controller.donutChartView
        bar.redrawNow()
        donut.redrawNow()
        let barDrawsBefore = bar.drawCount
        let donutDrawsBefore = donut.drawCount

        // Force one busy frame on each chart, trigger a synchronous draw, then allow retry.
        var barBusyOnce = true
        bar.forceBusyFrameForTesting = {
            if barBusyOnce { barBusyOnce = false; return true }
            return false
        }
        var donutBusyOnce = true
        donut.forceBusyFrameForTesting = {
            if donutBusyOnce { donutBusyOnce = false; return true }
            return false
        }

        bar.mtkView.draw()
        donut.mtkView.draw()
        XCTAssertEqual(bar.skippedBusyFrameCount, 1)
        XCTAssertEqual(donut.skippedBusyFrameCount, 1)
        XCTAssertTrue(bar.hasPendingBusyRetry)
        XCTAssertTrue(donut.hasPendingBusyRetry)
        XCTAssertEqual(bar.drawCount, barDrawsBefore)
        XCTAssertEqual(donut.drawCount, donutDrawsBefore)

        // Pump main loop until retry fires and lands the final redraw.
        let deadline = Date(timeIntervalSinceNow: 1.5)
        while (bar.hasPendingBusyRetry || donut.hasPendingBusyRetry || bar.drawCount == barDrawsBefore || donut.drawCount == donutDrawsBefore) && Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertFalse(bar.hasPendingBusyRetry)
        XCTAssertFalse(donut.hasPendingBusyRetry)
        XCTAssertGreaterThan(bar.drawCount, barDrawsBefore)
        XCTAssertGreaterThan(donut.drawCount, donutDrawsBefore)
    }

    // MARK: - Rapid switches, Replay containment, Statistics caching

    @MainActor
    func testRapidSwitchesReplayContainmentAndStatisticsCaching() async throws {
        let dir = try InsightTestSupport.makeDirectory()
        let statsData = try JSONEncoder().encode(StatisticsTestSupport.archive())
        try statsData.write(to: dir.appendingPathComponent(StatisticsArchive.fileName), options: .atomic)
        defer { try? FileManager.default.removeItem(at: dir) }

        let controller = DashboardWindowController(store: DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path))
        let window = try XCTUnwrap(controller.window)
        let content = try XCTUnwrap(window.contentView)
        window.setContentSize(NSSize(width: 900, height: 660))
        content.layoutSubtreeIfNeeded()
        defer { window.close() }

        // Rapid range switches keep bar chart valid and clean.
        for range in [TimeRange.days7, .days90, .allTime, .days30, .days7, .days30] {
            controller.setRange(range)
        }
        XCTAssertEqual(controller.store.snapshot.range, .days30)

        // Replay strictly contained inside sidebar pane when expanded AND collapsed.
        controller.navigation.select(.replay)
        content.layoutSubtreeIfNeeded()
        let replayReady = await InsightTestSupport.waitUntil { controller.replayView != nil }
        XCTAssertTrue(replayReady, "Replay did not become ready before timeout")
        content.layoutSubtreeIfNeeded()
        let replay = try XCTUnwrap(controller.replayView)
        let replayHost = try XCTUnwrap(replay.superview)
        XCTAssertTrue(replayHost.clipsToBounds)
        XCTAssertEqual(replayHost.convert(replayHost.bounds, to: content).minX, controller.navigation.frame.maxX, accuracy: 1)

        controller.toggleSidebar(animated: false)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.navigation.frame.width, HistoryNavigation.collapsedWidth, accuracy: 1)
        XCTAssertEqual(replayHost.convert(replayHost.bounds, to: content).minX, controller.navigation.frame.maxX, accuracy: 1)
        XCTAssertEqual(replay.frame, replayHost.bounds)
        controller.toggleSidebar(animated: false)

        // Escape exits Replay back to Overview.
        window.keyDown(with: keyEvent("\u{1b}", keyCode: 53, window: window))
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .overview)

        // Statistics view is cached and reused across tab switches (zero rebuild!).
        controller.navigation.select(.statistics)
        content.layoutSubtreeIfNeeded()
        let firstStats = try XCTUnwrap(controller.statisticsView)
        controller.navigation.select(.overview)
        content.layoutSubtreeIfNeeded()
        controller.navigation.select(.statistics)
        content.layoutSubtreeIfNeeded()
        let secondStats = try XCTUnwrap(controller.statisticsView)
        XCTAssertTrue(firstStats === secondStats)
    }

    // MARK: - Lazy async DayDetailCache controller wiring

    @MainActor
    private func waitForDayDetailSource(
        _ source: DayDetailSummary.Source,
        controller: DashboardWindowController,
        timeout: TimeInterval = 3
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while controller.dayDetailView.summary?.source != source && Date() < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    @MainActor
    func testControllerLoadsDayDetailLazilyCoalescesAndInvalidatesReplacement() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (dashURL, daysURL) = try writeSyntheticDashboardAndDays(to: dir, includeDays: true)
        let store = DashboardStore.load(path: dashURL.path)
        XCTAssertNil(store.loadError)
        let cache = DayDetailLoadCache(maxSnapshots: 2)
        let controller = DashboardWindowController(store: store)
        controller.dayDetailView.loadCache = cache
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        // No eager archive preload: day detail stays lazy until a bar is clicked.
        let beforeDecodes = await cache.decodeStartCount()
        XCTAssertEqual(beforeDecodes, 0)
        XCTAssertNil(controller.dayDetailArchive)
        XCTAssertFalse(controller.isDayArchiveLoading)

        // Rapid clicks before decode finishes: loading state is immediate, the
        // duplicate read coalesces, and the stale first completion is discarded.
        XCTAssertTrue(controller.selectDay("2024-10-28"))
        XCTAssertEqual(controller.dayDetailView.summary?.source, .loadingDaysFile)
        XCTAssertEqual(controller.dayDetailView.summary?.isoDay, "2024-10-28")
        XCTAssertTrue(controller.selectDay("2024-10-29"))
        XCTAssertEqual(controller.dayDetailView.summary?.isoDay, "2024-10-29")
        await waitForDayDetailSource(.daysFile, controller: controller)
        XCTAssertEqual(controller.dayDetailView.summary?.source, .daysFile)
        XCTAssertEqual(controller.dayDetailView.summary?.isoDay, "2024-10-29")
        XCTAssertEqual(controller.dayDetailView.summary?.songs.map(\.title), ["Track One"])
        XCTAssertFalse(controller.dayDetailView.isHidden)
        let afterCold = await cache.decodeStartCount()
        XCTAssertEqual(afterCold, 1, "Concurrent day clicks must share one detached decode")
        XCTAssertFalse(controller.isDayArchiveLoading)

        // Warm revisit reuses the cached archive without another decode.
        XCTAssertTrue(controller.clearSelectedDay())
        XCTAssertTrue(controller.dayDetailView.isHidden)
        XCTAssertTrue(controller.selectDay("2024-10-28"))
        await waitForDayDetailSource(.daysFile, controller: controller)
        XCTAssertEqual(controller.dayDetailView.summary?.isoDay, "2024-10-28")
        XCTAssertEqual(controller.dayDetailView.summary?.songs.count, 5)
        XCTAssertEqual(controller.dayDetailView.summary?.songs.first?.title, "Track One")
        let afterWarm = await cache.decodeStartCount()
        XCTAssertEqual(afterWarm, 1)

        // Atomic same-size replacement invalidates the cached snapshot and reloads.
        let originalData = try Data(contentsOf: daysURL)
        let originalText = String(decoding: originalData, as: UTF8.self)
        let replacedText = originalText.replacingOccurrences(of: "Track One", with: "Track Uno")
        XCTAssertNotEqual(replacedText, originalText)
        try Data(replacedText.utf8).write(to: daysURL, options: .atomic)
        XCTAssertTrue(controller.selectDay("2024-10-28"))
        await waitForDayDetailSource(.daysFile, controller: controller)
        XCTAssertEqual(controller.dayDetailView.summary?.songs.first?.title, "Track Uno")
        let afterReplace = await cache.decodeStartCount()
        XCTAssertEqual(afterReplace, 2, "Atomic replacement must invalidate the cached days.json snapshot")
    }

    // MARK: - Optional synthetic visual preview export

    #if AM_STATS_PREVIEWS
    @MainActor
    func testCaptureSyntheticDayDetailVisualPreviews() throws {
        guard let outputPath = ProcessInfo.processInfo.environment["VISUAL_PREVIEW_DIR"], !outputPath.isEmpty else {
            throw XCTSkip("Set VISUAL_PREVIEW_DIR to capture synthetic day detail previews.")
        }
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (dashURL, _) = try writeSyntheticDashboardAndDays(to: dir, includeDays: true)
        let controller = DashboardWindowController(store: DashboardStore.load(path: dashURL.path))
        controller.loadDayDetailArchiveSynchronouslyIfPresent()
        let window = try XCTUnwrap(controller.window)
        let content = try XCTUnwrap(window.contentView)
        defer { window.close() }

        let outURL = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)

        XCTAssertTrue(controller.selectDay("2024-10-28"))
        for size in [NSSize(width: 1140, height: 854), NSSize(width: 900, height: 660)] {
            window.setContentSize(size)
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            let file = outURL.appendingPathComponent("synthetic-day-detail-\(Int(size.width))x\(Int(size.height)).png")
            try SnapshotCapture.renderView(content, controller: controller, scale: 2.0, to: file)
        }
    }
    #endif
}
