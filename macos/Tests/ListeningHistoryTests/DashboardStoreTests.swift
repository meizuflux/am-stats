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
        XCTAssertEqual(store.computeTotalMilliseconds(for: .allTime), 7_409_000)
        XCTAssertEqual(store.computeTotalMinutes(for: .allTime), 123)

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
    }

    func testThirtyAndNinetyDayRangesKeepEveryDailyBucket() {
        let store = fixtureStore()
        for (range, expectedCount) in [(TimeRange.days30, 30), (TimeRange.days90, 90)] {
            store.setRange(range)
            let s = store.snapshot
            XCTAssertEqual(s.chartGranularity, .day)
            XCTAssertEqual(s.dailySeries.count, expectedCount)
            XCTAssertEqual(s.chartBuckets.count, expectedCount)
            XCTAssertEqual(s.chartBuckets.map(\.key), s.dailySeries.map(\.isoDay))
            XCTAssertEqual(s.chartBuckets.first?.key, CivilDate.fromDayNumber(store.endDayNumber - (expectedCount - 1)).isoString)
            XCTAssertEqual(s.chartBuckets.last?.key, "2024-03-15")
            XCTAssertEqual(s.chartBuckets.last?.isoStart, "2024-03-15")
            XCTAssertEqual(s.chartBuckets.map(\.milliseconds).reduce(Int64(0), +), s.totalMilliseconds)
            // Every bucket is a distinct day with contiguous dates (no monthly aggregation).
            XCTAssertEqual(Set(s.chartBuckets.map(\.key)).count, expectedCount)
        }

        // Filtering by an artist keeps the full daily axis, including empty days.
        store.reset()
        XCTAssertTrue(store.toggleArtist(named: "Artist 04"))
        XCTAssertTrue(store.setRange(.days90))
        let filtered90 = store.snapshot
        XCTAssertEqual(filtered90.selectedArtist, "Artist 04")
        XCTAssertEqual(filtered90.chartGranularity, .day)
        XCTAssertEqual(filtered90.chartBuckets.count, 90)
        XCTAssertEqual(filtered90.dailySeries.count, 90)
        XCTAssertEqual(filtered90.chartBuckets.map(\.milliseconds).reduce(Int64(0), +), filtered90.totalMilliseconds)

        // Custom N-day windows up to 120 days also stay daily with every day present.
        store.reset()
        XCTAssertTrue(store.setCustomRange(days: 90))
        let custom90 = store.snapshot
        XCTAssertEqual(custom90.range, .custom)
        XCTAssertEqual(custom90.dayCount, 90)
        XCTAssertEqual(custom90.chartGranularity, .day)
        XCTAssertEqual(custom90.chartBuckets.count, 90)
        XCTAssertEqual(custom90.chartBuckets.map(\.key), custom90.dailySeries.map(\.isoDay))
        XCTAssertEqual(custom90.chartBuckets.first?.key, "2023-12-17")
        XCTAssertEqual(custom90.chartBuckets.last?.key, "2024-03-15")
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
        XCTAssertEqual(s.totalRankedArtistCount, 14) // unassigned bucket is not ranked as a person
        XCTAssertEqual(s.rankedArtists.count, 14)
        XCTAssertFalse(s.rankedArtists.contains { $0.isUnknown })
        XCTAssertEqual(s.windowGenreCount, 11) // unknown genre excluded from genre count
        XCTAssertEqual(s.totalGenreCount, 12) // 11 known genres + unknown genre

        let unassigned = s.unassignedArtist
        XCTAssertEqual(unassigned?.milliseconds, 1_800_000)
        XCTAssertEqual(unassigned?.minutes, 30)
        XCTAssertEqual(unassigned?.share ?? 0, 1_800_000.0 / 5_750_000.0, accuracy: 1e-12)
        XCTAssertEqual(unassigned?.activeDays, 1)
        // Unassigned time stays in the window total but is excluded from ranked artists.
        XCTAssertEqual(s.totalMilliseconds, 5_750_000)
        XCTAssertEqual(s.rankedArtists.reduce(Int64(0)) { $0 + $1.milliseconds }, 3_950_000)
        XCTAssertEqual(s.rankedArtists.first?.name, "Artist 03")
        XCTAssertEqual(s.rankedArtists.first?.milliseconds, 1_200_000)
        XCTAssertEqual(s.rankedArtists.first?.rank, 1)
        XCTAssertEqual(s.rankedArtists[1].name, "Artist 06")
        XCTAssertEqual(s.rankedArtists[1].milliseconds, 480_000)

        // Unknown genre is retained explicitly with its time even when >8 genres.
        let unknownGenre = s.genreBreakdown.first { $0.isUnknown }
        XCTAssertEqual(unknownGenre?.name, "Unknown genre")
        XCTAssertEqual(unknownGenre?.milliseconds, 1_200_000)
        XCTAssertEqual(unknownGenre?.minutes, 20)
        XCTAssertFalse(s.genreBreakdown.contains { $0.isOther && $0.isUnknown })

        // Filter by unassigned bucket in 7d: time counts, unique artist count is zero.
        store.setRange(.days7)
        let s7 = store.snapshot
        XCTAssertEqual(s7.rankedArtists.first?.name, "Artist 03")
        XCTAssertEqual(s7.rankedArtists.first?.rank, 1)
        XCTAssertEqual(s7.windowUniqueArtistsCount, 13)
        XCTAssertEqual(s7.unassignedArtist?.milliseconds, 1_800_000)
        guard let unassignedIndex = s7.unassignedArtist?.index else {
            return XCTFail("Missing unassigned artist bucket")
        }
        store.toggleArtist(index: unassignedIndex)
        let filtered = store.snapshot
        XCTAssertTrue(filtered.selectedArtistIsUnknown)
        XCTAssertEqual(filtered.selectedArtist, "Unassigned artist")
        XCTAssertNil(filtered.selectedArtistRank)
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
        XCTAssertEqual(s.totalRankedArtistCount, 14)
        XCTAssertEqual(s.visibleArtists.map(\.rank), Array(1...10))
        XCTAssertFalse(s.pinnedSelectedArtist)
        XCTAssertEqual(s.visibleArtists[0].name, "Artist 03")
        XCTAssertEqual(s.visibleArtists[1].name, "Artist 06")
        XCTAssertEqual(s.visibleArtists[9].name, "Artist 12")
        XCTAssertFalse(s.visibleArtists.contains { $0.name == "Artist 02" }) // rank 11 hidden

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
        guard let artist02Index = store.artistNames.firstIndex(of: "Artist 02") else {
            return XCTFail("Missing fixture artist")
        }
        store.toggleArtist(index: artist02Index)
        let pinned = store.snapshot
        XCTAssertTrue(pinned.pinnedSelectedArtist)
        XCTAssertEqual(pinned.visibleArtists.count, 11)
        XCTAssertEqual(pinned.visibleArtists.last?.name, "Artist 02")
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
        XCTAssertEqual(s.selectedArtistRank, 1)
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
        XCTAssertEqual(DashboardShortcuts.resolve(keyEquivalent: "4", modifiers: [.command]), .range(.allTime))
        XCTAssertEqual(DashboardShortcuts.resolve(keyEquivalent: "0", modifiers: [.command]), .reset)
        XCTAssertNil(DashboardShortcuts.resolve(keyEquivalent: "1", modifiers: []))
        XCTAssertNil(DashboardShortcuts.resolve(keyEquivalent: "1", modifiers: [.command, .shift]))
        XCTAssertNil(DashboardShortcuts.resolve(keyEquivalent: "1", modifiers: [.option]))
        XCTAssertNil(DashboardShortcuts.resolve(keyEquivalent: "4", modifiers: [.command, .shift]))
        XCTAssertEqual(TimeRange.allCases.map(\.label), ["7 Days", "30 Days", "90 Days", "All Time"])
        XCTAssertEqual(TimeRange.allTime.shortLabel, "ALL")
        XCTAssertTrue(TimeRange.allTime.isAllTime)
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

            store.setRange(.allTime)
            let allTime = store.snapshot
            XCTAssertEqual(allTime.dayCount, 1)
            XCTAssertEqual(allTime.dateSpanLabel, "Mar 15, 2024")
            XCTAssertEqual(allTime.chartGranularity, .day)
            XCTAssertEqual(allTime.chartBuckets.count, 1)
            XCTAssertEqual(allTime.chartBuckets.first?.milliseconds, 0)
            XCTAssertNil(allTime.unassignedArtist)
        }
    }

    // MARK: - All Time bounds, adaptive chart buckets, unassigned bucket

    func testAllTimeUsesActualSnapshotBoundsAndPreservesDailyPeaks() {
        let store = fixtureStore()
        XCTAssertEqual(TimeRange.allCases.firstIndex(of: .allTime), 3)

        XCTAssertEqual(
            TimeRange.allTime.displaySpan(
                endDayNumber: store.endDayNumber,
                earliestDayNumber: store.allTimeStartDayNumber
            ),
            "Dec 16, 2023 – Mar 15, 2024"
        )
        XCTAssertEqual(
            TimeRange.allTime.dayCount(
                endDayNumber: store.endDayNumber,
                earliestDayNumber: store.allTimeStartDayNumber
            ),
            91
        )
        // The fixed relative ranges are unchanged by All Time bounds.
        XCTAssertEqual(TimeRange.days90.displaySpan(endDayNumber: store.endDayNumber), "Dec 17, 2023 – Mar 15, 2024")

        XCTAssertTrue(store.setRange(.allTime))
        let s = store.snapshot
        XCTAssertEqual(s.range, .allTime)
        XCTAssertEqual(s.dayCount, 91)
        XCTAssertEqual(s.dateSpanLabel, "Dec 16, 2023 – Mar 15, 2024")
        XCTAssertEqual(s.totalMilliseconds, 7_409_000)
        XCTAssertEqual(s.totalMinutes, 123)
        XCTAssertEqual(s.dailySeries.count, 91)
        XCTAssertEqual(s.dailySeries.first?.isoDay, "2023-12-16")
        XCTAssertEqual(s.dailySeries.last?.isoDay, "2024-03-15")
        XCTAssertEqual(s.activeDaysCount, 8)
        // Peak stays the best real day, even for long All Time spans.
        XCTAssertEqual(s.peakDay?.isoDay, "2024-03-15")
        XCTAssertEqual(s.peakDay?.milliseconds, 3_080_000)
        XCTAssertEqual(s.dailyAverageMilliseconds, 7_409_000.0 / 91.0, accuracy: 1e-6)

        // 91 days is still readable as daily bars, one bucket per actual day.
        XCTAssertEqual(s.chartGranularity, .day)
        XCTAssertEqual(s.chartBuckets.count, 91)
        XCTAssertEqual(s.chartBuckets.map(\.milliseconds).reduce(Int64(0), +), s.totalMilliseconds)
        XCTAssertEqual(s.chartBuckets.first?.tooltipLabel, "Sat, Dec 16, 2023")
        XCTAssertEqual(s.chartBuckets.last?.tooltipLabel, "Fri, Mar 15, 2024")
        XCTAssertEqual(s.chartBuckets.last?.milliseconds, 3_080_000)
        XCTAssertEqual(s.chartBuckets.last?.minutes, 51)
        // Top artist excludes the unassigned bucket, which is surfaced separately.
        XCTAssertEqual(s.chartBuckets.last?.topArtist, "Artist 03")
        XCTAssertEqual(s.chartBuckets.last?.artistCount, 3)
        XCTAssertEqual(s.chartBuckets.last?.hasUnknownArtist, true)
        XCTAssertEqual(s.chartAverageMinutes, (7_409_000.0 / 60_000.0) / 91.0, accuracy: 1e-12)

        // Unknown belongs to unassigned, not the ranked people.
        XCTAssertEqual(s.totalRankedArtistCount, 14)
        XCTAssertEqual(s.rankedArtists.first?.name, "Artist 03")
        XCTAssertEqual(s.rankedArtists.first?.milliseconds, 1_800_000)
        XCTAssertEqual(s.rankedArtists.first?.rank, 1)
        XCTAssertEqual(s.rankedArtists[1].name, "Artist 01")
        XCTAssertEqual(s.rankedArtists[1].milliseconds, 1_099_000)
        XCTAssertFalse(s.rankedArtists.contains { $0.isUnknown })
        XCTAssertEqual(s.unassignedArtist?.milliseconds, 1_800_000)
        XCTAssertEqual(s.unassignedArtist?.minutes, 30)
        XCTAssertEqual(s.unassignedArtist?.share ?? 0, 1_800_000.0 / 7_409_000.0, accuracy: 1e-12)

        // Filtering unassigned time across all history keeps totals honest.
        guard let unassignedIndex = s.unassignedArtist?.index else {
            return XCTFail("Missing unassigned bucket")
        }
        store.toggleArtist(index: unassignedIndex)
        let filtered = store.snapshot
        XCTAssertTrue(filtered.selectedArtistIsUnknown)
        XCTAssertEqual(filtered.selectedArtist, "Unassigned artist")
        XCTAssertNil(filtered.selectedArtistRank)
        XCTAssertEqual(filtered.totalMilliseconds, 1_800_000)
        XCTAssertEqual(filtered.uniqueArtistsCount, 0)
        XCTAssertEqual(filtered.dayCount, 91)
        XCTAssertEqual(filtered.activeDaysCount, 1)
        XCTAssertEqual(filtered.peakDay?.isoDay, "2024-03-15")
        XCTAssertEqual(filtered.peakDay?.milliseconds, 1_800_000)
        XCTAssertEqual(filtered.chartBuckets.map(\.milliseconds).reduce(Int64(0), +), 1_800_000)

        // Reset returns to the unchanged 30-day default.
        XCTAssertTrue(store.reset())
        XCTAssertEqual(store.snapshot.range, .days30)
        XCTAssertEqual(store.snapshot.totalMilliseconds, 5_750_000)
    }

    func testAllTimeAdaptiveMonthAndYearBucketsKeepTotalsAndHoverLabels() throws {
        let monthJSON = """
        {
          "schemaVersion": 1,
          "endDate": "2024-03-15",
          "rows": [
            {"date": "2023-01-10", "artist": "A", "genre": "G", "milliseconds": 60000},
            {"date": "2023-01-20", "artist": "B", "genre": "G", "milliseconds": 120000},
            {"date": "2023-02-05", "artist": null, "genre": "G", "milliseconds": 60000},
            {"date": "2024-03-15", "artist": "A", "genre": "G", "milliseconds": 180000}
          ]
        }
        """
        try withTemporaryJSON(monthJSON) { path in
            let store = DashboardStore.load(path: path)
            XCTAssertNil(store.loadError)
            store.setRange(.allTime)
            let s = store.snapshot
            let expectedDays = CivilDate.parseISO("2024-03-15")!.dayNumber
                - CivilDate.parseISO("2023-01-10")!.dayNumber + 1
            XCTAssertEqual(s.dayCount, expectedDays)
            XCTAssertGreaterThan(s.dayCount, 120)
            XCTAssertEqual(s.dailySeries.count, expectedDays)
            XCTAssertEqual(s.totalMilliseconds, 420_000)

            XCTAssertEqual(s.chartGranularity, .month)
            XCTAssertEqual(s.chartBuckets.count, 15) // Jan 2023 ... Mar 2024
            XCTAssertEqual(s.chartBuckets.first?.key, "2023-01")
            XCTAssertEqual(s.chartBuckets.last?.key, "2024-03")
            XCTAssertEqual(s.chartBuckets.map(\.milliseconds).reduce(Int64(0), +), s.totalMilliseconds)

            let jan = s.chartBuckets[0]
            XCTAssertEqual(jan.isoStart, "2023-01-10")
            XCTAssertEqual(jan.isoEnd, "2023-01-31")
            XCTAssertEqual(jan.tooltipLabel, "Jan 10 – Jan 31, 2023")
            XCTAssertEqual(jan.milliseconds, 180_000)
            XCTAssertEqual(jan.minutes, 3)
            XCTAssertEqual(jan.topArtist, "B")
            XCTAssertEqual(jan.artistCount, 2)
            XCTAssertEqual(jan.hasUnknownArtist, false)
            XCTAssertTrue(jan.shortLabel.contains("Jan"))

            let feb = s.chartBuckets[1]
            XCTAssertEqual(feb.tooltipLabel, "Feb 1 – Feb 28, 2023")
            XCTAssertEqual(feb.milliseconds, 60_000)
            XCTAssertEqual(feb.minutes, 1)
            XCTAssertEqual(feb.topArtist, "Unassigned artist")
            XCTAssertEqual(feb.artistCount, 0)
            XCTAssertEqual(feb.hasUnknownArtist, true)
            XCTAssertEqual(s.chartBuckets[2].milliseconds, 0) // sparse empty month still shown

            let mar = s.chartBuckets.last!
            XCTAssertEqual(mar.isoStart, "2024-03-01")
            XCTAssertEqual(mar.isoEnd, "2024-03-15")
            XCTAssertEqual(mar.tooltipLabel, "Mar 1 – Mar 15, 2024")
            XCTAssertEqual(mar.milliseconds, 180_000)
            XCTAssertEqual(mar.topArtist, "A")
            XCTAssertEqual(mar.artistCount, 1)
            XCTAssertEqual(s.peakDay?.isoDay, "2024-03-15")
            XCTAssertEqual(s.activeDaysCount, 4)
            XCTAssertEqual(s.chartAverageMinutes, 7.0 / 15.0, accuracy: 1e-12)

            // ADAPTIVE buckets above 120 days remain for long custom windows.
            store.setCustomRange(days: 121)
            let custom121 = store.snapshot
            XCTAssertEqual(custom121.range, .custom)
            XCTAssertEqual(custom121.dayCount, 121)
            XCTAssertEqual(custom121.chartGranularity, .month)
            XCTAssertEqual(custom121.chartBuckets.count, 5) // Nov 2023 ... Mar 2024
            XCTAssertEqual(custom121.chartBuckets.first?.key, "2023-11")
            XCTAssertEqual(custom121.chartBuckets.last?.key, "2024-03")
            XCTAssertEqual(custom121.chartBuckets.map(\.milliseconds).reduce(Int64(0), +), custom121.totalMilliseconds)
        }

        let yearJSON = """
        {
          "schemaVersion": 1,
          "endDate": "2024-03-15",
          "rows": [
            {"date": "2018-06-01", "artist": "A", "genre": "G", "milliseconds": 60000},
            {"date": "2020-01-01", "artist": "A", "genre": "G", "milliseconds": 120000},
            {"date": "2023-05-05", "artist": "B", "genre": "G", "milliseconds": 180000},
            {"date": "2024-03-15", "artist": null, "genre": "G", "milliseconds": 60000}
          ]
        }
        """
        try withTemporaryJSON(yearJSON) { path in
            let store = DashboardStore.load(path: path)
            XCTAssertNil(store.loadError)
            store.setRange(.allTime)
            let s = store.snapshot
            XCTAssertEqual(s.chartGranularity, .year)
            XCTAssertEqual(s.chartBuckets.map(\.key), ["2018", "2019", "2020", "2021", "2022", "2023", "2024"])
            XCTAssertEqual(s.chartBuckets.map(\.shortLabel), ["2018", "2019", "2020", "2021", "2022", "2023", "2024"])
            XCTAssertEqual(s.chartBuckets.map(\.milliseconds).reduce(Int64(0), +), s.totalMilliseconds)
            XCTAssertEqual(s.totalMilliseconds, 420_000)

            let first = s.chartBuckets[0]
            XCTAssertEqual(first.isoStart, "2018-06-01")
            XCTAssertEqual(first.isoEnd, "2018-12-31")
            XCTAssertEqual(first.tooltipLabel, "Jun 1 – Dec 31, 2018")
            XCTAssertEqual(first.milliseconds, 60_000)

            let emptyYear = s.chartBuckets[1]
            XCTAssertEqual(emptyYear.tooltipLabel, "Jan 1 – Dec 31, 2019")
            XCTAssertEqual(emptyYear.milliseconds, 0)
            XCTAssertEqual(emptyYear.minutes, 0)
            XCTAssertNil(emptyYear.topArtist)
            XCTAssertEqual(emptyYear.artistCount, 0)

            let last = s.chartBuckets.last!
            XCTAssertEqual(last.isoStart, "2024-01-01")
            XCTAssertEqual(last.isoEnd, "2024-03-15")
            XCTAssertEqual(last.tooltipLabel, "Jan 1 – Mar 15, 2024")
            XCTAssertEqual(last.topArtist, "Unassigned artist")
            XCTAssertEqual(last.hasUnknownArtist, true)
            XCTAssertEqual(last.artistCount, 0)
            XCTAssertEqual(s.peakDay?.isoDay, "2023-05-05")
            XCTAssertEqual(s.chartAverageMinutes, 1.0, accuracy: 1e-12)
        }
    }

    @MainActor
    func testChartBucketHitTestingMapsHoverToBuckets() {
        // 7 buckets across x = 100...380 (40 px per bucket).
        XCTAssertEqual(MetalBarChartView.bucketIndex(atX: 100, minX: 100, width: 280, count: 7), 0)
        XCTAssertEqual(MetalBarChartView.bucketIndex(atX: 139.9, minX: 100, width: 280, count: 7), 0)
        XCTAssertEqual(MetalBarChartView.bucketIndex(atX: 140, minX: 100, width: 280, count: 7), 1)
        XCTAssertEqual(MetalBarChartView.bucketIndex(atX: 300, minX: 100, width: 280, count: 7), 5)
        XCTAssertEqual(MetalBarChartView.bucketIndex(atX: 380, minX: 100, width: 280, count: 7), 6)
        XCTAssertNil(MetalBarChartView.bucketIndex(atX: 99.9, minX: 100, width: 280, count: 7))
        XCTAssertNil(MetalBarChartView.bucketIndex(atX: 380.1, minX: 100, width: 280, count: 7))
        XCTAssertNil(MetalBarChartView.bucketIndex(atX: 120, minX: 100, width: 280, count: 0))
        XCTAssertNil(MetalBarChartView.bucketIndex(atX: 120, minX: 100, width: 0, count: 7))
    }

    func testLoaderPreservesErrorPrecedenceWhenRowsAreMalformed() throws {
        // Unsupported schema must win over malformed rows, as the header used to decode first.
        try withTemporaryJSON("""
        {"schemaVersion": 2, "endDate": "2024-03-15", "rows": "not-an-array"}
        """) { path in
            XCTAssertThrowsError(try ListeningDataLoader.load(atPath: path)) { error in
                guard case let ListeningDataLoader.LoadError.unsupportedSchema(_, found) = error else {
                    return XCTFail("Expected unsupportedSchema, got \(error)")
                }
                XCTAssertEqual(found, 2)
            }
            let msg = DashboardStore.load(path: path).loadError ?? ""
            XCTAssertTrue(msg.contains("schemaVersion 2"))
        }

        // Invalid endDate must win over malformed rows too.
        try withTemporaryJSON("""
        {"schemaVersion": 1, "endDate": "2024-02-30", "rows": [{"date": 1}]}
        """) { path in
            XCTAssertThrowsError(try ListeningDataLoader.load(atPath: path)) { error in
                guard case let ListeningDataLoader.LoadError.invalidEndDate(_, raw) = error else {
                    return XCTFail("Expected invalidEndDate, got \(error)")
                }
                XCTAssertEqual(raw, "2024-02-30")
            }
        }

        // A valid header followed by malformed rows is still invalidJSON.
        try withTemporaryJSON("""
        {"schemaVersion": 1, "endDate": "2024-03-15", "rows": [{"date": 1}]}
        """) { path in
            XCTAssertThrowsError(try ListeningDataLoader.load(atPath: path)) { error in
                guard case ListeningDataLoader.LoadError.invalidJSON = error else {
                    return XCTFail("Expected invalidJSON, got \(error)")
                }
            }
        }

        // Valid header and rows still produce the same document as direct decoding.
        let json = """
        {"schemaVersion": 1, "endDate": "2024-03-15", "rows": [
          {"date": "2024-03-15", "artist": "A", "genre": "G", "milliseconds": 120000},
          {"date": "2024-03-14", "artist": null, "genre": null, "milliseconds": 60000}
        ]}
        """
        try withTemporaryJSON(json) { path in
            let loaded = try ListeningDataLoader.load(atPath: path)
            let direct = try JSONDecoder().decode(DashboardDocument.self, from: Data(json.utf8))
            XCTAssertEqual(loaded.document, direct)
            XCTAssertEqual(loaded.endDate.isoString, "2024-03-15")
            XCTAssertEqual(loaded.url.path, path)
        }
    }


    func testLoaderMissingHeaderFieldsStillReportInvalidJSON() throws {
        try withTemporaryJSON("{\"endDate\": \"2024-03-15\", \"rows\": []}") { path in
            XCTAssertThrowsError(try ListeningDataLoader.load(atPath: path)) { error in
                guard case ListeningDataLoader.LoadError.invalidJSON = error else {
                    return XCTFail("Expected invalidJSON, got \(error)")
                }
            }
        }
        try withTemporaryJSON("{\"schemaVersion\": 1, \"rows\": []}") { path in
            XCTAssertThrowsError(try ListeningDataLoader.load(atPath: path)) { error in
                guard case ListeningDataLoader.LoadError.invalidJSON = error else {
                    return XCTFail("Expected invalidJSON, got \(error)")
                }
            }
        }
        try withTemporaryJSON("[]") { path in
            XCTAssertThrowsError(try ListeningDataLoader.load(atPath: path)) { error in
                guard case ListeningDataLoader.LoadError.invalidJSON = error else {
                    return XCTFail("Expected invalidJSON, got \(error)")
                }
            }
        }
    }
}
