import AppKit
import DuckDB
import Metal
import XCTest
@testable import ListeningHistory

final class CalendarJournalTests: XCTestCase {
    func testInspectorResolvesDuplicateCanonicalArtistNames() {
        let lookup = CalendarDayInspectorView.ArtistLookup(["A Band", "a band", "A Band"])
        XCTAssertEqual(lookup["A Band"], 0)
        XCTAssertEqual(lookup["a band"], 1)
        XCTAssertEqual(lookup[" A  BAND "], 0)
        XCTAssertNil(lookup["Another Band"])
    }


    func testIntensityScaleHandlesEmptySingleAndSkewedDistributions() {
        let empty = CalendarIntensityScale.build(from: [:])
        XCTAssertEqual(empty.metrics(for: 0).logPercentile, 0)
        XCTAssertEqual(empty.metrics(for: 1_000).rawIntensity, 0)
        XCTAssertFalse(empty.metrics(for: 1_000).isPeakDay)

        let single = CalendarIntensityScale.build(from: [100: 3_600_000])
        let singleMetrics = single.metrics(for: 3_600_000)
        XCTAssertEqual(singleMetrics.rawIntensity, 1.0, accuracy: 0.001)
        XCTAssertEqual(singleMetrics.logPercentile, 1.0, accuracy: 0.001)
        XCTAssertTrue(singleMetrics.isPeakDay)

        var totals: [Int: Int64] = [:]
        for i in 0..<29 {
            totals[i] = Int64(300_000 + i * 80_000)
        }
        totals[29] = 36_000_000 // 10 hours
        let skewed = CalendarIntensityScale.build(from: totals)
        let light = skewed.metrics(for: 300_000)
        let medium = skewed.metrics(for: 1_820_000)
        let marathon = skewed.metrics(for: 36_000_000)

        XCTAssertGreaterThan(light.logPercentile, light.rawIntensity, "Log+percentile should lift quiet active days above near-zero linear intensity")
        XCTAssertGreaterThan(medium.logPercentile, light.logPercentile)
        XCTAssertGreaterThan(marathon.logPercentile, medium.logPercentile)
        XCTAssertFalse(light.isPeakDay)
        XCTAssertFalse(medium.isPeakDay)
        XCTAssertTrue(marathon.isPeakDay)
    }


    func testDatasetComputesLeapYearQuietStretchesAndQuietWeekRows() {
        let start = CivilDate(year: 2024, month: 1, day: 1).dayNumber
        let end = CivilDate(year: 2024, month: 12, day: 31).dayNumber
        var totals: [Int: Int64] = [:]
        for d in 1...5 {
            totals[CivilDate(year: 2024, month: 1, day: d).dayNumber] = 1_800_000
            totals[CivilDate(year: 2024, month: 2, day: d).dayNumber] = 2_400_000
        }
        // Short 6-day gap Feb 6–11 must NOT be flagged as a 14-day quiet stretch.
        totals[CivilDate(year: 2024, month: 2, day: 12).dayNumber] = 3_600_000

        // Absent days must NOT be conflated with confirmed zero listening days.
        let unverified = CalendarJournalDataset.build(
            years: [2024],
            dailyTotals: totals,
            validRange: start...end,
            quietStretchThresholdDays: 14
        )
        XCTAssertEqual(unverified.months.count, 12)
        XCTAssertEqual(unverified.months[1].days.count, 29, "2024 is a leap year")
        XCTAssertEqual(unverified.months[0].firstMondayWeekday, 0, "Jan 1, 2024 was a Monday")
        XCTAssertEqual(unverified.day(forISO: "2024-01-06")?.coverage, .unknown)
        XCTAssertEqual(unverified.day(forISO: "2024-01-06")?.isGapStretch, false)
        XCTAssertTrue(unverified.months[0].quietWeekRows.isEmpty)

        // Explicitly confirmed zero-listening runs DO trigger quiet stretches.
        var confirmedCoverage: [Int: CalendarDayCoverage] = [:]
        for day in start...end {
            if let ms = totals[day], ms > 0 {
                confirmedCoverage[day] = .observed
            } else {
                confirmedCoverage[day] = .confirmedZero
            }
        }
        let dataset = CalendarJournalDataset.build(
            years: [2024],
            dailyTotals: totals,
            validRange: start...end,
            quietStretchThresholdDays: 14,
            coverageByDay: confirmedCoverage
        )

        let jan6 = dataset.day(forISO: "2024-01-06")
        let jan20 = dataset.day(forISO: "2024-01-20")
        let feb6 = dataset.day(forISO: "2024-02-06")
        XCTAssertEqual(jan6?.coverage, .confirmedZero)
        XCTAssertEqual(jan6?.isGapStretch, true)
        XCTAssertEqual(jan20?.isGapStretch, true)
        XCTAssertEqual(feb6?.isGapStretch, false, "Short gaps under threshold must not trigger gap hatch")
        XCTAssertFalse(dataset.months[0].quietWeekRows.isEmpty, "Full silent weeks in January should emit spanning gap bands")
        XCTAssertEqual(dataset.months[0].totalMilliseconds, 9_000_000)
        XCTAssertEqual(dataset.months[0].activeDays, 5)
    }


