import AppKit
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

    // MARK: - Intensity Scale (Log + Percentile)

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

        // Skewed distribution: 29 modest days (5m..45m) + 1 marathon day (10h).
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

    // MARK: - Quiet Stretches & Dataset Construction

    func testDatasetComputesLeapYearQuietStretchesAndQuietWeekRows() {
        let start = CivilDate(year: 2024, month: 1, day: 1).dayNumber
        let end = CivilDate(year: 2024, month: 12, day: 31).dayNumber
        var totals: [Int: Int64] = [:]
        // Listening on Jan 1–5 and Feb 1–5 -> 26-day quiet stretch (Jan 6–31).
        for d in 1...5 {
            totals[CivilDate(year: 2024, month: 1, day: d).dayNumber] = 1_800_000
            totals[CivilDate(year: 2024, month: 2, day: d).dayNumber] = 2_400_000
        }
        // Short 6-day gap Feb 6–11 must NOT be flagged as a 14-day quiet stretch.
        totals[CivilDate(year: 2024, month: 2, day: 12).dayNumber] = 3_600_000

        let dataset = CalendarJournalDataset.build(
            years: [2024],
            dailyTotals: totals,
            validRange: start...end,
            quietStretchThresholdDays: 14
        )

        XCTAssertEqual(dataset.months.count, 12)
        XCTAssertEqual(dataset.months[1].days.count, 29, "2024 is a leap year")
        XCTAssertEqual(dataset.months[0].firstMondayWeekday, 0, "Jan 1, 2024 was a Monday")

        let jan6 = dataset.day(forISO: "2024-01-06")
        let jan20 = dataset.day(forISO: "2024-01-20")
        let feb6 = dataset.day(forISO: "2024-02-06")
        XCTAssertEqual(jan6?.isGapStretch, true)
        XCTAssertEqual(jan20?.isGapStretch, true)
        XCTAssertEqual(feb6?.isGapStretch, false, "Short gaps under threshold must not trigger gap hatch")
        XCTAssertFalse(dataset.months[0].quietWeekRows.isEmpty, "Full silent weeks in January should emit spanning gap bands")
        XCTAssertEqual(dataset.months[0].totalMilliseconds, 9_000_000)
        XCTAssertEqual(dataset.months[0].activeDays, 5)
    }

    // MARK: - Virtualized Layout & Sticky Header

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

    // MARK: - Interaction-Only Scroll Velocity Decay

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

    // MARK: - Metal Pipelines & Zero Idle Loops

    // MARK: - Journal View Integration (Sticky Header, Wheel, Docked Drawer)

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
}
