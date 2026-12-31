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

    private static let cacheLock = NSLock()
    private static nonisolated(unsafe) var cachedSyntheticDBs: [Bool: URL] = [:]

    private func writeSyntheticDashboardAndDays(to dir: URL, includeDays: Bool = true) throws -> (URL, URL) {
        Self.cacheLock.lock()
        defer { Self.cacheLock.unlock() }
        let dbURL = dir.appendingPathComponent("listening.duckdb")
        if let cached = Self.cachedSyntheticDBs[includeDays], FileManager.default.fileExists(atPath: cached.path) {
            try? FileManager.default.removeItem(at: dbURL)
            try FileManager.default.copyItem(at: cached, to: dbURL)
            return (dbURL, dbURL)
        }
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
        let cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("day-detail-shared-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let cached = cacheDir.appendingPathComponent(includeDays ? "with-days.duckdb" : "no-days.duckdb")
        let document = try JSONDecoder().decode(DashboardDocument.self, from: Data(dashboard.utf8))
        if includeDays {
            try FeatureDatabaseTestSupport.makeDatabase(
                at: cached,
                dashboard: document,
                days: syntheticDays()
            )
        } else {
            try DuckDBTestFixture.writeDashboardDatabase(to: cached, endDate: document.endDate, rows: document.rows)
        }
        Self.cachedSyntheticDBs[includeDays] = cached
        try? FileManager.default.removeItem(at: dbURL)
        try FileManager.default.copyItem(at: cached, to: dbURL)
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



    @MainActor
    func testDailyBarSelectionHoverIndependenceFilterAndEscape() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (dashURL, dbURL) = try writeSyntheticDashboardAndDays(to: dir, includeDays: true)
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

    // MARK: - Golden equivalence for DayDetailBuilder per-day lookup
    //
    // These tests pin DayDetailBuilder.build aggregates (totals, counts,
    // ordering, unknown-attribution handling) against the synthetic fixtures
    // above. They must pass identically whether the builder scans
    // `store.entries` or reads a per-day index: any drift here means the
    // indexed lookup changed observable behavior.

    private func makeGoldenStore() throws -> DashboardStore {
        DashboardStore(
            rawRows: [
                DashboardRow(date: "2024-10-28", artist: "Artist Alpha", genre: "Rock", milliseconds: 600_000),
                DashboardRow(date: "2024-10-28", artist: "Artist Beta", genre: "Jazz", milliseconds: 240_000),
                DashboardRow(date: "2024-10-28", artist: nil, genre: nil, milliseconds: 180_000),
                DashboardRow(date: "2024-10-29", artist: "Artist Alpha", genre: "Rock", milliseconds: 300_000),
                DashboardRow(date: "2024-10-30", artist: "Artist Beta", genre: "Jazz", milliseconds: 420_000)
            ],
            endDate: try XCTUnwrap(CivilDate.parseISO("2024-10-30"))
        )
    }

    func testBuilderFallbackGoldenAggregates() throws {
        let store = try makeGoldenStore()

        // Mixed day with unknown attribution (2024-10-28).
        let mixed = try XCTUnwrap(DayDetailBuilder.build(
            isoDay: "2024-10-28", store: store, day: nil, selectedArtistIndex: nil))
        XCTAssertEqual(mixed.source, .aggregateFallback)
        XCTAssertEqual(mixed.totalMilliseconds, 1_020_000)
        XCTAssertEqual(mixed.dayTotalMilliseconds, 1_020_000)
        XCTAssertEqual(mixed.attributedArtistCount, 2)
        XCTAssertEqual(mixed.unassignedTotalMilliseconds, 180_000)
        XCTAssertEqual(mixed.artists.map(\.name),
                       ["Artist Alpha", "Artist Beta", UnassignedArtistStat.displayName])
        XCTAssertEqual(mixed.artists.map(\.milliseconds), [600_000, 240_000, 180_000])
        XCTAssertEqual(mixed.artists.map(\.genre), ["Rock", "Jazz", "No artist attribution"])
        XCTAssertEqual(mixed.artists.map(\.isUnassigned), [false, false, true])
        XCTAssertTrue(mixed.totalsMatchDashboard)
        XCTAssertTrue(mixed.songs.isEmpty)
        XCTAssertTrue(mixed.unassignedReasons.isEmpty)
        XCTAssertEqual(mixed.missingTitleRowCount, 0)
        XCTAssertNil(mixed.emptyMessage)
        XCTAssertFalse(mixed.playCountsAvailable)
        XCTAssertNil(mixed.playCoverageThrough)
        XCTAssertNil(mixed.filteredArtistName)

        // Day with no unknown-attribution rows: unassigned total stays 0.
        let knownOnly = try XCTUnwrap(DayDetailBuilder.build(
            isoDay: "2024-10-29", store: store, day: nil, selectedArtistIndex: nil))
        XCTAssertEqual(knownOnly.totalMilliseconds, 300_000)
        XCTAssertEqual(knownOnly.dayTotalMilliseconds, 300_000)
        XCTAssertEqual(knownOnly.attributedArtistCount, 1)
        XCTAssertEqual(knownOnly.unassignedTotalMilliseconds, 0)
        XCTAssertEqual(knownOnly.artists.map(\.name), ["Artist Alpha"])

        // Empty day inside the covered span.
        let empty = try XCTUnwrap(DayDetailBuilder.build(
            isoDay: "2024-10-27", store: store, day: nil, selectedArtistIndex: nil))
        XCTAssertEqual(empty.totalMilliseconds, 0)
        XCTAssertEqual(empty.dayTotalMilliseconds, 0)
        XCTAssertEqual(empty.attributedArtistCount, 0)
        XCTAssertEqual(empty.unassignedTotalMilliseconds, 0)
        XCTAssertTrue(empty.artists.isEmpty)
        XCTAssertEqual(empty.emptyMessage, "No recorded listening on Oct 27, 2024.")

        // Days outside the covered span (far past and future) are empty too.
        for isoDay in ["2020-01-01", "2025-01-01"] {
            let outside = try XCTUnwrap(DayDetailBuilder.build(
                isoDay: isoDay, store: store, day: nil, selectedArtistIndex: nil))
            XCTAssertEqual(outside.totalMilliseconds, 0, isoDay)
            XCTAssertEqual(outside.dayTotalMilliseconds, 0, isoDay)
            XCTAssertTrue(outside.artists.isEmpty, isoDay)
            XCTAssertNotNil(outside.emptyMessage, isoDay)
        }
    }

    func testBuilderMatchesEntryScanOracle() throws {
        let store = try makeGoldenStore()
        let alphaIndex = try XCTUnwrap(store.artistNames.firstIndex(of: "Artist Alpha"))
        let unknownIndex = try XCTUnwrap(store.artistIsUnknown.firstIndex(of: true))

        // Independent oracle: the original full-scan accumulation over
        // `store.entries`, reimplemented here from the entries themselves.
        func oracle(isoDay: String) -> (total: Int64, perArtist: [Int: Int64], unassigned: Int64) {
            let civil = CivilDate.parseISO(isoDay)!
            let daysAgo = store.endDayNumber - civil.dayNumber
            var total: Int64 = 0
            var perArtist: [Int: Int64] = [:]
            var unassigned: Int64 = 0
            for entry in store.entries where entry.daysAgo == daysAgo {
                total += entry.milliseconds
                perArtist[entry.artistIndex] = (perArtist[entry.artistIndex] ?? 0) + entry.milliseconds
                if store.artistIsUnknown[entry.artistIndex] {
                    unassigned += entry.milliseconds
                }
            }
            return (total, perArtist, unassigned)
        }

        for isoDay in ["2024-10-27", "2024-10-28", "2024-10-29", "2024-10-30", "2020-01-01", "2025-01-01"] {
            let expected = oracle(isoDay: isoDay)
            let summary = try XCTUnwrap(DayDetailBuilder.build(
                isoDay: isoDay, store: store, day: nil, selectedArtistIndex: nil))
            XCTAssertEqual(summary.dayTotalMilliseconds, expected.total, isoDay)
            XCTAssertEqual(summary.unassignedTotalMilliseconds, expected.unassigned, isoDay)
            XCTAssertEqual(summary.artists.reduce(0) { $0 + $1.milliseconds }, expected.total, isoDay)
            XCTAssertEqual(summary.attributedArtistCount,
                           expected.perArtist.filter { !store.artistIsUnknown[$0.key] && $0.value > 0 }.count,
                           isoDay)
            // Artists stay sorted by milliseconds desc, then name asc, with any
            // unassigned bucket appended last.
            let attributed = summary.artists.filter { !$0.isUnassigned }
            XCTAssertEqual(attributed.map(\.milliseconds),
                           attributed.map(\.milliseconds).sorted(by: >), isoDay)
            if summary.artists.last?.isUnassigned == true {
                XCTAssertEqual(summary.artists.dropLast().allSatisfy { !$0.isUnassigned }, true, isoDay)
            }

            let alphaFiltered = try XCTUnwrap(DayDetailBuilder.build(
                isoDay: isoDay, store: store, day: nil, selectedArtistIndex: alphaIndex))
            XCTAssertEqual(alphaFiltered.totalMilliseconds, expected.perArtist[alphaIndex] ?? 0, isoDay)

            let unknownFiltered = try XCTUnwrap(DayDetailBuilder.build(
                isoDay: isoDay, store: store, day: nil, selectedArtistIndex: unknownIndex))
            XCTAssertEqual(unknownFiltered.totalMilliseconds, expected.perArtist[unknownIndex] ?? 0, isoDay)
            XCTAssertEqual(unknownFiltered.unassignedTotalMilliseconds,
                           unknownFiltered.totalMilliseconds, isoDay)
        }
    }

    func testBuilderFallbackArtistFilterGolden() throws {
        let store = try makeGoldenStore()
        let alphaIndex = try XCTUnwrap(store.artistNames.firstIndex(of: "Artist Alpha"))
        let unknownIndex = try XCTUnwrap(store.artistIsUnknown.firstIndex(of: true))

        let alpha = try XCTUnwrap(DayDetailBuilder.build(
            isoDay: "2024-10-28", store: store, day: nil, selectedArtistIndex: alphaIndex))
        XCTAssertEqual(alpha.totalMilliseconds, 600_000)
        XCTAssertEqual(alpha.dayTotalMilliseconds, 1_020_000)
        XCTAssertEqual(alpha.attributedArtistCount, 1)
        XCTAssertEqual(alpha.unassignedTotalMilliseconds, 0)
        XCTAssertEqual(alpha.artists.map(\.name), ["Artist Alpha"])
        XCTAssertEqual(alpha.filteredArtistName, "Artist Alpha")
        XCTAssertFalse(alpha.filteredArtistIsUnassigned)

        let unassigned = try XCTUnwrap(DayDetailBuilder.build(
            isoDay: "2024-10-28", store: store, day: nil, selectedArtistIndex: unknownIndex))
        XCTAssertEqual(unassigned.totalMilliseconds, 180_000)
        XCTAssertEqual(unassigned.dayTotalMilliseconds, 1_020_000)
        XCTAssertEqual(unassigned.attributedArtistCount, 0)
        XCTAssertEqual(unassigned.unassignedTotalMilliseconds, 180_000)
        XCTAssertEqual(unassigned.artists.map(\.name), [UnassignedArtistStat.displayName])
        XCTAssertEqual(unassigned.artists.map(\.isUnassigned), [true])
        XCTAssertTrue(unassigned.filteredArtistIsUnassigned)

        // Artist filter with no listening that day keeps the day total honest.
        let absent = try XCTUnwrap(DayDetailBuilder.build(
            isoDay: "2024-10-30", store: store, day: nil, selectedArtistIndex: alphaIndex))
        XCTAssertEqual(absent.totalMilliseconds, 0)
        XCTAssertEqual(absent.dayTotalMilliseconds, 420_000)
        XCTAssertEqual(absent.unassignedTotalMilliseconds, 0)
        XCTAssertTrue(absent.artists.isEmpty)
        XCTAssertEqual(absent.emptyMessage,
                       "No recorded listening for Artist Alpha on Oct 30, 2024.")
    }

    func testBuilderDaysFileGoldenAggregates() throws {
        let store = try makeGoldenStore()
        let rows = try XCTUnwrap(syntheticDays().days["2024-10-28"])
        let day = DayDetailDatabaseDay(rows: rows, coverage: nil)

        let summary = try XCTUnwrap(DayDetailBuilder.build(
            isoDay: "2024-10-28", store: store, day: day, selectedArtistIndex: nil))
        XCTAssertEqual(summary.source, .daysFile)
        XCTAssertEqual(summary.totalMilliseconds, 1_020_000)
        XCTAssertEqual(summary.dayTotalMilliseconds, 1_020_000)
        XCTAssertTrue(summary.totalsMatchDashboard)
        XCTAssertEqual(summary.songs.map(\.title),
                       ["Track One", "Blue Note", "Track Two", nil, "Unmatched Cut"])
        XCTAssertEqual(summary.songs.map(\.milliseconds),
                       [420_000, 240_000, 180_000, 120_000, 60_000])
        XCTAssertEqual(summary.missingTitleRowCount, 1)
        XCTAssertEqual(summary.attributedArtistCount, 2)
        XCTAssertEqual(summary.unassignedTotalMilliseconds, 180_000)
        XCTAssertEqual(summary.unassignedReasons.map(\.code),
                       ["missing_title_or_album", "not_in_library"])
        XCTAssertEqual(summary.unassignedReasons.map(\.milliseconds), [120_000, 60_000])
        XCTAssertEqual(summary.artists.map(\.name),
                       ["Artist Alpha", "Artist Beta", UnassignedArtistStat.displayName])
        XCTAssertNil(summary.playCoverageThrough)

        // Filtered view still validates against the full dashboard day total.
        let alphaIndex = try XCTUnwrap(store.artistNames.firstIndex(of: "Artist Alpha"))
        let filtered = try XCTUnwrap(DayDetailBuilder.build(
            isoDay: "2024-10-28", store: store, day: day, selectedArtistIndex: alphaIndex))
        XCTAssertEqual(filtered.totalMilliseconds, 600_000)
        XCTAssertEqual(filtered.dayTotalMilliseconds, 1_020_000)
        XCTAssertTrue(filtered.totalsMatchDashboard)
        XCTAssertEqual(filtered.songs.count, 2)
        XCTAssertEqual(filtered.unassignedTotalMilliseconds, 0)

        // A one-millisecond drift in the day rows must flip the match flag:
        // dashboard totals come from the store lookup, not the day rows.
        var drifted = rows
        drifted[0] = DayDetailRow(
            title: "Track One", album: "Album A", artist: "Artist Alpha",
            genre: "Rock", reason: nil, milliseconds: 420_001)
        let driftDay = DayDetailDatabaseDay(rows: drifted, coverage: nil)
        let driftedSummary = try XCTUnwrap(DayDetailBuilder.build(
            isoDay: "2024-10-28", store: store, day: driftDay, selectedArtistIndex: nil))
        XCTAssertEqual(driftedSummary.dayTotalMilliseconds, 1_020_001)
        XCTAssertEqual(driftedSummary.totalMilliseconds, 1_020_001)
        XCTAssertFalse(driftedSummary.totalsMatchDashboard)
    }

    func testBuilderDaysFileUnassignedWithoutStoreUnknownIndex() throws {
        // Store has no unknown-attribution rows, so there is no unknown artist
        // index; the days-file unassigned bucket must report a nil index.
        let store = DashboardStore(
            rawRows: [
                DashboardRow(date: "2024-10-28", artist: "Artist Alpha", genre: "Rock", milliseconds: 600_000)
            ],
            endDate: try XCTUnwrap(CivilDate.parseISO("2024-10-30"))
        )
        XCTAssertNil(store.artistIsUnknown.firstIndex(of: true))
        let day = DayDetailDatabaseDay(rows: [
            DayDetailRow(title: "Track One", album: "Album A", artist: "Artist Alpha",
                         genre: "Rock", reason: nil, milliseconds: 600_000),
            DayDetailRow(title: nil, album: nil, artist: nil, genre: nil,
                         reason: "missing_title_or_album", milliseconds: 120_000)
        ], coverage: nil)

        let summary = try XCTUnwrap(DayDetailBuilder.build(
            isoDay: "2024-10-28", store: store, day: day, selectedArtistIndex: nil))
        XCTAssertEqual(summary.dayTotalMilliseconds, 720_000)
        XCTAssertFalse(summary.totalsMatchDashboard)
        XCTAssertEqual(summary.attributedArtistCount, 1)
        XCTAssertEqual(summary.unassignedTotalMilliseconds, 120_000)
        let bucket = try XCTUnwrap(summary.artists.last)
        XCTAssertTrue(bucket.isUnassigned)
        XCTAssertNil(bucket.artistIndex)
        XCTAssertEqual(bucket.milliseconds, 120_000)
    }

    func testBuilderOverflowReturnsNil() throws {
        // Checked day-total accumulation must overflow to nil identically
        // regardless of lookup path or row order.
        for rows in [
            [
                DashboardRow(date: "2024-10-28", artist: "Artist Alpha", genre: "Rock", milliseconds: Int64.max),
                DashboardRow(date: "2024-10-28", artist: "Artist Alpha", genre: "Rock", milliseconds: 1)
            ],
            [
                DashboardRow(date: "2024-10-28", artist: "Artist Alpha", genre: "Rock", milliseconds: 1),
                DashboardRow(date: "2024-10-28", artist: "Artist Alpha", genre: "Rock", milliseconds: Int64.max)
            ]
        ] {
            let store = DashboardStore(
                rawRows: rows,
                endDate: try XCTUnwrap(CivilDate.parseISO("2024-10-30")))
            XCTAssertNil(DayDetailBuilder.build(
                isoDay: "2024-10-28", store: store, day: nil, selectedArtistIndex: nil))
        }

        let single = DashboardStore(
            rawRows: [
                DashboardRow(date: "2024-10-28", artist: "Artist Alpha", genre: "Rock", milliseconds: Int64.max)
            ],
            endDate: try XCTUnwrap(CivilDate.parseISO("2024-10-30")))
        let summary = try XCTUnwrap(DayDetailBuilder.build(
            isoDay: "2024-10-28", store: single, day: nil, selectedArtistIndex: nil))
        XCTAssertEqual(summary.totalMilliseconds, Int64.max)
    }

    @MainActor
    private func waitForInspectorAggregateFallback(
        _ inspector: CalendarDayInspectorView,
        timeout: TimeInterval = 3
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while inspector.summary?.source != .aggregateFallback, Date() < deadline, !Task.isCancelled {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @MainActor
    private func statusBannerFields(in view: NSView) -> [NSTextField] {
        var fields = (view as? NSTextField).map { [$0] } ?? []
        for subview in view.subviews {
            fields.append(contentsOf: statusBannerFields(in: subview))
        }
        return fields
    }

    @MainActor
    func testInspectorSurfacesMissingDayDetailInsteadOfSilentAggregateFallback() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (dashURL, _) = try writeSyntheticDashboardAndDays(to: dir, includeDays: true)
        let store = DashboardStore.load(path: dashURL.path)
        XCTAssertNil(store.loadError)

        let inspector = CalendarDayInspectorView(frame: NSRect(x: 0, y: 0, width: 900, height: 304))
        // Reader returning nil is the cache's .missing signal (no day-detail capability).
        inspector.loadCache = DayDetailLoadCache(maxSnapshots: 2, reader: { _, _ in nil })
        inspector.load(
            isoDay: "2024-10-28",
            store: store,
            selectedArtistIndex: nil,
            canStepPrevious: false,
            canStepNext: false
        )
        await waitForInspectorAggregateFallback(inspector)

        let summary = try XCTUnwrap(inspector.summary)
        XCTAssertEqual(summary.source, .aggregateFallback)
        XCTAssertEqual(summary.totalMilliseconds, 1_020_000, "Aggregate totals must remain visible on day-detail failure")
        XCTAssertTrue(summary.songs.isEmpty, "No track breakdown may be fabricated on day-detail failure")

        let banners = statusBannerFields(in: inspector).filter {
            $0.stringValue.contains("Track breakdown")
        }
        XCTAssertFalse(banners.isEmpty, "Inspector must surface a distinct track-breakdown failure in the status banner")
        let banner = try XCTUnwrap(banners.first)
        XCTAssertFalse(banner.isHidden)
        XCTAssertNotEqual(banner.stringValue, "Aggregate totals only")
        XCTAssertTrue(
            banner.stringValue.contains("unavailable") || banner.stringValue.contains("could not be read"),
            "Failure banner should be honest about the missing breakdown, got: \(banner.stringValue)"
        )
    }

    @MainActor
    func testInspectorSurfacesInvalidDayDetailInsteadOfSilentAggregateFallback() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (dashURL, _) = try writeSyntheticDashboardAndDays(to: dir, includeDays: true)
        let store = DashboardStore.load(path: dashURL.path)
        XCTAssertNil(store.loadError)

        struct ForcedReadFailure: Error {}
        let inspector = CalendarDayInspectorView(frame: NSRect(x: 0, y: 0, width: 900, height: 304))
        inspector.loadCache = DayDetailLoadCache(maxSnapshots: 2, reader: { _, _ in
            throw ForcedReadFailure()
        })
        inspector.load(
            isoDay: "2024-10-28",
            store: store,
            selectedArtistIndex: nil,
            canStepPrevious: false,
            canStepNext: false
        )
        await waitForInspectorAggregateFallback(inspector)

        let summary = try XCTUnwrap(inspector.summary)
        XCTAssertEqual(summary.source, .aggregateFallback)
        XCTAssertEqual(summary.totalMilliseconds, 1_020_000)
        XCTAssertTrue(summary.songs.isEmpty, "No track breakdown may be fabricated on day-detail failure")

        let banners = statusBannerFields(in: inspector).filter {
            $0.stringValue.contains("Track breakdown")
        }
        XCTAssertFalse(banners.isEmpty, "Inspector must surface a distinct track-breakdown failure in the status banner")
        let banner = try XCTUnwrap(banners.first)
        XCTAssertFalse(banner.isHidden)
        XCTAssertNotEqual(banner.stringValue, "Aggregate totals only")
        XCTAssertTrue(
            banner.stringValue.contains("could not be read") || banner.stringValue.contains("unavailable"),
            "Failure banner should be honest about the unreadable breakdown, got: \(banner.stringValue)"
        )
    }
}