    func testJournalLayoutVirtualizationAndStickyHeaderPush() {
        let start = CivilDate(year: 2024, month: 1, day: 1).dayNumber
        let end = CivilDate(year: 2024, month: 12, day: 31).dayNumber
        let dataset = CalendarJournalDataset.build(
            years: [2024],
            dailyTotals: [start: 3_600_000, end: 7_200_000],
            validRange: start...end
        )

        // Journal virtualization: only visible months + overscan are returned.
        let journal = CalendarJournalLayout.build(dataset: dataset, width: 820)
        XCTAssertEqual(journal.columns, 1)
        let topVisible = journal.visibleMonthIndices(scrollY: 0, viewportHeight: 420, overscan: 40)
        XCTAssertLessThan(topVisible.count, 12)
        XCTAssertEqual(topVisible.lowerBound, 0)

        // Sticky header stays hidden at top, pins once month 0 scrolls past top edge, and pushes upward at transition.
        XCTAssertNil(journal.stickyHeader(forScrollY: 0))
        let midJan = journal.monthLayouts[0].gridFrame.midY
        let stickyJan = journal.stickyHeader(forScrollY: midJan)
        XCTAssertEqual(stickyJan?.monthIndex, 0)
        XCTAssertEqual(stickyJan?.yOffset, 0)

        let transitionY = journal.monthLayouts[1].frame.minY - (journal.stickyHeaderHeight * 0.5)
        let pushing = journal.stickyHeader(forScrollY: transitionY)
        XCTAssertEqual(pushing?.monthIndex, 0)
        XCTAssertLessThan(pushing?.yOffset ?? 0, 0, "Approaching month header must smoothly push sticky header upward")

        // Hit-testing round-trips accurately for a day cell.
        let jan1Rect = journal.monthLayouts[0].dayRects[0]
        let hit = journal.hitTestDay(at: CGPoint(x: jan1Rect.midX, y: jan1Rect.midY), in: dataset)
        XCTAssertEqual(hit?.day.iso, "2024-01-01")
    }


