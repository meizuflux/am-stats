import XCTest
import AppKit
@testable import ListeningHistory

final class DashboardStoreTests: XCTestCase {
    private var fixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("synthetic_snapshot.json")
    }

    private func fixtureStore() -> DashboardStore {
        DashboardStore.load(path: fixtureURL.path)
    }

    private func withTemporaryJSON(_ contents: String, body: (String) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("listening-history-test-\(UUID().uuidString).json")
        try contents.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(url.path)
    }

    // MARK: - Synthetic fixture loading

    func testLoadsSyntheticFixtureFromAbsolutePath() {
        let store = fixtureStore()
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.entries.count, 19)
        XCTAssertEqual(store.endDate.isoString, "2024-03-15")
        XCTAssertEqual(store.snapshot.endDateISO, "2024-03-15")

        XCTAssertEqual(store.computeTotalMilliseconds(for: .days7), 5_390_000)
        XCTAssertEqual(store.computeTotalMilliseconds(for: .days30), 5_750_000)
        XCTAssertEqual(store.computeTotalMilliseconds(for: .days90), 6_410_000)
        XCTAssertEqual(store.computeTotalMinutes(for: .days7), 90)
        XCTAssertEqual(store.computeTotalMinutes(for: .days30), 96)
        XCTAssertEqual(store.computeTotalMinutes(for: .days90), 107)

        let s = store.snapshot
        XCTAssertEqual(s.range, .days30)
        XCTAssertEqual(s.totalMilliseconds, 5_750_000)
        XCTAssertEqual(s.totalMinutes, 96)
        XCTAssertEqual(s.windowTotalMilliseconds, 5_750_000)
        XCTAssertEqual(s.dailySeries.count, 30)
        XCTAssertEqual(s.dailySeries.first?.isoDay, "2024-02-15")
        XCTAssertEqual(s.dailySeries.last?.isoDay, "2024-03-15")
        XCTAssertEqual(s.activeDaysCount, 5)
        XCTAssertEqual(s.peakDay?.isoDay, "2024-03-15")
        XCTAssertEqual(s.peakDay?.milliseconds, 3_080_000)
        XCTAssertEqual(s.peakDay?.minutes, 51)

        // The 2024-03-15 day aggregates 40s + 40s + 30m + 20m = 51m33s,
        // rounding once to 51m (per-row rounding would have produced 52m).
        let endDay = s.dailySeries.last
        XCTAssertEqual(endDay?.milliseconds, 3_080_000)
        XCTAssertEqual(endDay?.minutes, 51)

        // 7d and 90d windows are relative to the supplied endDate, not a hardcoded date.
        XCTAssertEqual(TimeRange.days7.startDayNumber(endDayNumber: store.endDayNumber), CivilDate.parseISO("2024-03-09")?.dayNumber)
        XCTAssertEqual(TimeRange.days30.startDayNumber(endDayNumber: store.endDayNumber), CivilDate.parseISO("2024-02-15")?.dayNumber)
        XCTAssertEqual(TimeRange.days90.startDayNumber(endDayNumber: store.endDayNumber), CivilDate.parseISO("2023-12-17")?.dayNumber)
        XCTAssertEqual(TimeRange.days7.displaySpan(endDayNumber: store.endDayNumber), "Mar 9 – Mar 15, 2024")
        XCTAssertEqual(TimeRange.days90.displaySpan(endDayNumber: store.endDayNumber), "Dec 17, 2023 – Mar 15, 2024")
        // 2023-12-16 row (999000 ms) and 2024-03-08 row are excluded from 90d/7d respectively.
        XCTAssertEqual(store.computeTotalMilliseconds(for: .days90), 6_410_000)
        XCTAssertNotEqual(store.computeTotalMilliseconds(for: .days90), 6_410_000 + 999_000)
    }

    // MARK: - Rounding after aggregation

    func testAggregatesMillisecondsBeforeRounding() throws {
        let json = """
        {
          "schemaVersion": 1,
          "endDate": "2024-03-15",
          "rows": [
            {"date": "2024-03-14", "artist": "A", "genre": "G", "milliseconds": 40000},
            {"date": "2024-03-15", "artist": "A", "genre": "G", "milliseconds": 40000}
          ]
        }
        """
        try withTemporaryJSON(json) { path in
            let store = DashboardStore.load(path: path)
            XCTAssertNil(store.loadError)
            let s = store.snapshot
            XCTAssertEqual(s.totalMilliseconds, 80_000)
            XCTAssertEqual(s.totalMinutes, 1) // not 0m + 0m, not 2m
            XCTAssertEqual(s.dailySeries[28].minutes, 1) // 40000 ms rounds to 1m per day
            XCTAssertEqual(s.dailySeries[29].minutes, 1)
            XCTAssertEqual(s.rankedArtists.first?.milliseconds, 80_000)
            XCTAssertEqual(s.rankedArtists.first?.minutes, 1)
            XCTAssertEqual(FormatSupport.formatDuration(milliseconds: 80_000), "1m")
            XCTAssertEqual(FormatSupport.formatDuration(milliseconds: 29_999), "<1m")
            XCTAssertEqual(FormatSupport.formatDuration(milliseconds: 30_000), "1m")
            XCTAssertEqual(FormatSupport.formatDuration(milliseconds: 0), "0m")
        }
    }

    // MARK: - Unknown attribution

    func testUnknownsCountTowardTimeButNotUniqueArtists() {
        let store = fixtureStore()
        XCTAssertNil(store.loadError)

        let s = store.snapshot
        XCTAssertEqual(s.windowUniqueArtistsCount, 14)
        XCTAssertEqual(s.uniqueArtistsCount, 14)
        XCTAssertEqual(s.totalRankedArtistCount, 15) // 14 artists + unknown bucket
        XCTAssertEqual(s.windowGenreCount, 11) // unknown genre excluded from genre count
        XCTAssertEqual(s.totalGenreCount, 12) // 11 known genres + unknown genre

        let unknownArtist = s.rankedArtists.first { $0.isUnknown }
        XCTAssertEqual(unknownArtist?.name, "Unknown artist")
        XCTAssertEqual(unknownArtist?.milliseconds, 1_800_000)
        XCTAssertEqual(unknownArtist?.minutes, 30)
        XCTAssertEqual(unknownArtist?.rank, 1)
        // Unknown artist time is part of the window total.
        XCTAssertTrue(s.totalMilliseconds > (s.rankedArtists.first?.milliseconds ?? 0))
        XCTAssertEqual(s.rankedArtists.first?.name, "Unknown artist")
        XCTAssertEqual(s.rankedArtists.first?.milliseconds, 1_800_000)
        XCTAssertEqual(s.rankedArtists[1].name, "Artist 03")
        XCTAssertEqual(s.rankedArtists[1].milliseconds, 1_200_000)

        // Unknown genre is retained explicitly with its time even when >8 genres.
        let unknownGenre = s.genreBreakdown.first { $0.isUnknown }
        XCTAssertEqual(unknownGenre?.name, "Unknown genre")
        XCTAssertEqual(unknownGenre?.milliseconds, 1_200_000)
        XCTAssertEqual(unknownGenre?.minutes, 20)
        XCTAssertFalse(s.genreBreakdown.contains { $0.isOther && $0.isUnknown })

        // Filter by unknown artist in 7d: time counts, unique artist count is zero.
        store.setRange(.days7)
        let s7 = store.snapshot
        XCTAssertEqual(s7.rankedArtists.first?.name, "Unknown artist")
        XCTAssertEqual(s7.rankedArtists.first?.rank, 1)
        XCTAssertEqual(s7.windowUniqueArtistsCount, 13)
        guard let unknownArtistIndex = s7.rankedArtists.first?.index else {
            return XCTFail("Missing unknown artist bucket")
        }
        store.toggleArtist(index: unknownArtistIndex)
        let filtered = store.snapshot
        XCTAssertTrue(filtered.selectedArtistIsUnknown)
        XCTAssertEqual(filtered.selectedArtist, "Unknown artist")
        XCTAssertEqual(filtered.totalMilliseconds, 1_800_000)
        XCTAssertEqual(filtered.totalMinutes, 30)
        XCTAssertEqual(filtered.uniqueArtistsCount, 0)
        XCTAssertEqual(filtered.windowUniqueArtistsCount, 13)
        XCTAssertEqual(filtered.selectedArtistShareOfWindow, 1_800_000.0 / 5_390_000.0, accuracy: 1e-12)
    }

    // MARK: - Large-collection limits, Other donut bucket, honest counts

    func testLargeCollectionLimitsArtistsAndGenresHonestly() {
        let store = fixtureStore()
        let s = store.snapshot

        XCTAssertEqual(s.visibleArtists.count, 10)
        XCTAssertEqual(s.maxVisibleArtists, 10)
        XCTAssertEqual(s.totalRankedArtistCount, 15)
        XCTAssertEqual(s.visibleArtists.map(\.rank), Array(1...10))
        XCTAssertFalse(s.pinnedSelectedArtist)
        XCTAssertEqual(s.visibleArtists[0].name, "Unknown artist")
        XCTAssertEqual(s.visibleArtists[1].name, "Artist 03")
        XCTAssertFalse(s.visibleArtists.contains { $0.name == "Artist 12" }) // rank 11 hidden

        XCTAssertEqual(s.genreBreakdown.count, 8)
        XCTAssertEqual(s.totalGenreCount, 12)
        XCTAssertEqual(s.otherGenreMemberCount, 5)
        XCTAssertEqual(s.genreBreakdown.last?.name, "Other")
        XCTAssertEqual(s.genreBreakdown.last?.isOther, true)
        XCTAssertEqual(s.genreBreakdown.last?.memberCount, 5)
        XCTAssertEqual(s.genreBreakdown.last?.milliseconds, 760_000)
        XCTAssertEqual(s.genreBreakdown.last?.minutes, 13)
        XCTAssertEqual(s.genreBreakdown.filter { !$0.isOther }.count, 7)

        // Other + visible genres exactly partition the filtered total time and shares.
        XCTAssertEqual(s.genreBreakdown.reduce(Int64(0)) { $0 + $1.milliseconds }, s.totalMilliseconds)
        XCTAssertEqual(s.genreBreakdown.reduce(0.0) { $0 + $1.share }, 1.0, accuracy: 1e-9)

        // Selecting an artist beyond the top-10 cap pins it in the visible list.
        guard let artist12Index = store.artistNames.firstIndex(of: "Artist 12") else {
            return XCTFail("Missing fixture artist")
        }
        store.toggleArtist(index: artist12Index)
        let pinned = store.snapshot
        XCTAssertTrue(pinned.pinnedSelectedArtist)
        XCTAssertEqual(pinned.visibleArtists.count, 11)
        XCTAssertEqual(pinned.visibleArtists.last?.name, "Artist 12")
        XCTAssertEqual(pinned.visibleArtists.last?.rank, 11)
    }

    // MARK: - Filters, range switching, reset

    func testFiltersRangeSwitchAndReset() {
        let store = fixtureStore()
        XCTAssertTrue(store.isDefaultState)

        store.toggleArtist(named: "Artist 03")
        var s = store.snapshot
        XCTAssertEqual(s.selectedArtist, "Artist 03")
        XCTAssertEqual(s.selectedArtistIndex, store.artistNames.firstIndex(of: "Artist 03"))
        XCTAssertEqual(s.totalMilliseconds, 1_200_000)
        XCTAssertEqual(s.uniqueArtistsCount, 1)
        XCTAssertEqual(s.windowUniqueArtistsCount, 14)
        XCTAssertEqual(s.selectedArtistRank, 2)
        XCTAssertEqual(s.selectedArtistShareOfWindow, 1_200_000.0 / 5_750_000.0, accuracy: 1e-12)
        XCTAssertEqual(s.genreBreakdown.count, 1)
        XCTAssertEqual(s.genreBreakdown.first?.name, "Unknown genre")
        XCTAssertEqual(s.genreBreakdown.first?.milliseconds, 1_200_000)
        XCTAssertFalse(store.isDefaultState)

        // Clicking the same artist again clears the filter.
        store.toggleArtist(named: "Artist 03")
        s = store.snapshot
        XCTAssertNil(s.selectedArtist)
        XCTAssertEqual(s.totalMilliseconds, 5_750_000)
        XCTAssertTrue(store.isDefaultState)

        // Artist only present outside 7d loses selection when switching to 7d.
        store.toggleArtist(named: "Artist 05")
        XCTAssertNotNil(store.selectedArtistIndex)
        store.setRange(.days7)
        s = store.snapshot
        XCTAssertNil(store.selectedArtistIndex)
        XCTAssertNil(s.selectedArtist)
        XCTAssertEqual(s.totalMilliseconds, 5_390_000)
        XCTAssertEqual(s.dailySeries.count, 7)
        XCTAssertEqual(s.dailySeries.first?.isoDay, "2024-03-09")
        XCTAssertEqual(s.dailySeries.last?.isoDay, "2024-03-15")

        // Artist present in both windows keeps selection across range switch.
        store.toggleArtist(named: "Artist 04")
        store.setRange(.days90)
        XCTAssertEqual(store.selectedArtistIndex, store.artistNames.firstIndex(of: "Artist 04"))
        XCTAssertEqual(store.snapshot.totalMilliseconds, 120_000)
        XCTAssertEqual(store.snapshot.dailySeries.count, 90)

        store.reset()
        s = store.snapshot
        XCTAssertEqual(s.range, .days30)
        XCTAssertNil(s.selectedArtist)
        XCTAssertEqual(s.totalMilliseconds, 5_750_000)
        XCTAssertTrue(store.isDefaultState)
        XCTAssertFalse(store.reset())
    }

    // MARK: - Civil dates & shortcuts

    func testCivilDateParsingValidationAndArithmetic() {
        XCTAssertEqual(CivilDate.parseISO("2024-02-29")?.isoString, "2024-02-29")
        XCTAssertNil(CivilDate.parseISO("2023-02-29"))
        XCTAssertNil(CivilDate.parseISO("2024-02-30"))
        XCTAssertNil(CivilDate.parseISO("2024-13-01"))
        XCTAssertNil(CivilDate.parseISO("2024-3-15"))
        XCTAssertNil(CivilDate.parseISO("not-a-date"))
        let end = CivilDate.parseISO("2024-03-15")!
        XCTAssertEqual(CivilDate.fromDayNumber(end.dayNumber), end)
        XCTAssertEqual(CivilDate.fromDayNumber(end.dayNumber - 29).isoString, "2024-02-15")
        XCTAssertEqual(CivilDate.fromDayNumber(end.dayNumber - 6).isoString, "2024-03-09")
        XCTAssertEqual(CivilDate.fromDayNumber(end.dayNumber - 89).isoString, "2023-12-17")
        XCTAssertEqual(CivilDate.parseISO("2024-03-15")?.tooltipLabel, "Fri, Mar 15, 2024")
    }

    func testDirectWindowShortcutResolvers() {
        XCTAssertEqual(DashboardShortcuts.resolve(keyEquivalent: "1", modifiers: [.command]), .range(.days7))
        XCTAssertEqual(DashboardShortcuts.resolve(keyEquivalent: "2", modifiers: [.command]), .range(.days30))
        XCTAssertEqual(DashboardShortcuts.resolve(keyEquivalent: "3", modifiers: [.command]), .range(.days90))
        XCTAssertEqual(DashboardShortcuts.resolve(keyEquivalent: "0", modifiers: [.command]), .reset)
        XCTAssertNil(DashboardShortcuts.resolve(keyEquivalent: "1", modifiers: []))
        XCTAssertNil(DashboardShortcuts.resolve(keyEquivalent: "1", modifiers: [.command, .shift]))
        XCTAssertNil(DashboardShortcuts.resolve(keyEquivalent: "1", modifiers: [.option]))
        XCTAssertNil(DashboardShortcuts.resolve(keyEquivalent: "4", modifiers: [.command]))
    }

    // MARK: - Loader failure modes & missing-data instructions

    func testLoaderErrorsAreUsefulAndDoNotLeakRowNames() throws {
        let missingStore = DashboardStore.load(path: "/private/tmp/listening-history-missing-dashboard.json")
        let missingMessage = try XCTUnwrap(missingStore.loadError)
        XCTAssertTrue(missingMessage.contains("Missing dashboard snapshot"))
        XCTAssertTrue(missingMessage.contains("bundles no listening data"))
        XCTAssertTrue(missingMessage.contains("Generate the shared handoff"))
        XCTAssertTrue(missingMessage.contains("dashboard.json"))

        let noPathMessage = try XCTUnwrap(DashboardStore.load(path: "").loadError)
        XCTAssertTrue(noPathMessage.contains("No dashboard snapshot path"))

        let relativeMessage = try XCTUnwrap(DashboardStore.load(path: "relative/dashboard.json").loadError)
        XCTAssertTrue(relativeMessage.contains("must be absolute"))

        let base = { (schema: String, end: String, rows: String) in
            "{\"schemaVersion\": \(schema), \"endDate\": \"\(end)\", \"rows\": [\(rows)]}"
        }

        try withTemporaryJSON(base("2", "2024-03-15", "")) { path in
            let msg = DashboardStore.load(path: path).loadError ?? ""
            XCTAssertTrue(msg.contains("schemaVersion 2"))
            XCTAssertTrue(msg.contains("schemaVersion 1 only"))
        }

        try withTemporaryJSON(base("1", "2024-02-30", "")) { path in
            let msg = DashboardStore.load(path: path).loadError ?? ""
            XCTAssertTrue(msg.contains("invalid endDate"))
        }

        let secretRow = "{\"date\": \"2024-02-30\", \"artist\": \"Secret Name Should Not Leak\", \"genre\": \"G\", \"milliseconds\": 1000}"
        try withTemporaryJSON(base("1", "2024-03-15", secretRow)) { path in
            let msg = DashboardStore.load(path: path).loadError ?? ""
            XCTAssertTrue(msg.contains("invalid row 1"))
            XCTAssertTrue(msg.contains("date"))
            XCTAssertFalse(msg.contains("Secret Name"))
        }

        let zeroRow = "{\"date\": \"2024-03-15\", \"artist\": \"A\", \"genre\": \"G\", \"milliseconds\": 0}"
        try withTemporaryJSON(base("1", "2024-03-15", zeroRow)) { path in
            let msg = DashboardStore.load(path: path).loadError ?? ""
            XCTAssertTrue(msg.contains("invalid row 1"))
            XCTAssertTrue(msg.contains("milliseconds must be a positive integer"))
        }

        let negativeRow = "{\"date\": \"2024-03-15\", \"artist\": \"A\", \"genre\": \"G\", \"milliseconds\": -5}"
        try withTemporaryJSON(base("1", "2024-03-15", negativeRow)) { path in
            let msg = DashboardStore.load(path: path).loadError ?? ""
            XCTAssertTrue(msg.contains("milliseconds must be a positive integer"))
        }

        try withTemporaryJSON("{not json") { path in
            let msg = DashboardStore.load(path: path).loadError ?? ""
            XCTAssertTrue(msg.contains("not valid schemaVersion 1 JSON"))
        }

        // Missing schemaVersion must also be rejected.
        try withTemporaryJSON("{\"endDate\": \"2024-03-15\", \"rows\": []}") { path in
            let msg = DashboardStore.load(path: path).loadError ?? ""
            XCTAssertTrue(msg.contains("not valid schemaVersion 1 JSON"))
        }
    }

    func testEmptyRowsAreValidAndZeroSafe() throws {
        let json = "{\"schemaVersion\": 1, \"endDate\": \"2024-03-15\", \"rows\": []}"
        try withTemporaryJSON(json) { path in
            let store = DashboardStore.load(path: path)
            XCTAssertNil(store.loadError)
            let s = store.snapshot
            XCTAssertEqual(s.totalMilliseconds, 0)
            XCTAssertEqual(s.totalMinutes, 0)
            XCTAssertEqual(s.windowUniqueArtistsCount, 0)
            XCTAssertEqual(s.visibleArtists.count, 0)
            XCTAssertEqual(s.genreBreakdown.count, 0)
            XCTAssertEqual(s.peakDay?.milliseconds, 0)
            XCTAssertEqual(s.dailySeries.count, 30)
            XCTAssertEqual(s.selectedArtistShareOfWindow, 0)
        }
    }
}
