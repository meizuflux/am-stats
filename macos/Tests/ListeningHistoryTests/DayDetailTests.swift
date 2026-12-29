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

    func testManagedGenerationDoesNotLoadStandaloneDays() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let generation = root.appendingPathComponent("snapshots").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: generation, withIntermediateDirectories: true)
        let data = Data(#"{"schemaVersion":1,"days":{}}"#.utf8)
        for directory in [root, generation] {
            try data.write(to: directory.appendingPathComponent("days.json"))
        }
        XCTAssertNil(DayDetailArchive.load(beside: root.appendingPathComponent("dashboard.json").path))
        XCTAssertNil(DayDetailArchive.load(beside: generation.appendingPathComponent("dashboard.json").path))
    }

    private func syntheticDays() -> DayDetailArchive {
        DayDetailArchive(days: [
            "2024-10-28": [
                DayDetailRow(title: "Track One", album: "Album A", artist: "Artist Alpha", genre: "Rock", reason: nil, milliseconds: 420_000),
                DayDetailRow(title: "Track Two", album: "Album A", artist: "Artist Alpha", genre: "Rock", reason: nil, milliseconds: 180_000),
                DayDetailRow(title: "Blue Note", album: "Night Set", artist: "Artist Beta", genre: "Jazz", reason: nil, milliseconds: 240_000),
                DayDetailRow(title: nil, album: nil, artist: nil, genre: nil, reason: "missing_title_or_album", milliseconds: 120_000),
                DayDetailRow(title: "Unmatched Cut", album: "Loose Single", artist: nil, genre: nil, reason: "not_in_library", milliseconds: 60_000)
            ],
            "2024-10-29": [
                DayDetailRow(title: "Track One", album: "Album A", artist: "Artist Alpha", genre: "Rock", reason: nil, milliseconds: 300_000)
            ],
            "2024-10-30": [
                DayDetailRow(title: "Outro", album: "Night Set", artist: "Artist Beta", genre: "Jazz", reason: nil, milliseconds: 420_000)
            ]
        ])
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
        let dbURL = dir.appendingPathComponent("listening.duckdb")
        let document = try JSONDecoder().decode(DashboardDocument.self, from: Data(dashboard.utf8))
        if includeDays {
            try FeatureDatabaseTestSupport.makeDatabase(
                at: dbURL,
                dashboard: document,
                days: syntheticDays()
            )
        } else {
            try DuckDBTestFixture.writeDashboardDatabase(to: dbURL, endDate: document.endDate, rows: document.rows)
        }
        return (dbURL, dbURL)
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
        let dbURL = dir.appendingPathComponent("listening.duckdb")
        let document = try JSONDecoder().decode(DashboardDocument.self, from: Data(dashboard.utf8))
        try DuckDBTestFixture.writeDashboardDatabase(to: dbURL, endDate: document.endDate, rows: document.rows)
        return dbURL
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


    @MainActor
    func testDailyBarSelectionHoverIndependenceFilterAndEscape() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (dashURL, dbURL) = try writeSyntheticDashboardAndDays(to: dir, includeDays: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("days.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbURL.path))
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

        controller.toggleArtist("Artist Alpha")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist Alpha")
        XCTAssertEqual(controller.selectedDayISO, "2024-10-28")
        let filteredSummary = try XCTUnwrap(inspector.summary)
        XCTAssertEqual(filteredSummary.filteredArtistName, "Artist Alpha")
        XCTAssertEqual(filteredSummary.totalMilliseconds, 600_000)
        XCTAssertEqual(filteredSummary.dayTotalMilliseconds, 1_020_000)
        XCTAssertEqual(filteredSummary.songs.count, 2)
        XCTAssertEqual(filteredSummary.unassignedTotalMilliseconds, 0)

        window.keyDown(with: keyEvent("\u{1b}", keyCode: 53, window: window))
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertNil(inspector.selectedDayISO)
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist Alpha")

        window.keyDown(with: keyEvent("\u{1b}", keyCode: 53, window: window))
        XCTAssertEqual(controller.store.period?.title, "2024")
        XCTAssertEqual(controller.store.snapshot.selectedArtist, "Artist Alpha")

        window.keyDown(with: keyEvent("\u{1b}", keyCode: 53, window: window))
        XCTAssertNil(controller.store.snapshot.selectedArtist)
        controller.drillIntoMonth(year: 2024, month: 10)
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertTrue(controller.selectDay("2024-10-28"))
        metal.keyDown(with: keyEvent("", keyCode: 124, window: window))
        XCTAssertEqual(metal.focusedDayNumber, CivilDate.parseISO("2024-10-29")?.dayNumber)
        metal.keyDown(with: keyEvent("", keyCode: 123, window: window))
        XCTAssertEqual(metal.focusedDayNumber, CivilDate.parseISO("2024-10-28")?.dayNumber)
        metal.keyDown(with: keyEvent("\u{1b}", keyCode: 53, window: window))
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertNil(inspector.selectedDayISO)
    }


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


    @MainActor
    private func waitForDayDetailSource(
        _ source: DayDetailSummary.Source,
        controller: DashboardWindowController,
        timeout: TimeInterval = 3
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while controller.calendarJournalView.inspectorView.summary?.source != source,
              Date() < deadline, !Task.isCancelled {
            await Task.yield()
        }
    }

    @MainActor
    func testControllerLoadsDayDetailLazilyCoalescesAndInvalidatesReplacement() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (dashURL, dbURL) = try writeSyntheticDashboardAndDays(to: dir, includeDays: true)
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

        // No eager day detail load: rows stay lazy until a day is selected.
        let beforeQueries = await cache.decodeStartCount()
        XCTAssertEqual(beforeQueries, 0)
        XCTAssertNil(controller.dayDetailArchive)

        XCTAssertTrue(controller.selectDay("2024-10-28"))
        XCTAssertEqual(inspector.summary?.source, .loadingDaysFile)
        XCTAssertEqual(inspector.summary?.isoDay, "2024-10-28")
        await waitForDayDetailSource(.daysFile, controller: controller)
        XCTAssertEqual(inspector.summary?.source, .daysFile)
        XCTAssertEqual(inspector.summary?.isoDay, "2024-10-28")
        XCTAssertEqual(inspector.summary?.songs.count, 5)
        XCTAssertEqual(inspector.summary?.songs.first?.title, "Track One")
        XCTAssertTrue(controller.calendarJournalView.isInspectorOpen)
        let afterCold = await cache.decodeStartCount()
        XCTAssertEqual(afterCold, 1)

        // Warm revisit reuses the cached selected-day result without another query.
        XCTAssertTrue(controller.clearSelectedDay())
        XCTAssertNil(inspector.selectedDayISO)
        XCTAssertTrue(controller.selectDay("2024-10-28"))
        await waitForDayDetailSource(.daysFile, controller: controller)
        XCTAssertEqual(inspector.summary?.isoDay, "2024-10-28")
        let afterWarm = await cache.decodeStartCount()
        XCTAssertEqual(afterWarm, 1)

        XCTAssertTrue(controller.selectDay("2024-10-29"))
        await waitForDayDetailSource(.daysFile, controller: controller)
        XCTAssertEqual(inspector.summary?.isoDay, "2024-10-29")
        XCTAssertEqual(inspector.summary?.songs.map(\.title), ["Track One"])

        // Atomic same-path database replacement invalidates the cached snapshot.
        let replacementURL = dir.appendingPathComponent("replacement.duckdb")
        var days = syntheticDays()
        var rows = try XCTUnwrap(days.days["2024-10-28"])
        rows[0] = DayDetailRow(title: "Track Uno", album: "Album A", artist: "Artist Alpha", genre: "Rock", reason: nil, milliseconds: 420_000)
        let updatedArchive = DayDetailArchive(
            days: ["2024-10-28": rows, "2024-10-29": days.days["2024-10-29"] ?? [], "2024-10-30": days.days["2024-10-30"] ?? []],
            playCoverage: days.playCoverage
        )
        days = updatedArchive
        let document = DashboardDocument(schemaVersion: 1, endDate: "2024-10-30", rows: [
            DashboardRow(date: "2024-10-28", artist: "Artist Alpha", genre: "Rock", milliseconds: 600_000),
            DashboardRow(date: "2024-10-28", artist: "Artist Beta", genre: "Jazz", milliseconds: 240_000),
            DashboardRow(date: "2024-10-28", artist: nil, genre: nil, milliseconds: 180_000),
            DashboardRow(date: "2024-10-29", artist: "Artist Alpha", genre: "Rock", milliseconds: 300_000),
            DashboardRow(date: "2024-10-30", artist: "Artist Beta", genre: "Jazz", milliseconds: 420_000)
        ])
        try FeatureDatabaseTestSupport.makeDatabase(at: replacementURL, dashboard: document, days: days)
        _ = try FileManager.default.replaceItemAt(dbURL, withItemAt: replacementURL)
        XCTAssertTrue(controller.selectDay("2024-10-28"))
        await waitForDayDetailSource(.daysFile, controller: controller)
        XCTAssertEqual(inspector.summary?.songs.first?.title, "Track Uno")
        let afterReplace = await cache.decodeStartCount()
        XCTAssertEqual(afterReplace, 3, "Atomic database replacement must invalidate cached day rows")
    }
}