    func testVisibleMonthRangesMatchReferenceVisibleMonthIndices() {
        // Real monotonic layout spanning two years (includes collapsed-empty months).
        let start = CivilDate(year: 2024, month: 1, day: 1).dayNumber
        let end = CivilDate(year: 2025, month: 12, day: 31).dayNumber
        let dataset = CalendarJournalDataset.build(
            years: [2024, 2025],
            dailyTotals: [start: 3_600_000, end: 7_200_000],
            validRange: start...end
        )
        let journal = CalendarJournalLayout.build(dataset: dataset, width: 820)

        // Synthetic layout whose frames are deliberately NOT monotonic in y
        // (and overlap): index-expansion derivations would diverge here, so
        // equality over this layout proves the single-scan ranges reproduce
        // the reference bounding-range semantics for arbitrary layouts.
        let syntheticFrames = [
            CGRect(x: 0, y: 500, width: 100, height: 120),
            CGRect(x: 0, y: 0, width: 100, height: 80),
            CGRect(x: 0, y: 900, width: 100, height: 100),
            CGRect(x: 0, y: 200, width: 100, height: 60),
            CGRect(x: 0, y: 200, width: 100, height: 300),
            CGRect(x: 0, y: 1500, width: 100, height: 50)
        ]
        let syntheticLayouts = syntheticFrames.enumerated().map { index, frame in
            CalendarMonthLayout(
                monthIndex: index,
                frame: frame,
                headerFrame: .zero,
                weekdayFrame: .zero,
                gridFrame: .zero,
                cellSize: .zero,
                cellGap: 0,
                cornerRadius: 0,
                dayRects: [],
                gapBandRects: [],
                isCollapsedEmpty: false
            )
        }
        let synthetic = CalendarJournalLayout(
            contentWidth: 100,
            contentHeight: 2000,
            columns: 1,
            rows: syntheticLayouts.count,
            monthLayouts: syntheticLayouts,
            stickyHeaderHeight: 40
        )

        let layouts: [CalendarJournalLayout] = [journal, synthetic, .empty]

        var scrollPositions: [CGFloat] = [-600, -141, -140, -100, -60, -1, 0, 1, 40, 60, 100, 140]
        for step in 0...220 {
            scrollPositions.append(CGFloat(step) * 53.7 - 300)
        }
        for layout in layouts {
            for monthLayout in layout.monthLayouts {
                // Exact frame edges and exact overscan-boundary alignments.
                let minY: CGFloat = monthLayout.frame.minY
                let maxY: CGFloat = monthLayout.frame.maxY
                scrollPositions.append(minY)
                scrollPositions.append(maxY)
                scrollPositions.append(minY - CGFloat(140))
                scrollPositions.append(minY - CGFloat(100))
                scrollPositions.append(minY - CGFloat(60))
                scrollPositions.append(maxY - CGFloat(140))
                scrollPositions.append(maxY - CGFloat(100))
                scrollPositions.append(maxY - CGFloat(60))
                scrollPositions.append(minY + CGFloat(1))
                scrollPositions.append(maxY - CGFloat(1))
            }
        }

        for layout in layouts {
            for viewportHeight in [CGFloat(0), 1, 40, 420, 1000] {
                for scrollY in scrollPositions {
                    let ranges = layout.visibleMonthRanges(scrollY: scrollY, viewportHeight: viewportHeight)
                    XCTAssertEqual(
                        ranges.overscan140,
                        layout.visibleMonthIndices(scrollY: scrollY, viewportHeight: viewportHeight, overscan: 140),
                        "overscan140 scrollY=\(scrollY) viewportHeight=\(viewportHeight)"
                    )
                    XCTAssertEqual(
                        ranges.overscan60,
                        layout.visibleMonthIndices(scrollY: scrollY, viewportHeight: viewportHeight, overscan: 60),
                        "overscan60 scrollY=\(scrollY) viewportHeight=\(viewportHeight)"
                    )
                    XCTAssertEqual(
                        ranges.overscan100,
                        layout.visibleMonthIndices(scrollY: scrollY, viewportHeight: viewportHeight, overscan: 100),
                        "overscan100 scrollY=\(scrollY) viewportHeight=\(viewportHeight)"
                    )
                }
                // Non-finite scroll positions take the same predicates in both implementations.
                for scrollY in [CGFloat.nan, .infinity, -.infinity] {
                    let ranges = layout.visibleMonthRanges(scrollY: scrollY, viewportHeight: viewportHeight)
                    XCTAssertEqual(ranges.overscan140, layout.visibleMonthIndices(scrollY: scrollY, viewportHeight: viewportHeight, overscan: 140))
                    XCTAssertEqual(ranges.overscan60, layout.visibleMonthIndices(scrollY: scrollY, viewportHeight: viewportHeight, overscan: 60))
                    XCTAssertEqual(ranges.overscan100, layout.visibleMonthIndices(scrollY: scrollY, viewportHeight: viewportHeight, overscan: 100))
                }
            }
        }
    }

