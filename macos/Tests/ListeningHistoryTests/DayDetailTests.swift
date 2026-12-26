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
        controller.navigation.select(.years)
        controller.drillIntoMonth(year: 2024, month: 10)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        let inspector = controller.calendarJournalView.inspectorView
        let metal = controller.calendarJournalView.metalView

        // Select Oct 28.
        XCTAssertTrue(controller.selectDay("2024-10-28"))
        XCTAssertEqual(controller.selectedDayISO, "2024-10-28")
        XCTAssertEqual(controller.calendarJournalView.selectedDayISO, "2024-10-28")
        XCTAssertTrue(controller.calendarJournalView.isInspectorOpen)

        let summary = try XCTUnwrap(inspector.summary)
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

        // Artist filter preserves selected day and updates day inspector honestly.
        controller.toggleArtist("Artist Alpha")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist Alpha")
        XCTAssertEqual(controller.selectedDayISO, "2024-10-28")
        let filteredSummary = try XCTUnwrap(inspector.summary)
        XCTAssertEqual(filteredSummary.filteredArtistName, "Artist Alpha")
        XCTAssertEqual(filteredSummary.totalMilliseconds, 600_000)
        XCTAssertEqual(filteredSummary.dayTotalMilliseconds, 1_020_000)
        XCTAssertEqual(filteredSummary.songs.count, 2)
        XCTAssertEqual(filteredSummary.unassignedTotalMilliseconds, 0)

        // First Escape clears day selection while preserving the artist filter.
        window.keyDown(with: keyEvent("\u{1b}", keyCode: 53, window: window))
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertNil(inspector.selectedDayISO)
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist Alpha")

        // Calendar back steps out of the drilled month before clearing the filter.
        window.keyDown(with: keyEvent("\u{1b}", keyCode: 53, window: window))
        XCTAssertEqual(controller.store.period?.title, "2024")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist Alpha")

        // Next Escape clears the artist filter.
        window.keyDown(with: keyEvent("\u{1b}", keyCode: 53, window: window))
        XCTAssertNil(controller.store.snapshot.selectedArtist)
        controller.drillIntoMonth(year: 2024, month: 10)
        window.contentView?.layoutSubtreeIfNeeded()

        // Keyboard arrows move focus in CalendarJournalMetalView and Escape clears day.
        XCTAssertTrue(controller.selectDay("2024-10-28"))
        metal.keyDown(with: keyEvent("", keyCode: 124, window: window)) // Right arrow
        XCTAssertEqual(metal.focusedDayNumber, CivilDate.parseISO("2024-10-29")?.dayNumber)
        metal.keyDown(with: keyEvent("", keyCode: 123, window: window)) // Left arrow
        XCTAssertEqual(metal.focusedDayNumber, CivilDate.parseISO("2024-10-28")?.dayNumber)
        metal.keyDown(with: keyEvent("\u{1b}", keyCode: 53, window: window)) // Escape
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertNil(inspector.selectedDayISO)
    }

    // MARK: - Legacy fallback when days.json is absent

    @MainActor
    func testLegacyFallbackWhenDaysJSONIsMissing() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (dashURL, _) = try writeSyntheticDashboardAndDays(to: dir, includeDays: false)
        let controller = DashboardWindowController(store: DashboardStore.load(path: dashURL.path))
        controller.navigation.select(.years)
        controller.drillIntoMonth(year: 2024, month: 10)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        XCTAssertNil(controller.dayDetailArchive)
        XCTAssertTrue(controller.selectDay("2024-10-28"))
        XCTAssertTrue(controller.calendarJournalView.isInspectorOpen)

        let summary = try XCTUnwrap(controller.calendarJournalView.inspectorView.summary)
        XCTAssertEqual(summary.source, .legacyFallback)
        XCTAssertEqual(summary.totalMilliseconds, 1_020_000)
        XCTAssertEqual(summary.attributedArtistCount, 2)
        XCTAssertEqual(summary.unassignedTotalMilliseconds, 180_000)
        XCTAssertTrue(summary.songs.isEmpty)
    }

    // MARK: - Out-of-range dates never select

    @MainActor
    func testMonthlyBarsNeverMapToDayDetail() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashURL = try writeLongSpanDashboard(to: dir)
        let controller = DashboardWindowController(store: DashboardStore.load(path: dashURL.path))
        controller.navigation.select(.years)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        XCTAssertFalse(controller.selectDay("2099-01-01"))
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertNil(controller.calendarJournalView.inspectorView.selectedDayISO)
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

        let bar = MetalBarChartView(frame: NSRect(x: 0, y: 0, width: 600, height: 220))
        bar.update(
            series: controller.store.snapshot.chartBuckets,
            range: controller.store.snapshot.range,
            granularity: controller.store.snapshot.chartGranularity,
            selectedArtist: nil,
            dailyAverage: controller.store.snapshot.chartAverageMinutes,
            yAxisUpperBound: controller.store.snapshot.yAxisUpperBound
        )
        let donut = MetalDonutChartView(frame: NSRect(x: 0, y: 240, width: 220, height: 220))
        donut.update(
            genres: controller.store.snapshot.genreBreakdown,
            totalMilliseconds: controller.store.snapshot.totalMilliseconds
        )
        window.contentView?.addSubview(bar)
        window.contentView?.addSubview(donut)
        window.contentView?.layoutSubtreeIfNeeded()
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

    // MARK: - Lazy async DayDetailCache inspector wiring

    @MainActor
    private func waitForDayDetailSource(
        _ source: DayDetailSummary.Source,
        controller: DashboardWindowController,
        timeout: TimeInterval = 3
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while controller.calendarJournalView.inspectorView.summary?.source != source && Date() < deadline {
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
        let inspector = controller.calendarJournalView.inspectorView
        inspector.loadCache = cache
        controller.navigation.select(.years)
        controller.drillIntoMonth(year: 2024, month: 10)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        // No eager archive preload: day detail stays lazy until a day is selected.
        let beforeDecodes = await cache.decodeStartCount()
        XCTAssertEqual(beforeDecodes, 0)
        XCTAssertNil(controller.dayDetailArchive)

        // Rapid selections before decode finishes: loading state is immediate, the
        // duplicate read coalesces, and the stale first completion is discarded.
        XCTAssertTrue(controller.selectDay("2024-10-28"))
        XCTAssertEqual(inspector.summary?.source, .loadingDaysFile)
        XCTAssertEqual(inspector.summary?.isoDay, "2024-10-28")
        XCTAssertTrue(controller.selectDay("2024-10-29"))
        XCTAssertEqual(inspector.summary?.isoDay, "2024-10-29")
        await waitForDayDetailSource(.daysFile, controller: controller)
        XCTAssertEqual(inspector.summary?.source, .daysFile)
        XCTAssertEqual(inspector.summary?.isoDay, "2024-10-29")
        XCTAssertEqual(inspector.summary?.songs.map(\.title), ["Track One"])
        XCTAssertTrue(controller.calendarJournalView.isInspectorOpen)
        let afterCold = await cache.decodeStartCount()
        XCTAssertEqual(afterCold, 1, "Concurrent day clicks must share one detached decode")

        // Warm revisit reuses the cached archive without another decode.
        XCTAssertTrue(controller.clearSelectedDay())
        XCTAssertNil(inspector.selectedDayISO)
        XCTAssertTrue(controller.selectDay("2024-10-28"))
        await waitForDayDetailSource(.daysFile, controller: controller)
        XCTAssertEqual(inspector.summary?.isoDay, "2024-10-28")
        XCTAssertEqual(inspector.summary?.songs.count, 5)
        XCTAssertEqual(inspector.summary?.songs.first?.title, "Track One")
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
        XCTAssertEqual(inspector.summary?.songs.first?.title, "Track Uno")
        let afterReplace = await cache.decodeStartCount()
        XCTAssertEqual(afterReplace, 2, "Atomic replacement must invalidate the cached days.json snapshot")
    }

}
