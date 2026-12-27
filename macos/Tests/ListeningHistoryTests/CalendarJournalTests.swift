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

    @MainActor
    func testCalendarMetalPipelinesCompileAndStayIdleAtRest() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let engine = try XCTUnwrap(MetalChartEngine.shared)
        XCTAssertNotNil(engine.calendarDayPipeline)
        XCTAssertNotNil(engine.calendarGapPipeline)
        XCTAssertNotNil(engine.calendarStreakPipeline)

        let view = CalendarJournalMetalView(frame: NSRect(x: 0, y: 0, width: 820, height: 500))
        view.reduceMotionOverride = false
        let start = CivilDate(year: 2024, month: 1, day: 1).dayNumber
        let end = CivilDate(year: 2024, month: 12, day: 31).dayNumber
        let dataset = CalendarJournalDataset.build(years: [2024], dailyTotals: [start: 3_600_000], validRange: start...end)
        view.configure(dataset: dataset, selectedDayISO: nil, width: 820)

        XCTAssertTrue(view.mtkView.isPaused, "MTKView must remain paused for zero idle GPU redraw loops")
        XCTAssertTrue(view.mtkView.enableSetNeedsDisplay)
        XCTAssertFalse(view.hasActiveAnimationTimer, "No timer may run while journal is at rest")
        XCTAssertEqual(view.scrollVelocity, 0)

        // Reduced motion suppresses scroll-velocity timer completely.
        view.reduceMotionOverride = true
        view.setScrollOffset(120, ingestVelocity: true, timestamp: 1.0)
        XCTAssertFalse(view.hasActiveAnimationTimer)
        XCTAssertEqual(view.scrollVelocity, 0)

        // Keyboard navigation moves focus and emits VoiceOver announcement.
        view.moveFocus(dayDelta: 2)
        XCTAssertEqual(view.focusedDayNumber, end)
        XCTAssertNotNil(view.lastFocusAnnouncement)
        view.moveFocus(dayDelta: -1)
        XCTAssertEqual(view.focusedDayNumber, end - 1)
    }

    // MARK: - Journal View Integration (Sticky Header, Wheel, Docked Drawer)

    @MainActor
    func testCalendarJournalViewUpdatesStickyHeaderWheelAndOpensInspector() throws {
        _ = NSApplication.shared
        let view = CalendarJournalView(frame: NSRect(x: 0, y: 0, width: 1020, height: 640))
        let start = CivilDate(year: 2024, month: 1, day: 1).dayNumber
        let end = CivilDate(year: 2024, month: 12, day: 31).dayNumber
        let mar15 = CivilDate(year: 2024, month: 3, day: 15).dayNumber
        let datasetRange = start...end
        view.configure(
            years: [2024],
            activeYear: 2024,
            dailyTotals: [start: 5_400_000, start + 40: 1_800_000, mar15: 2_400_000],
            validRange: datasetRange,
            selectedDayISO: nil,
            artistName: nil
        )
        view.layoutSubtreeIfNeeded()

        // Empty months (e.g. April 2024) collapse to compact header + "No data" subtitle without a day grid.
        if let aprilIdx = view.dataset.monthIndex(year: 2024, month: 4) {
            let aprilLayout = view.metalView.layoutModel.monthLayouts[aprilIdx]
            XCTAssertTrue(aprilLayout.isCollapsedEmpty)
            XCTAssertTrue(aprilLayout.dayRects.isEmpty)
            XCTAssertTrue(aprilLayout.gapBandRects.isEmpty)
            XCTAssertLessThan(aprilLayout.frame.height, 70)
        } else {
            XCTFail("Expected April 2024 in full-year dataset")
        }

        XCTAssertFalse(view.isStickyHeaderVisible)
        XCTAssertFalse(view.isInspectorOpen)
        XCTAssertEqual(view.scrollView.convert(view.scrollView.bounds, to: view).minY, 0, accuracy: 0.5, "Calendar journal starts flush at top with no redundant internal top bar")
        XCTAssertFalse(view.isFilterChipVisible, "Artist filter chip must stay hidden when no artist filter is active")
        XCTAssertFalse(view.isHoverPillVisible, "Hover readout pill must stay hidden at rest")

        // Hover readout pill appears aligned bottom-left with the legend pill and hides again when cleared.
        view.metalView.onHoverText?("Mar 15, 2024 · 40m")
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.isHoverPillVisible)
        XCTAssertEqual(view.hoverReadoutText, "Mar 15, 2024 · 40m")
        XCTAssertEqual(view.floatingHoverPillFrame.maxY, view.floatingLegendPillFrame.maxY, accuracy: 0.5)
        XCTAssertLessThan(view.floatingHoverPillFrame.maxX, view.floatingLegendPillFrame.minX)
        view.metalView.onHoverText?(nil)
        XCTAssertFalse(view.isHoverPillVisible)

        // Artist filter chip appears at top-left only when an artist filter is active.
        view.configure(
            years: [2024],
            activeYear: 2024,
            dailyTotals: [start: 5_400_000, start + 40: 1_800_000, mar15: 2_400_000],
            validRange: datasetRange,
            selectedDayISO: nil,
            artistName: "Test Artist"
        )
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.isFilterChipVisible)
        XCTAssertLessThan(view.filterChipFrame.minY, 24)
        XCTAssertLessThan(view.filterChipFrame.minX, 40)
        view.configure(
            years: [2024],
            activeYear: 2024,
            dailyTotals: [start: 5_400_000, start + 40: 1_800_000, mar15: 2_400_000],
            validRange: datasetRange,
            selectedDayISO: nil,
            artistName: nil
        )
        XCTAssertFalse(view.isFilterChipVisible)
        XCTAssertTrue(view.isMonthDockVisible, "Right floating month wheel must be visible")
        XCTAssertEqual(view.monthShortcutCount, 12)
        XCTAssertEqual(view.yearOptionCount, 1)
        XCTAssertGreaterThan(view.floatingYearPillFrame.height, 0)
        XCTAssertGreaterThan(view.floatingMonthWheelFrame.height, 0)
        XCTAssertGreaterThan(view.floatingLegendPillFrame.height, 0)
        XCTAssertLessThan(view.floatingYearPillFrame.maxY, view.floatingMonthWheelFrame.minY, "Year pill must sit directly above the month wheel")
        if let firstJournalMonth = view.metalView.layoutModel.monthLayouts.first?.frame {
            XCTAssertLessThanOrEqual(firstJournalMonth.maxX, view.floatingMonthWheelFrame.minX, "Journal grid must stay clear of right floating month wheel")
        }

        let fixedCenterFrame = view.wheelCenterHighlightFrame
        view.scrollToMonth(year: 2024, month: 3)
        view.scrollTo(y: view.currentScrollY + 80, ingestVelocity: false)
        XCTAssertTrue(view.isStickyHeaderVisible)
        XCTAssertEqual(view.stickyHeaderMonthTitle, "March 2024")
        XCTAssertEqual(view.displayedActiveMonth, 3)
        XCTAssertEqual(view.displayedYear, 2024)
        XCTAssertEqual(view.wheelCenterHighlightFrame, fixedCenterFrame, "Month wheel center highlight box must remain fixed while months roll through it")

        // Bottom day drawer cannot open without a selected day.
        view.setInspectorOpen(true)
        XCTAssertFalse(view.isInspectorOpen)

        view.updateSelectedDay("2024-01-01", openInspector: true)
        XCTAssertTrue(view.isInspectorOpen)
        XCTAssertEqual(view.selectedDayISO, "2024-01-01")

        // Drawer height clamps cleanly within min/max bounds without altering parent view bounds.
        let sizeBeforeResize = view.frame.size
        view.setInspectorHeight(90)
        XCTAssertEqual(view.inspectorHeight, CalendarDayInspectorView.minHeight)
        view.setInspectorHeight(900)
        XCTAssertLessThanOrEqual(view.inspectorHeight, 640 * 0.65 + 1)
        XCTAssertEqual(view.frame.size, sizeBeforeResize, "Resizing the bottom drawer must never alter the host view or window size")

        view.updateSelectedDay(nil)
        XCTAssertFalse(view.isInspectorOpen)
    }

    @MainActor
    func testInfiniteScrollCrossesActiveYearsUpdatesYearPillAndMonthWheel() {
        _ = NSApplication.shared
        let view = CalendarJournalView(frame: NSRect(x: 0, y: 0, width: 1020, height: 640))
        // Span starts Aug 2022 and ends Jun 2024 so outside-span months (Jan-Jul 2022, Jul-Dec 2024) must be omitted.
        let start = CivilDate(year: 2022, month: 8, day: 1).dayNumber
        let end = CivilDate(year: 2024, month: 6, day: 30).dayNumber
        let day2024Jun = CivilDate(year: 2024, month: 6, day: 12).dayNumber
        let day2024Jan = CivilDate(year: 2024, month: 1, day: 10).dayNumber
        let day2022Dec = CivilDate(year: 2022, month: 12, day: 20).dayNumber
        let day2022Aug = CivilDate(year: 2022, month: 8, day: 14).dayNumber

        view.configure(
            years: [2021, 2022, 2023, 2024],
            activeYear: nil,
            dailyTotals: [
                day2024Jun: 3_600_000,
                day2024Jan: 2_400_000,
                day2022Dec: 1_800_000,
                day2022Aug: 1_200_000
            ],
            validRange: start...end,
            selectedDayISO: nil,
            artistName: nil
        )
        view.layoutSubtreeIfNeeded()

        // Metal layer presents with Core Animation transaction to keep text overlays lockstep with tiles.
        if let metalLayer = view.metalView.mtkView.layer as? CAMetalLayer {
            XCTAssertTrue(metalLayer.presentsWithTransaction)
        }

        // Zero-playtime years (2021, 2023) and outside-span months (Jul-Dec 2024, Jan-Jul 2022) must be excluded.
        XCTAssertEqual(view.availableYears, [2022, 2024])
        XCTAssertEqual(view.yearOptionCount, 2)
        XCTAssertTrue(view.dataset.months.allSatisfy(\.isInRange), "No outside-span months should appear in the infinite journal")
        XCTAssertEqual(view.dataset.months.first?.title, "June 2024", "Reverse-time journal must start with the most recent in-range month")
        XCTAssertEqual(view.dataset.months.last?.title, "August 2022")

        // Starts at the top (June 2024) working backwards in time down the scroll view across the 12-month wheel.
        XCTAssertEqual(view.displayedYear, 2024)
        XCTAssertEqual(view.displayedActiveMonth, 6)
        XCTAssertEqual(view.wheelVisibleMonthTitles, ["Jun", "May", "Apr", "Mar", "Feb", "Jan", "Dec"])

        // Scrolling down across the year boundary into January 2024 fills the 12-month wheel with 2024 above and 2022 below.
        view.scrollToMonth(year: 2024, month: 1)
        XCTAssertEqual(view.displayedYear, 2024)
        XCTAssertEqual(view.displayedActiveMonth, 1)
        XCTAssertEqual(view.wheelVisibleMonthTitles, ["Jun", "May", "Apr", "Mar", "Feb", "Jan", "Dec", "Nov", "Oct", "Sep", "Aug"])

        // Scrolling further down into December 2022 flips the top year pill to 2022.
        view.scrollToMonth(year: 2022, month: 12)
        XCTAssertEqual(view.displayedYear, 2022)
        XCTAssertEqual(view.displayedActiveMonth, 12)
    }

    @MainActor
    func testResizeKeepsDocumentSpacerSyncedAndBottomScrollShowsFullLastMonth() throws {
        _ = NSApplication.shared
        let view = CalendarJournalView(frame: NSRect(x: 0, y: 0, width: 640, height: 520))
        let start = CivilDate(year: 2023, month: 3, day: 1).dayNumber
        let end = CivilDate(year: 2025, month: 12, day: 31).dayNumber
        var totals: [Int: Int64] = [:]
        for y in 2023...2025 {
            let firstM = (y == 2023) ? 3 : 1
            for m in firstM...12 {
                totals[CivilDate(year: y, month: m, day: 10).dayNumber] = 3_600_000
            }
        }
        view.configure(
            years: [2023, 2024, 2025],
            activeYear: 2025,
            dailyTotals: totals,
            validRange: start...end,
            selectedDayISO: nil,
            artistName: nil
        )
        view.layoutSubtreeIfNeeded()
        let narrowHeight = try XCTUnwrap(view.scrollView.documentView?.frame.height)
        XCTAssertEqual(narrowHeight, view.metalView.layoutModel.contentHeight, accuracy: 1.0)

        // Widening the window increases day-cell height; documentSpacer must grow in lockstep with Metal layout.
        view.frame = NSRect(x: 0, y: 0, width: 1360, height: 680)
        view.layoutSubtreeIfNeeded()
        let wideHeight = try XCTUnwrap(view.scrollView.documentView?.frame.height)
        XCTAssertGreaterThan(wideHeight, narrowHeight + 500, "Wider journal tiles must expand total content height")
        XCTAssertEqual(wideHeight, view.metalView.layoutModel.contentHeight, accuracy: 1.0, "Scroll document height must stay synced with Metal layout after resize")

        // Scrolling to the very bottom must expose the entire last month (March 2023) and end the wheel there.
        view.scrollTo(y: wideHeight, ingestVelocity: false)
        let lastMonthLayout = try XCTUnwrap(view.metalView.layoutModel.monthLayouts.last)
        let clipHeight = view.scrollView.contentView.bounds.height
        let visibleBottomY = lastMonthLayout.frame.maxY - view.currentScrollY
        XCTAssertLessThanOrEqual(visibleBottomY, clipHeight - 40, "Last month must sit fully above bottom edge with breathing room")
        XCTAssertEqual(view.displayedYear, 2023)
        XCTAssertEqual(view.displayedActiveMonth, 3)
        XCTAssertEqual(view.wheelVisibleMonthTitles.last, "Mar", "Month wheel must not display trailing items past the final month")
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

    func testIntensityScaleKeepsTypicalDaysInDeepBurgundyAndPeaksInVividCoral() {
        // Realistic span: 3m light day, 1.5h–2.5h normal days, up to 6h marathon day.
        var totals: [Int: Int64] = [:]
        totals[0] = 180_000 // 3 minutes
        for i in 1..<25 {
            totals[i] = Int64(1_200_000 + i * 360_000) // 20m .. 2h 44m
        }
        totals[25] = 21_600_000 // 6 hours
        let scale = CalendarIntensityScale.build(from: totals)
        let shortDay = scale.metrics(for: 180_000)
        let medianDay = scale.metrics(for: 5_520_000)
        let peakDay = scale.metrics(for: 21_600_000)

        XCTAssertLessThan(shortDay.logPercentile, 0.15, "Short 3m day must stay near bottom of burgundy ramp")
        XCTAssertGreaterThan(medianDay.logPercentile, 0.35)
        XCTAssertLessThan(medianDay.logPercentile, 0.72, "Typical listening days must stay in deep burgundy rather than shouting")
        XCTAssertGreaterThan(peakDay.logPercentile, 0.90, "Marathon days must reach vivid coral peak")

        let normalLuminance = Theme.relativeLuminance(of: Theme.calendarHeatColor(for: 0.50))
        let peakLuminance = Theme.relativeLuminance(of: Theme.calendarHeatColor(for: 1.00))
        XCTAssertLessThan(normalLuminance, 0.08, "Normal listening burgundy must stay calm and dark for crisp white text")
        XCTAssertGreaterThan(peakLuminance, normalLuminance * 2.5, "Exceptional coral peak must clearly stand out above normal burgundy")
        XCTAssertLessThan(peakLuminance, 0.25, "Even vivid coral peak must retain strong readability under white text")
    }

    @MainActor
    func testMetalSkipsCollapsedEmptyMonthsAndSuppressesDoubleFocusRingOnClick() {
        let start = CivilDate(year: 2024, month: 1, day: 1).dayNumber
        let end = CivilDate(year: 2025, month: 12, day: 31).dayNumber
        let dataset = CalendarJournalDataset.build(
            years: [2024, 2025],
            dailyTotals: [start: 3_600_000, start + 1: 7_200_000],
            validRange: start...end
        )

        let view = CalendarJournalMetalView(frame: NSRect(x: 0, y: 0, width: 920, height: 640))
        view.configure(dataset: dataset, selectedDayISO: "2024-01-01", width: 920)
        // Metal Pass 2 emits day cells only for non-empty months (31 days for Jan 2024), skipping collapsed empty months.
        let snapshot = view.buildVisibleInstancesForCurrentViewport()
        XCTAssertEqual(snapshot.days.count, 31, "Collapsed empty months must not emit Metal day cell instances")

        let selectedDayFlags = UInt32(snapshot.days[0].metrics.w + 0.5)
        XCTAssertEqual(selectedDayFlags & CalendarDayFlags.focused, 0, "Selected cell must not stack keyboard focus ring on top of selection ring")

        view.moveFocus(dayDelta: 1)
        let afterKey = view.buildVisibleInstancesForCurrentViewport()
        let focusedDayFlags = UInt32(afterKey.days[1].metrics.w + 0.5)
        XCTAssertNotEqual(focusedDayFlags & CalendarDayFlags.focused, 0, "Keyboard navigation must show focus ring on non-selected focused day")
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

        let inspector = CalendarDayInspectorView(frame: NSRect(x: 0, y: 0, width: 900, height: 304))
        inspector.apply(timeline: timeline)
        XCTAssertEqual(inspector.timelineSelection, .allDay)
        inspector.selectTimelineScope(.cluster(1))
        XCTAssertEqual(inspector.timelineSelection, .cluster(1))
        inspector.selectTimelineScope(.hour(14))
        XCTAssertEqual(inspector.timelineSelection, .hour(14))
    }
}