    func testQuietWeekRowSetMatchesQuietWeekRowsMembership() {
        // Every month of built datasets: set membership must equal array
        // membership for every candidate grid row (in-range rows are 0...5,
        // plus out-of-range probes on both sides), for both a dataset with
        // confirmed quiet stretches and one without any.
        let start = CivilDate(year: 2024, month: 1, day: 1).dayNumber
        let end = CivilDate(year: 2024, month: 12, day: 31).dayNumber
        var totals: [Int: Int64] = [:]
        for d in 1...5 {
            totals[CivilDate(year: 2024, month: 1, day: d).dayNumber] = 1_800_000
        }
        var confirmedCoverage: [Int: CalendarDayCoverage] = [:]
        for day in start...end {
            confirmedCoverage[day] = (totals[day] ?? 0) > 0 ? .observed : .confirmedZero
        }
        let datasets = [
            CalendarJournalDataset.build(
                years: [2024],
                dailyTotals: totals,
                validRange: start...end,
                quietStretchThresholdDays: 14,
                coverageByDay: confirmedCoverage
            ),
            CalendarJournalDataset.build(
                years: [2024],
                dailyTotals: totals,
                validRange: start...end,
                quietStretchThresholdDays: 14
            )
        ]
        for dataset in datasets {
            for month in dataset.months {
                XCTAssertEqual(month.quietWeekRowSet, Set(month.quietWeekRows))
                for row in -1...7 {
                    XCTAssertEqual(
                        month.quietWeekRowSet.contains(row),
                        month.quietWeekRows.contains(row),
                        "month \(month.year)-\(month.month) row \(row)"
                    )
                }
            }
        }

        // Direct construction derives the set from the rows argument,
        // including duplicate/unsorted rows.
        let synthetic = CalendarJournalMonth(
            year: 2024,
            month: 2,
            title: "February 2024",
            shortTitle: "Feb",
            startDayNumber: 0,
            endDayNumber: 28,
            firstMondayWeekday: 3,
            totalMilliseconds: 0,
            activeDays: 0,
            gapDayCount: 0,
            peakDayISO: nil,
            peakMilliseconds: 0,
            days: [],
            quietWeekRows: [3, 1, 3, 0]
        )
        XCTAssertEqual(synthetic.quietWeekRowSet, [0, 1, 3])
        for row in -1...7 {
            XCTAssertEqual(synthetic.quietWeekRowSet.contains(row), synthetic.quietWeekRows.contains(row))
        }
    }

    func testVelocityTrackerClampsAndDecaysToExactZero() {
        var tracker = CalendarVelocityTracker()
        XCTAssertFalse(tracker.isActive)
        XCTAssertEqual(tracker.velocity, 0)

        tracker.ingestScroll(deltaY: 400, timestamp: 1.0)
        XCTAssertTrue(tracker.isActive)
        XCTAssertGreaterThan(tracker.velocity, 0)
        XCTAssertLessThanOrEqual(tracker.velocity, 1.0)

        var steps = 0
        while tracker.decay(dt: 1.0 / 60.0) && steps < 200 {
            steps += 1
        }
        XCTAssertLessThan(steps, 120, "Velocity streak must settle cleanly in under 2s")
        XCTAssertFalse(tracker.isActive)
        XCTAssertEqual(tracker.velocity, 0)
    }



    func testMultiYearDatasetFindsAdjacentActiveDaysAcrossYears() {
        let start = CivilDate(year: 2024, month: 1, day: 1).dayNumber
        let end = CivilDate(year: 2025, month: 12, day: 31).dayNumber
        let d1 = CivilDate(year: 2024, month: 3, day: 10).dayNumber
        let d2 = CivilDate(year: 2025, month: 1, day: 5).dayNumber
        let dataset = CalendarJournalDataset.build(
            years: [2024, 2025],
            dailyTotals: [d1: 3_600_000, d2: 5_400_000],
            validRange: start...end,
            descendingMonths: true
        )

        XCTAssertEqual(dataset.adjacentActiveDayISO(from: "2024-06-01", direction: -1), "2024-03-10")
        XCTAssertEqual(dataset.adjacentActiveDayISO(from: "2024-06-01", direction: 1), "2025-01-05")
        XCTAssertNil(dataset.adjacentActiveDayISO(from: "2024-03-10", direction: -1))
    }

