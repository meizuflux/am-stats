import AppKit
import XCTest
@testable import ListeningHistory

@MainActor
final class ChartScrollTests: XCTestCase {
    private let chartHeight: CGFloat = 214

    private func bucket(_ key: String, _ milliseconds: Int64) -> ChartBucket {
        ChartBucket(
            key: key,
            isoStart: key,
            isoEnd: key,
            shortLabel: key,
            weekdayLabel: key,
            tooltipLabel: "Synthetic \(key)",
            milliseconds: milliseconds,
            minutes: Int(milliseconds / 60_000),
            topArtist: "Synthetic",
            topArtistMilliseconds: milliseconds,
            topArtistMinutes: Int(milliseconds / 60_000),
            artistCount: milliseconds > 0 ? 1 : 0,
            hasUnknownArtist: false
        )
    }

    private func series(_ count: Int, range: TimeRange, value: (Int) -> Int64 = { Int64(60_000 * ($0 % 12 + 1)) }) -> [ChartBucket] {
        let prefix = "r\(range.rawValue)-"
        return (0..<count).map { bucket("\(prefix)\($0)", value($0)) }
    }

    private func host(_ view: NSView, size: NSSize) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let container = FlippedView(frame: NSRect(origin: .zero, size: size))
        view.frame = NSRect(origin: .zero, size: size)
        container.addSubview(view)
        window.contentView = container
        window.orderFrontRegardless()
        return window
    }

    private func apply(
        _ chart: MetalBarChartView,
        series: [ChartBucket],
        range: TimeRange,
        granularity: ChartGranularity = .day,
        artist: String? = nil,
        average: Double = 12,
        bound: Double = 60
    ) {
        chart.update(
            series: series,
            range: range,
            granularity: granularity,
            selectedArtist: artist,
            dailyAverage: average,
            yAxisUpperBound: bound
        )
    }

    private func keyEvent(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    private func mouseDownEvent(at point: CGPoint, in chart: MetalBarChartView, window: NSWindow) -> NSEvent {
        let windowPoint = chart.convert(point, to: nil)
        return NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: windowPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )!
    }

    // MARK: - Pure Geometry

    func testFitVersusOverflowThreshold() {
        let plotWidth: CGFloat = 700
        XCTAssertFalse(ChartScrollMetrics.isScrollable(bucketCount: 7, plotWidth: plotWidth))
        XCTAssertFalse(ChartScrollMetrics.isScrollable(bucketCount: 17, plotWidth: plotWidth))
        XCTAssertTrue(ChartScrollMetrics.isScrollable(bucketCount: 18, plotWidth: plotWidth))
        XCTAssertTrue(ChartScrollMetrics.isScrollable(bucketCount: 30, plotWidth: plotWidth))
        XCTAssertTrue(ChartScrollMetrics.isScrollable(bucketCount: 90, plotWidth: plotWidth))
        XCTAssertFalse(ChartScrollMetrics.isScrollable(bucketCount: 0, plotWidth: plotWidth))
        XCTAssertFalse(ChartScrollMetrics.isScrollable(bucketCount: 90, plotWidth: 0))

        XCTAssertEqual(ChartScrollMetrics.slotWidth(bucketCount: 7, plotWidth: plotWidth), 100, accuracy: 0.001)
        XCTAssertEqual(ChartScrollMetrics.contentWidth(bucketCount: 7, plotWidth: plotWidth), 700, accuracy: 0.001)
        XCTAssertEqual(ChartScrollMetrics.maxOffset(bucketCount: 7, plotWidth: plotWidth), 0, accuracy: 0.001)

        XCTAssertEqual(ChartScrollMetrics.slotWidth(bucketCount: 30, plotWidth: plotWidth), 40, accuracy: 0.001)
        XCTAssertEqual(ChartScrollMetrics.contentWidth(bucketCount: 30, plotWidth: plotWidth), 1200, accuracy: 0.001)
        XCTAssertEqual(ChartScrollMetrics.maxOffset(bucketCount: 90, plotWidth: plotWidth), 3600 - 700, accuracy: 0.001)
    }

    func testScrollRangeClampingAndReveal() {
        let count = 30
        let plotWidth: CGFloat = 700
        let maxOffset = ChartScrollMetrics.maxOffset(bucketCount: count, plotWidth: plotWidth)
        XCTAssertEqual(maxOffset, 500, accuracy: 0.001)
        XCTAssertEqual(ChartScrollMetrics.clampedOffset(-40, bucketCount: count, plotWidth: plotWidth), 0)
        XCTAssertEqual(ChartScrollMetrics.clampedOffset(9999, bucketCount: count, plotWidth: plotWidth), maxOffset)
        XCTAssertEqual(ChartScrollMetrics.clampedOffset(.nan, bucketCount: count, plotWidth: plotWidth), 0)

        // Already visible selection keeps the current offset.
        XCTAssertEqual(
            ChartScrollMetrics.revealOffset(forBucket: 15, currentOffset: 0, bucketCount: count, plotWidth: plotWidth),
            0
        )
        XCTAssertEqual(
            ChartScrollMetrics.revealOffset(forBucket: 15, currentOffset: 300, bucketCount: count, plotWidth: plotWidth),
            300
        )
        // Clipped right selection scrolls minimally into view with margin.
        XCTAssertEqual(
            ChartScrollMetrics.revealOffset(forBucket: 18, currentOffset: 0, bucketCount: count, plotWidth: plotWidth),
            70
        )
        // Clipped left selection scrolls back.
        XCTAssertEqual(
            ChartScrollMetrics.revealOffset(forBucket: 0, currentOffset: 400, bucketCount: count, plotWidth: plotWidth),
            0
        )
        // Fit layouts never scroll.
        XCTAssertEqual(
            ChartScrollMetrics.revealOffset(forBucket: 5, currentOffset: 20, bucketCount: 7, plotWidth: plotWidth),
            0
        )
    }

    func testVisibleTickIndicesStayBoundedAcrossLargeSeries() {
        let count = 5000
        let ticks = ChartScrollMetrics.visibleTickIndices(
            bucketCount: count,
            plotWidth: 800,
            offset: 40 * 333,
            slot: 40
        )
        XCTAssertFalse(ticks.isEmpty)
        XCTAssertLessThanOrEqual(ticks.count, 9)
        XCTAssertEqual(ticks, ticks.sorted())
        XCTAssertTrue(ticks.allSatisfy { $0 >= 0 && $0 < count })
        for (a, b) in zip(ticks, ticks.dropFirst()) {
            XCTAssertGreaterThanOrEqual((b - a) * 40, 70)
        }
    }

    func testArbitraryLengthSeriesFitOverflowAndBoundedVisibleRendering() {
        let chart = MetalBarChartView(frame: .zero)
        let window = host(chart, size: NSSize(width: 900, height: chartHeight))
        defer { window.close() }
        chart.animationsEnabledForTesting = false

        // A 14-day custom series fits wide (14 * 40 <= 846) and scrolls narrow.
        let custom14 = series(14, range: .days30)
        apply(chart, series: custom14, range: .days30)
        chart.layout()
        XCTAssertFalse(chart.isScrollable)
        XCTAssertFalse(chart.usesNativeScrollContainer)
        XCTAssertLessThanOrEqual(chart.xTickLabelTexts.count, 7)

        chart.frame = NSRect(x: 0, y: 0, width: 420, height: chartHeight)
        chart.layout()
        XCTAssertTrue(chart.isScrollable)
        XCTAssertTrue(chart.usesNativeScrollContainer)
        XCTAssertEqual(chart.contentSlotWidth, 40, accuracy: 0.001)
        XCTAssertEqual(chart.maxScrollOffset, 14 * 40 - (420 - 54), accuracy: 0.01)
        XCTAssertEqual(chart.scrollOffset, chart.maxScrollOffset, accuracy: 0.001)

        // A 60-day custom series scrolls even at the wide chart width.
        chart.frame = NSRect(x: 0, y: 0, width: 900, height: chartHeight)
        apply(chart, series: series(60, range: .days30), range: .days30)
        chart.layout()
        XCTAssertTrue(chart.isScrollable)
        XCTAssertEqual(chart.contentSlotWidth, 40, accuracy: 0.001)
        XCTAssertEqual(chart.contentWidth, 2400, accuracy: 0.001)
        XCTAssertEqual(chart.scrollOffset, chart.maxScrollOffset, accuracy: 0.001)
        XCTAssertLessThanOrEqual(chart.xTickLabelTexts.count, 9)

        // A multi-year daily history (~3650 custom days) stays viewport-sized:
        // bounded date labels, visible-only bar encoding, and selection reveal.
        let huge = series(3650, range: .allTime)
        apply(chart, series: huge, range: .allTime)
        chart.layout()
        XCTAssertTrue(chart.isScrollable)
        XCTAssertEqual(chart.contentSlotWidth, 40, accuracy: 0.001)
        XCTAssertEqual(chart.contentWidth, 3650 * 40, accuracy: 0.01)
        XCTAssertEqual(chart.scrollDocumentWidth, 3650 * 40, accuracy: 0.01)
        XCTAssertEqual(chart.scrollOffset, chart.maxScrollOffset, accuracy: 0.01)
        XCTAssertNil(chart.selectedIndex)
        XCTAssertLessThanOrEqual(chart.xTickLabelTexts.count, 9)

        chart.setSelectedIndex(1800, notify: false)
        XCTAssertEqual(chart.selectedIndex, 1800)
        let slotLeft = 1800 * chart.contentSlotWidth
        XCTAssertGreaterThanOrEqual(slotLeft, chart.scrollOffset - 0.5)
        XCTAssertLessThanOrEqual(slotLeft + chart.contentSlotWidth, chart.scrollOffset + chart.bounds.width - 54 + 0.5)
        XCTAssertTrue(chart.usesNativeScrollContainer)
        XCTAssertFalse(chart.isTransitionLinkActive)
        XCTAssertTrue(chart.mtkView.isPaused)

        chart.redrawNow()
        XCTAssertGreaterThan(chart.lastBarInstanceCount, 0)
        XCTAssertLessThanOrEqual(chart.lastBarInstanceCount, 32)
    }

    func testSelectionAndHoverBandAlphaMatchSharedDarkPalette() {
        let chart = MetalBarChartView(frame: .zero)
        XCTAssertEqual(chart.selectedBandAlpha, 0.36, accuracy: 0.001)
        XCTAssertEqual(chart.hoverBandAlpha, 0.28, accuracy: 0.001)
        XCTAssertEqual(chart.selectedIndicatorAlpha, 1.0, accuracy: 0.001)
    }

    // MARK: - View Integration

    func testFitSeriesHasNoScrollAreaAndOverflowUsesNativeScrollContainer() {
        let chart = MetalBarChartView(frame: .zero)
        let window = host(chart, size: NSSize(width: 900, height: chartHeight))
        defer { window.close() }

        let seven = series(7, range: .days7)
        apply(chart, series: seven, range: .days7)
        chart.layout()
        XCTAssertFalse(chart.isScrollable)
        XCTAssertFalse(chart.usesNativeScrollContainer)
        XCTAssertEqual(chart.scrollOffset, 0)
        XCTAssertEqual(chart.contentSlotWidth, (chart.bounds.width - 42 - 12) / 7, accuracy: 0.01)
        XCTAssertEqual(chart.maxScrollOffset, 0)

        let thirty = series(30, range: .days30)
        apply(chart, series: thirty, range: .days30)
        chart.layout()
        XCTAssertTrue(chart.isScrollable)
        XCTAssertTrue(chart.usesNativeScrollContainer)
        XCTAssertTrue(chart.usesGraphiteScroller)
        XCTAssertEqual(chart.contentSlotWidth, 40, accuracy: 0.001)
        XCTAssertEqual(chart.contentWidth, 1200, accuracy: 0.001)
        XCTAssertEqual(chart.scrollDocumentWidth, 1200, accuracy: 0.001)
        // No selection on range change: default to latest dates at trailing end.
        XCTAssertEqual(chart.scrollOffset, chart.maxScrollOffset, accuracy: 0.001)
        XCTAssertGreaterThan(chart.scrollOffset, 0)
        chart.settleTransition()
        XCTAssertFalse(chart.isTransitionLinkActive)
        XCTAssertTrue(chart.mtkView.isPaused)
        XCTAssertEqual(chart.xTickLabelTexts.count, ChartScrollMetrics.visibleTickIndices(
            bucketCount: 30,
            plotWidth: chart.bounds.width - 54,
            offset: chart.scrollOffset,
            slot: 40
        ).count)
    }

    func testHitTestingAndTooltipMappingAfterOffset() {
        let chart = MetalBarChartView(frame: .zero)
        let window = host(chart, size: NSSize(width: 900, height: chartHeight))
        defer { window.close() }
        let thirty = series(30, range: .days30)
        apply(chart, series: thirty, range: .days30)
        chart.layout()
        let plotMinX: CGFloat = 42
        let plotMaxX = chart.bounds.maxX - 12
        let y: CGFloat = 12 + 100

        // Trailing end viewport starts at offset 354: x=plotMinX+30 -> content 384 -> bucket 9.
        XCTAssertEqual(chart.hitTestBarIndex(at: CGPoint(x: plotMinX + 30, y: y)), 9)
        XCTAssertEqual(chart.hitTestBarIndex(at: CGPoint(x: plotMaxX - 1, y: y)), 29)
        XCTAssertNil(chart.hitTestBarIndex(at: CGPoint(x: plotMinX - 1, y: y)))

        chart.setScrollOffset(0, redraw: false)
        XCTAssertEqual(chart.scrollOffset, 0)
        XCTAssertEqual(chart.hitTestBarIndex(at: CGPoint(x: plotMinX + 5, y: y)), 0)
        XCTAssertEqual(chart.hitTestBarIndex(at: CGPoint(x: plotMinX + 20.5 * 40, y: y)), 20)

        chart.setHoveredIndex(15)
        XCTAssertFalse(chart.isTooltipHidden)
        let frameAtStart = chart.tooltipFrame
        chart.setScrollOffset(300, redraw: false)
        XCTAssertFalse(chart.isTooltipHidden)
        XCTAssertEqual(chart.tooltipFrame.origin.x, frameAtStart.origin.x - 300, accuracy: 0.5)

        // Hovered slot scrolled completely out of viewport hides the tooltip.
        chart.setScrollOffset(chart.maxScrollOffset, redraw: false)
        chart.setHoveredIndex(0)
        XCTAssertTrue(chart.isTooltipHidden)
    }

    func testSelectionRevealOnKeyboardClickAndEscape() {
        let chart = MetalBarChartView(frame: .zero)
        let window = host(chart, size: NSSize(width: 900, height: chartHeight))
        defer { window.close() }
        let thirty = series(30, range: .days30)
        apply(chart, series: thirty, range: .days30)
        chart.layout()
        chart.settleTransition()

        // Programmatic selection of an offscreen day reveals it.
        let maxOffset = chart.maxScrollOffset
        chart.setSelectedIndex(0, notify: false)
        XCTAssertEqual(chart.scrollOffset, 0, accuracy: 0.001)
        XCTAssertEqual(chart.selectedIndex, 0)

        // Keyboard right arrow advances selection and auto-scrolls it into view.
        chart.setSelectedIndex(5, notify: false)
        chart.setScrollOffset(maxOffset, redraw: false)
        chart.setSelectedIndex(5, notify: false)
        chart.keyDown(with: keyEvent(124))
        XCTAssertEqual(chart.selectedIndex, 6)
        let expected = ChartScrollMetrics.revealOffset(
            forBucket: 6,
            currentOffset: maxOffset,
            bucketCount: 30,
            plotWidth: chart.bounds.width - 54
        )
        XCTAssertEqual(chart.scrollOffset, expected, accuracy: 0.001)
        XCTAssertLessThan(chart.scrollOffset, maxOffset)

        // Escape clears selection but keeps scroll position.
        let offsetBeforeEscape = chart.scrollOffset
        chart.keyDown(with: keyEvent(53))
        XCTAssertNil(chart.selectedIndex)
        XCTAssertEqual(chart.scrollOffset, offsetBeforeEscape, accuracy: 0.001)

        // Click hit-testing after offset selects the mapped day.
        chart.setScrollOffset(200, redraw: false)
        let clickPoint = CGPoint(x: 42 + 25, y: 12 + 80)
        XCTAssertEqual(chart.hitTestBarIndex(at: clickPoint), 5)
        chart.mouseDown(with: mouseDownEvent(at: clickPoint, in: chart, window: window))
        XCTAssertEqual(chart.selectedIndex, 5)
    }

    func testRangeFilterResizeAndSessionScrollBehavior() {
        let chart = MetalBarChartView(frame: .zero)
        let window = host(chart, size: NSSize(width: 900, height: chartHeight))
        defer { window.close() }
        let thirty = series(30, range: .days30)
        apply(chart, series: thirty, range: .days30)
        chart.layout()
        chart.setScrollOffset(200, redraw: false)
        XCTAssertEqual(chart.scrollOffset, 200, accuracy: 0.001)

        // Value-only update (artist filter) keeps the same date window.
        apply(chart, series: series(30, range: .days30, value: { Int64(30_000 * ($0 % 5 + 1)) }), range: .days30, artist: "Synthetic")
        XCTAssertEqual(chart.scrollOffset, 200, accuracy: 0.001)

        // Pure resize preserves leading date (same fixed slot width / offset).
        chart.frame = NSRect(x: 0, y: 0, width: 1000, height: chartHeight)
        chart.layout()
        XCTAssertEqual(chart.scrollOffset, 200, accuracy: 0.001)
        XCTAssertEqual(chart.contentSlotWidth, 40, accuracy: 0.001)

        // Range change to 90D with no selection anchors to latest trailing edge.
        let ninety = series(90, range: .days90)
        apply(chart, series: ninety, range: .days90)
        chart.layout()
        XCTAssertEqual(chart.scrollOffset, chart.maxScrollOffset, accuracy: 0.001)

        // Select a key then change range while that key is still present.
        chart.setSelectedIndex(12, notify: false)
        chart.setScrollOffset(chart.maxScrollOffset, redraw: false)
        chart.update(
            series: thirty,
            range: .days30,
            granularity: .day,
            selectedArtist: nil,
            dailyAverage: 12,
            yAxisUpperBound: 60
        )
        // Selected key is not in 30D (prefix differs), so selection clears and trailing applies.
        XCTAssertNil(chart.selectedIndex)
        XCTAssertEqual(chart.scrollOffset, chart.maxScrollOffset, accuracy: 0.001)

        // Range change clears even when a matching key exists in the new series.
        chart.setSelectedKey(thirty[3].key, notify: false)
        XCTAssertEqual(chart.selectedIndex, 3)
        chart.setScrollOffset(0, redraw: false)
        let expanded = thirty + series(60, range: .days90)
        chart.update(
            series: expanded,
            range: .days90,
            granularity: .day,
            selectedArtist: nil,
            dailyAverage: 12,
            yAxisUpperBound: 60
        )
        XCTAssertNil(chart.selectedIndex)
        XCTAssertNil(chart.selectedKey)
        XCTAssertEqual(chart.scrollOffset, chart.maxScrollOffset, accuracy: 0.001)

        // Only an explicit controller selection after update restores/reveals it.
        chart.setSelectedKey(thirty[3].key, notify: false)
        XCTAssertEqual(chart.selectedIndex, 3)
        let expectedReveal = ChartScrollMetrics.revealOffset(
            forBucket: 3,
            currentOffset: chart.maxScrollOffset,
            bucketCount: expanded.count,
            plotWidth: chart.bounds.width - 54
        )
        XCTAssertEqual(chart.scrollOffset, expectedReveal, accuracy: 0.5)
        let restoredSlot = 3 * chart.contentSlotWidth
        XCTAssertGreaterThanOrEqual(restoredSlot, chart.scrollOffset - 0.5)
        XCTAssertLessThanOrEqual(restoredSlot + chart.contentSlotWidth, chart.scrollOffset + chart.bounds.width - 54 + 0.5)

        // Returning to a fitting range disables scroll and resets offset.
        apply(chart, series: series(7, range: .days7), range: .days7)
        chart.layout()
        XCTAssertFalse(chart.isScrollable)
        XCTAssertEqual(chart.scrollOffset, 0, accuracy: 0.001)
        XCTAssertFalse(chart.usesNativeScrollContainer)
    }

    func testAccessibilityScrollActionsAndNoIdleDisplayLink() {
        let chart = MetalBarChartView(frame: .zero)
        let window = host(chart, size: NSSize(width: 900, height: chartHeight))
        defer { window.close() }
        apply(chart, series: series(7, range: .days7), range: .days7)
        chart.layout()
        XCTAssertFalse(chart.accessibilityScrollLater())
        XCTAssertFalse(chart.accessibilityScrollEarlier())

        apply(chart, series: series(30, range: .days30), range: .days30)
        chart.layout()
        chart.settleTransition()
        XCTAssertFalse(chart.isTransitionLinkActive)
        XCTAssertTrue(chart.mtkView.isPaused)
        let actions = chart.accessibilityCustomActions() ?? []
        XCTAssertEqual(actions.map(\.name), ["Scroll to earlier dates", "Scroll to later dates"])
        let start = chart.scrollOffset
        XCTAssertTrue(chart.accessibilityScrollEarlier())
        XCTAssertLessThan(chart.scrollOffset, start)
        XCTAssertTrue(chart.accessibilityScrollLater())
        XCTAssertGreaterThan(chart.scrollOffset, start - 1)

        // Native scroll-view bounds changes drive offset, tick labels, and redraw.
        chart.setScrollOffset(chart.maxScrollOffset, redraw: false)
        chart.scrollClipView.setBoundsOrigin(NSPoint(x: 120, y: 0))
        NotificationCenter.default.post(
            name: NSView.boundsDidChangeNotification,
            object: chart.scrollClipView
        )
        XCTAssertEqual(chart.scrollOffset, 120, accuracy: 0.001)
        XCTAssertEqual(chart.scrollClipView.bounds.origin.x, 120, accuracy: 0.001)

        // Repeated identical offsets must not schedule redraws or revive a link.
        let requests = chart.redrawRequestCount
        for _ in 0..<20 {
            chart.setScrollOffset(chart.scrollOffset)
        }
        XCTAssertEqual(chart.redrawRequestCount, requests)
        XCTAssertFalse(chart.isTransitionLinkActive)
        XCTAssertFalse(chart.hasActiveTransition)
    }
}