    @MainActor
    func testDayTimelineClustersContiguousHoursAndScopesInspector() {
        let tracks: [CalendarHourTrack] = [
            CalendarHourTrack(hour: 1, title: "Night Song", artist: "Artist A", milliseconds: 900_000),
            CalendarHourTrack(hour: 2, title: "Late Track", artist: "Artist A", milliseconds: 1_200_000),
            CalendarHourTrack(hour: 14, title: "Afternoon Cut", artist: "Artist B", milliseconds: 1_800_000),
            CalendarHourTrack(hour: 15, title: "Afternoon Cut", artist: "Artist B", milliseconds: 600_000),
            CalendarHourTrack(hour: 16, title: "Sunset Song", artist: "Artist C", milliseconds: 1_500_000)
        ]
        let timeline = CalendarDayTimeline.build(isoDay: "2025-06-26", hourlyTracks: tracks)

        XCTAssertEqual(timeline.activeHourCount, 5)
        XCTAssertEqual(timeline.clusters.count, 2)
        XCTAssertEqual(timeline.clusters[0].hourRange, 1...2)
        XCTAssertEqual(timeline.clusters[0].timeOfDayName, "Late Night")
        XCTAssertEqual(timeline.clusters[0].totalMilliseconds, 2_100_000)
        XCTAssertEqual(timeline.clusters[1].hourRange, 14...16)
        XCTAssertEqual(timeline.clusters[1].timeOfDayName, "Afternoon")
        XCTAssertEqual(timeline.clusters[1].totalMilliseconds, 3_900_000)
        XCTAssertEqual(timeline.peakHour, 14)
    }

    private func writeTimelineDatabase(
        to url: URL,
        isoDay: String,
        artistDurationMs: Int64,
        unknownDurationMs: Int64,
        artistPlays: Int64 = 2,
        unknownPlays: Int64 = 1,
        artistSkipsSQL: String = "0"
    ) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let staging = dir.appendingPathComponent(".tmp-\(UUID().uuidString).duckdb")
        defer { try? FileManager.default.removeItem(at: staging) }
        do {
            try DuckDBTestFixture.copyEmptyTemplate(to: staging, includeViews: true)
            let db = try Database(store: .file(at: staging))
            let con = try db.connect()
            try con.execute("""
                BEGIN TRANSACTION;
                INSERT INTO metadata VALUES
                    ('schema_version', '2'),
                    ('snapshot_id', '00000000-0000-0000-0000-000000000001'),
                    ('resolver_version', '1'),
                    ('normalization_version', '1');
                INSERT INTO sources VALUES
                    (1, 'activity', 0, 'available', 'local_start', DATE '\(isoDay)', DATE '\(isoDay)', 2),
                    (2, 'daily', 0, 'available', 'utc_end_to_local_start', DATE '\(isoDay)', DATE '\(isoDay)', 2),
                    (3, 'tracks', 0, 'available', 'utc', NULL, NULL, 1),
                    (4, 'artists', 0, 'available', 'utc', NULL, NULL, 1);
                INSERT INTO source_rows VALUES
                    (1, 3, 1, 0, 'included', NULL),
                    (2, 4, 1, 0, 'included', NULL),
                    (10, 1, 1, 0, 'included', NULL),
                    (11, 1, 2, 0, 'included', NULL),
                    (20, 2, 1, 0, 'included', NULL),
                    (21, 2, 2, 0, 'included', NULL);
                INSERT INTO observations VALUES
                    (1, NULL, 'Track One', 'Artist A', 'Album A', NULL, 'Indie', NULL, NULL, 180000, NULL, NULL, NULL, NULL, 'track one', 'artist a', 'album a'),
                    (2, NULL, NULL, 'Artist A', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'artist a', NULL),
                    (10, NULL, 'Track One', 'Artist A', 'Album A', NULL, 'Indie', NULL, NULL, 180000, NULL, NULL, NULL, NULL, 'track one', 'artist a', 'album a'),
                    (11, NULL, 'Mystery Track', NULL, NULL, NULL, NULL, NULL, NULL, 120000, NULL, NULL, NULL, NULL, 'mystery track', NULL, NULL),
                    (20, 'Artist A - Track One', 'Track One', 'Artist A', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'track one', 'artist a', NULL),
                    (21, 'Mystery Track', 'Mystery Track', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'mystery track', NULL, NULL);
                INSERT INTO artists VALUES
                    (2, 2, 'art-1', 'Artist A', 'artist a');
                INSERT INTO tracks VALUES
                    (1, 1, NULL, NULL, 'Track One', 'track one', NULL, 'Indie', NULL, NULL, 180000, NULL, 'unresolved', 'insufficient_evidence');
                INSERT INTO track_artists VALUES
                    (1, 1, 2, 'Artist A', 'primary');
                INSERT INTO activity_events (
                    event_id, start_utc, end_utc, offset_s, local_start, local_end, duration_ms,
                    event_type, media_type, item_type, end_reason,
                    artist_id, resolved_artist, resolved_genre, track_id,
                    library_match, match_reason
                ) VALUES
                    (10, TIMESTAMP '\(isoDay) 10:00:00', TIMESTAMP '\(isoDay) 10:01:00', 0,
                     TIMESTAMP '\(isoDay) 10:00:00', TIMESTAMP '\(isoDay) 10:01:00', \(artistDurationMs),
                     'PLAY_END', 'AUDIO', 'ITUNES_STORE_CONTENT', 'NATURAL_END_OF_TRACK',
                     2, 'Artist A', 'Indie', 1, 'unmatched', 'no_release_match'),
                    (11, TIMESTAMP '\(isoDay) 11:00:00', TIMESTAMP '\(isoDay) 11:00:30', 0,
                     TIMESTAMP '\(isoDay) 11:00:00', TIMESTAMP '\(isoDay) 11:00:30', \(unknownDurationMs),
                     'PLAY_END', 'AUDIO', 'ITUNES_STORE_CONTENT', 'NATURAL_END_OF_TRACK',
                     NULL, NULL, NULL, NULL, 'unmatched', 'no_release_match');
                INSERT INTO daily_track_counts VALUES
                    (20, DATE '\(isoDay)', 'raw-1', NULL, [10]::UTINYINT[], 'NATURAL_END_OF_TRACK', NULL,
                     \(artistPlays), \(artistSkipsSQL), \(artistDurationMs), 2, 1, NULL, 'typed_id_and_credit',
                     DATE '\(isoDay)', 'unique', 'all_utc_end_hours'),
                    (21, DATE '\(isoDay)', NULL, NULL, [11]::UTINYINT[], 'NATURAL_END_OF_TRACK', NULL,
                     \(unknownPlays), 1, \(unknownDurationMs), NULL, NULL, NULL, 'missing_identifier',
                     DATE '\(isoDay)', 'unique', 'all_utc_end_hours');
                """)
            try DuckDBTestFixture.refreshCoverage(on: con)
            try con.execute("COMMIT;")
            try con.execute("CHECKPOINT;")
            withExtendedLifetime(con) {}
            withExtendedLifetime(db) {}
        }
        ListeningDatabase.invalidateReadOnlyCache()
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: staging, to: url)
    }

    func testDayTimelineCacheInvalidatesOnInPlaceReplacement() async throws {
        await CalendarDayTimelineCache.shared.clear()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("timeline-cache-replace-\(UUID().uuidString)")
        defer {
            ListeningDatabase.invalidateReadOnlyCache()
            try? FileManager.default.removeItem(at: dir)
        }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeTimelineDatabase(to: url, isoDay: "2024-05-10", artistDurationMs: 60_000, unknownDurationMs: 30_000)

        let firstResult = await CalendarDayTimelineCache.shared.load(
            isoDay: "2024-05-10", beside: url.path, artistName: nil
        )
        let first = try XCTUnwrap(firstResult)
        XCTAssertEqual(first.totalMilliseconds, 90_000)
        let countBeforeClear = await CalendarDayTimelineCache.shared.cachedEntryCount()
        XCTAssertEqual(countBeforeClear, 1)

        try writeTimelineDatabase(to: url, isoDay: "2024-05-10", artistDurationMs: 180_000, unknownDurationMs: 45_000)

        let secondResult = await CalendarDayTimelineCache.shared.load(
            isoDay: "2024-05-10", beside: url.path, artistName: nil
        )
        let second = try XCTUnwrap(secondResult)
        XCTAssertEqual(second.totalMilliseconds, 225_000)
        let countAfterReplace = await CalendarDayTimelineCache.shared.cachedEntryCount()
        XCTAssertEqual(countAfterReplace, 1)

        await CalendarDayTimelineCache.shared.clear()
        let countAfterClear = await CalendarDayTimelineCache.shared.cachedEntryCount()
        XCTAssertEqual(countAfterClear, 0)
    }

    func testDayTimelineDistinguishesUnknownArtistFromUnfiltered() async throws {
        await CalendarDayTimelineCache.shared.clear()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("timeline-cache-unknown-\(UUID().uuidString)")
        defer {
            ListeningDatabase.invalidateReadOnlyCache()
            try? FileManager.default.removeItem(at: dir)
        }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeTimelineDatabase(
            to: url, isoDay: "2024-05-10",
            artistDurationMs: 60_000, unknownDurationMs: 30_000,
            artistPlays: 2, unknownPlays: 1, artistSkipsSQL: "NULL"
        )

        let allResult = await CalendarDayTimelineCache.shared.load(
            isoDay: "2024-05-10", beside: url.path, artistName: nil, artistIsUnknown: false
        )
        let all = try XCTUnwrap(allResult)
        XCTAssertEqual(all.totalMilliseconds, 90_000)
        XCTAssertEqual(all.plays, 3)

        let unknownResult = await CalendarDayTimelineCache.shared.load(
            isoDay: "2024-05-10", beside: url.path, artistName: UnassignedArtistStat.displayName, artistIsUnknown: true
        )
        let unknown = try XCTUnwrap(unknownResult)
        XCTAssertEqual(unknown.totalMilliseconds, 30_000)
        XCTAssertEqual(unknown.plays, 1)
        XCTAssertEqual(unknown.skips, 1)
        XCTAssertEqual(unknown.hours[11].milliseconds, 30_000)
        XCTAssertEqual(unknown.hours[10].milliseconds, 0)

        let namedResult = await CalendarDayTimelineCache.shared.load(
            isoDay: "2024-05-10", beside: url.path, artistName: "Artist A", artistIsUnknown: false
        )
        let named = try XCTUnwrap(namedResult)
        XCTAssertEqual(named.totalMilliseconds, 60_000)
        XCTAssertEqual(named.plays, 2)
        XCTAssertNil(named.skips)
        XCTAssertEqual(named.hours[10].milliseconds, 60_000)
        XCTAssertEqual(named.hours[11].milliseconds, 0)
        let namedTrack = try XCTUnwrap(named.hours[10].tracks.first)
        XCTAssertEqual(namedTrack.artistKey, "2")
        XCTAssertEqual(namedTrack.songKey, "track:1")
        XCTAssertEqual(named.playStats(for: namedTrack), CalendarTrackPlayStats(plays: 2, skips: nil))

        let emptyNamedResult = CalendarDayTimelineCache.querySync(
            at: url, isoDay: "2024-05-10", artistFilter: .named("")
        )
        let emptyNamed = try XCTUnwrap(emptyNamedResult)
        XCTAssertEqual(emptyNamed.totalMilliseconds, 0)
        XCTAssertNil(emptyNamed.plays)
        XCTAssertNil(emptyNamed.skips)

        await CalendarDayTimelineCache.shared.clear()
    }
}
