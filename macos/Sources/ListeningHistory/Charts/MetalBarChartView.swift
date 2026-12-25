import AppKit
import Metal
import MetalKit
import QuartzCore
import simd

/// On-demand Metal GPU daily bar chart with native AppKit axis labels and crisp hover tooltip.
final class MetalBarChartView: NSView, MTKViewDelegate {
    let mtkView: MTKView
    let engine: MetalChartEngine?

    let rectRing: MetalChartBufferRing?
    let barRing: MetalChartBufferRing?
    var reusableRects: [RectInstance] = []
    var reusableBars: [BarInstance] = []

    var cachedYTicks: [Double] = []
    var cachedXIndices: [Int] = []
    var cachedLayoutSize: CGSize = .zero
    var needsDrawWhenVisible = false
    var redrawScheduled = false

    var series: [ChartBucket] = []
    var range: TimeRange = .days30
    var granularity: ChartGranularity = .day
    var selectedArtist: String?
    var dailyAverage: Double = 0
    var yAxisUpperBound: Double = 100
    private(set) var hoveredIndex: Int?
    private(set) var selectedIndex: Int?
    private(set) var selectedKey: String?

    // Plot insets inside the chart view (reserves clean margins for native crisp axis labels).
    let leftInset: CGFloat = 42
    let rightInset: CGFloat = 12
    let topInset: CGFloat = 12
    let baseBottomInset: CGFloat = 24
    let scrollingBottomInset: CGFloat = 38
    var bottomInset: CGFloat { isScrollable ? scrollingBottomInset : baseBottomInset }

    var yTickLabels: [NSTextField] = []
    var xTickLabels: [NSTextField] = []
    let yTickFont = FontSupport.monospacedDigit(size: 10.5, weight: .medium)
    let xTickFont = FontSupport.system(size: 10.5, weight: .medium)
    let tooltipView = BarTooltipView()
    var trackingArea: NSTrackingArea?
    let xAxisClipView = ChartAxisClipView(frame: .zero)

    // Native horizontal scrolling for long daily series. The Metal drawable
    // stays viewport-sized; only the transparent document width grows.
    let scrollView = ChartScrollContainer(frame: .zero)
    let scrollDocumentView = ChartScrollDocumentView(frame: .zero)
    var isSyncingScroll = false
    var lastMousePoint: CGPoint?
    var cachedPeakMilliseconds: Int64 = 0
    var lastScrollableFlag = false

    enum ScrollIntent {
        case leading
        case trailing
        case preserve
        case revealSelection
    }
    var pendingScrollIntent: ScrollIntent?

    private(set) var isScrollable = false
    private(set) var scrollOffset: CGFloat = 0
    var lockedScrollAxis: ChartScrollMetrics.ScrollAxis?
    private(set) var contentSlotWidth: CGFloat = 0
    private(set) var contentWidth: CGFloat = 0
    var geometryPlotWidth: CGFloat = 0

    struct Palette {
        var gridColor = SIMD4<Float>()
        var baseColor = SIMD4<Float>()
        var hoverBandColor = SIMD4<Float>()
        var selectedBandColor = SIMD4<Float>()
        var selectedIndicatorColor = SIMD4<Float>()
        var averageColor = SIMD4<Float>()
        var barTop = SIMD4<Float>()
        var barBottom = SIMD4<Float>()
        var peakTop = SIMD4<Float>()
        var peakBottom = SIMD4<Float>()
        var hoverTop = SIMD4<Float>()
        var hoverBottom = SIMD4<Float>()
        var selectedTop = SIMD4<Float>()
        var selectedBottom = SIMD4<Float>()

        static func make() -> Palette {
            func c(_ dark: UInt32, alpha: Float = 1.0) -> SIMD4<Float> {
                Theme.simdColor(hex: dark, alpha: alpha)
            }
            var p = Palette()
            p.gridColor = c(0x30303A)
            p.baseColor = c(0x4A4A56)
            p.hoverBandColor = c(0x2E2A44, alpha: 0.28)
            p.selectedBandColor = c(0x352D58, alpha: 0.36)
            p.selectedIndicatorColor = c(0x9C8CFF)
            p.averageColor = c(0xB9ABFF, alpha: 0.36)
            p.barTop = c(0x8E7EF7, alpha: 0.96)
            p.barBottom = c(0x5B43D9, alpha: 0.68)
            p.peakTop = c(0xC7B8FF)
            p.peakBottom = c(0x7A62ED, alpha: 0.85)
            p.hoverTop = c(0xA99AFF)
            p.hoverBottom = c(0x6E56E6, alpha: 0.95)
            p.selectedTop = c(0xD2C6FF)
            p.selectedBottom = c(0x8B7BF5)
            return p
        }
    }

    var palette = Palette()

    /// Lowered dark band alphas keep selection/hover emphasis distinct from data bars.
    var selectedBandAlpha: Float { palette.selectedBandColor.w }
    var hoverBandAlpha: Float { palette.hoverBandColor.w }
    var selectedIndicatorAlpha: Float { palette.selectedIndicatorColor.w }

    var drawCount = 0
    var lastBarInstanceCount = 0
    private(set) var redrawRequestCount = 0
    private(set) var skippedBusyFrameCount = 0
    var pendingBusyRetry = false
    var hasPendingRedraw: Bool { needsDrawWhenVisible || pendingBusyRetry }
    var hasPendingBusyRetry: Bool { pendingBusyRetry }

    var usesNativeScrollContainer: Bool { !scrollView.isHidden && scrollView.hasHorizontalScroller }
    var usesGraphiteScroller: Bool { scrollView.horizontalScroller is GraphiteHorizontalScroller }
    var tooltipFrame: CGRect { tooltipView.frame }
    var isTooltipHidden: Bool { tooltipView.isHidden }
    var xTickLabelTexts: [String] { xTickLabels.map(\.stringValue) }
    var scrollDocumentWidth: CGFloat { scrollDocumentView.frame.width }
    var scrollClipView: NSClipView { scrollView.contentView }
    /// Test seam to deterministically simulate all ring slots being GPU-owned.
    var forceBusyFrameForTesting: (() -> Bool)?
    var onHoverChanged: ((Int?) -> Void)?
    var onSelectBucket: ((Int?) -> Void)?
    var selectionEnabled: Bool { granularity == .day && !series.isEmpty }

    // On-demand display-link driven transition state. Never active at rest.
    private(set) var activeTransition: MetalBarTransition?
    var transitionLink: CADisplayLink?
    var hasAppliedUpdate = false
    var reduceMotionProvider: () -> Bool = {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    var animationsEnabledForTesting: Bool?

    var plotRect: CGRect {
        CGRect(
            x: leftInset,
            y: topInset,
            width: max(0, bounds.width - leftInset - rightInset),
            height: max(0, bounds.height - topInset - bottomInset)
        )
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        let engine = MetalChartEngine.shared
        let device = engine?.device
        self.engine = engine
        self.mtkView = MTKView(frame: .zero, device: device)
        self.rectRing = device.flatMap { MetalChartBufferRing(device: $0) }
        self.barRing = device.flatMap { MetalChartBufferRing(device: $0) }
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        let engine = MetalChartEngine.shared
        let device = engine?.device
        self.engine = engine
        self.mtkView = MTKView(frame: .zero, device: device)
        self.rectRing = device.flatMap { MetalChartBufferRing(device: $0) }
        self.barRing = device.flatMap { MetalChartBufferRing(device: $0) }
        super.init(coder: coder)
        setup()
    }

    func setup() {
        wantsLayer = true
        setLayerBackground(Theme.canvas)

        mtkView.delegate = self
        mtkView.isPaused = true
        mtkView.enableSetNeedsDisplay = true
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.framebufferOnly = true
        mtkView.sampleCount = 1
        mtkView.autoResizeDrawable = true
        refreshChartAppearance()
        mtkView.layer?.isOpaque = true
        mtkView.wantsLayer = true
        mtkView.autoresizingMask = []

        addSubview(mtkView)

        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        // Keep the graphite horizontal indicator visible whenever the daily
        // series overflows so it is clear all days are reachable by scrolling.
        scrollView.autohidesScrollers = false
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .none
        scrollView.contentView.drawsBackground = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.documentView = scrollDocumentView
        scrollView.isHidden = true
        scrollView.wantsLayer = true
        scrollView.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(scrollView)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clipViewBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        xAxisClipView.isHidden = false
        addSubview(xAxisClipView)

        tooltipView.isHidden = true
        addSubview(tooltipView)

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Listening chart")
        focusRingType = .default
    }

    override var acceptsFirstResponder: Bool { true }

    func refreshAppearance() {
        refreshChartAppearance()
        requestRedraw()
    }

    func refreshChartAppearance() {
        if layer != nil { setLayerBackground(Theme.canvas) }
        palette = Palette.make()
        let canvas = Theme.simdColor(Theme.canvas)
        mtkView.clearColor = MTLClearColor(
            red: Double(canvas.x),
            green: Double(canvas.y),
            blue: Double(canvas.z),
            alpha: 1.0
        )
        for label in yTickLabels { label.textColor = Theme.textTertiary }
        for label in xTickLabels { label.textColor = Theme.textTertiary }
        tooltipView.refreshAppearance()
        mtkView.setNeedsDisplay(mtkView.bounds)
    }

    override func layout() {
        super.layout()
        if mtkView.frame != bounds {
            mtkView.frame = bounds
        }
        let size = bounds.size
        guard size != cachedLayoutSize else { return }
        cachedLayoutSize = size
        syncScrollGeometry()
        layoutAxisLabels()
        positionTooltip()
        if size.width > 0, size.height > 0 {
            requestRedraw()
        }
    }

    func requestRedraw() {
        guard window != nil, !isHiddenOrHasHiddenAncestor else {
            needsDrawWhenVisible = true
            redrawScheduled = false
            return
        }
        needsDrawWhenVisible = false
        guard !redrawScheduled else { return }
        redrawScheduled = true
        redrawRequestCount += 1
        mtkView.setNeedsDisplay(mtkView.bounds)
    }

    func scheduleBusyRetry() {
        skippedBusyFrameCount += 1
        pendingBusyRetry = true
        guard window != nil, !isHiddenOrHasHiddenAncestor else {
            needsDrawWhenVisible = true
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingBusyRetry else { return }
            self.pendingBusyRetry = false
            self.requestRedraw()
        }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        if needsDrawWhenVisible {
            requestRedraw()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, needsDrawWhenVisible {
            requestRedraw()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // AppKit keeps .inVisibleRect in sync while scrolling.
        guard trackingArea == nil else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func update(
        series: [ChartBucket],
        range: TimeRange,
        granularity: ChartGranularity,
        selectedArtist: String?,
        dailyAverage: Double,
        yAxisUpperBound: Double
    ) {
        let now = CACurrentMediaTime()
        let previousSeries = self.series
        let previousBound = self.yAxisUpperBound
        let bound = max(yAxisUpperBound, 10)
        let seriesChanged = previousSeries != series || self.range != range || self.granularity != granularity
        let boundChanged = previousBound != bound
        let axisChanged = seriesChanged || boundChanged
        let inputsChanged = axisChanged
            || self.selectedArtist != selectedArtist
            || self.dailyAverage != dailyAverage
        let hadAppliedUpdate = hasAppliedUpdate
        let hadActiveTransition = activeTransition != nil
        let previousHoveredIndex = hoveredIndex
        let hoverWasActive = hoveredIndex != nil || !tooltipView.isHidden

        let keys = series.map(\.key)
        let previousKeys = previousSeries.map(\.key)
        let seriesIdentityChanged = previousKeys != keys
            || self.range != range
            || self.granularity != granularity
        let targetMilliseconds = series.map { Double($0.milliseconds) }
        var presentedAverageMilliseconds: Double
        var fromMilliseconds: [Double]
        if let activeTransition {
            let sample = activeTransition.sample(at: now)
            presentedAverageMilliseconds = sample.averageMilliseconds
            if activeTransition.keys == keys {
                fromMilliseconds = sample.milliseconds
            } else {
                var presentedByKey: [String: Double] = [:]
                presentedByKey.reserveCapacity(activeTransition.keys.count)
                for (key, value) in zip(activeTransition.keys, sample.milliseconds) {
                    presentedByKey[key] = value
                }
                fromMilliseconds = keys.map { presentedByKey[$0] ?? 0 }
            }
        } else {
            presentedAverageMilliseconds = self.dailyAverage * 60_000
            if previousSeries.count == series.count,
               zip(previousSeries, series).allSatisfy({ $0.key == $1.key }) {
                fromMilliseconds = previousSeries.map { Double($0.milliseconds) }
            } else {
                var presentedByKey: [String: Double] = [:]
                presentedByKey.reserveCapacity(previousSeries.count)
                for point in previousSeries {
                    presentedByKey[point.key] = Double(point.milliseconds)
                }
                fromMilliseconds = keys.map { presentedByKey[$0] ?? 0 }
            }
        }

        self.series = series
        self.range = range
        self.granularity = granularity
        self.selectedArtist = selectedArtist
        self.dailyAverage = dailyAverage
        self.yAxisUpperBound = bound
        self.hoveredIndex = nil
        tooltipView.isHidden = true
        if previousHoveredIndex != nil {
            onHoverChanged?(nil)
        }
        // Preserve day selection by key only when the same date key set remains
        // (for example a value-only filter refresh). Any range, granularity or
        // bucket-set change clears first: the controller explicitly re-applies
        // a valid selection after update via setSelectedKey/setSelectedIndex,
        // so a range switch can never revive or auto-scroll to a stale day.
        if !seriesIdentityChanged, granularity == .day, let existingKey = selectedKey,
           let matched = series.firstIndex(where: { $0.key == existingKey }) {
            selectedIndex = matched
        } else {
            selectedIndex = nil
            selectedKey = nil
        }
        cachedPeakMilliseconds = series.map(\.milliseconds).max() ?? 0
        // Range/series identity changes choose a sensible scroll position:
        // reveal the kept selection, otherwise latest date at the trailing end.
        // Value-only updates (artist filter) leave the scroll window untouched.
        if seriesIdentityChanged {
            pendingScrollIntent = selectedIndex != nil ? .revealSelection : .trailing
        }
        setAccessibilityHelp(
            granularity == .day
                ? "Daily listening chart. Click a bar or use left and right arrow keys to open day details. Scroll horizontally to browse dates. Press Escape to clear."
                : "Aggregated \(granularity.noun) listening chart. Switch to a daily range to inspect individual days."
        )
        updateAccessibilityValue()
        window?.invalidateCursorRects(for: self)
        syncScrollGeometry()
        if axisChanged || !hadAppliedUpdate {
            rebuildAxisLabels()
        }
        layoutAxisLabels()
        positionTooltip()

        let targetAverageMilliseconds = max(0, dailyAverage) * 60_000
        let unchanged = fromMilliseconds == targetMilliseconds
            && presentedAverageMilliseconds == targetAverageMilliseconds
        let canAnimate = inputsChanged && shouldAnimateTransitions && hadAppliedUpdate && !unchanged
        hasAppliedUpdate = true

        if canAnimate {
            activeTransition = MetalBarTransition(
                keys: keys,
                fromMilliseconds: fromMilliseconds,
                toMilliseconds: targetMilliseconds,
                fromAverageMilliseconds: presentedAverageMilliseconds,
                toAverageMilliseconds: targetAverageMilliseconds,
                startTime: now
            )
            startTransitionLinkIfNeeded()
        } else if activeTransition != nil && !inputsChanged && shouldAnimateTransitions {
            // An identical update must not restart or cancel an in-flight transition.
        } else {
            settleTransition()
        }

        if inputsChanged || !hadAppliedUpdate {
            Motion.pulse(mtkView, from: Motion.contentFadeFrom, duration: Motion.quick, key: "chartRefresh", reduceMotion: reduceMotionProvider())
        }
        if inputsChanged || hoverWasActive || !hadAppliedUpdate || canAnimate || hadActiveTransition {
            requestRedraw()
        }
    }

    /// Whether a transient transition is currently running.
    var hasActiveTransition: Bool { activeTransition != nil }

    /// Whether the transient frame driver is scheduled. Must be false at rest.
    var isTransitionLinkActive: Bool { transitionLink != nil }

    /// Displayed bar values (milliseconds) at a given media time, aligned to `series`.
    func displayedBarMilliseconds(at time: TimeInterval) -> [Double] {
        if let activeTransition {
            return activeTransition.sample(at: time).milliseconds
        }
        return series.map { Double($0.milliseconds) }
    }

    /// Displayed average reference line in milliseconds at a given media time.
    func displayedAverageMilliseconds(at time: TimeInterval) -> Double {
        if let activeTransition {
            return activeTransition.sample(at: time).averageMilliseconds
        }
        return dailyAverage * 60_000
    }

    /// Advances the active transition for a frame timestamp. Ends exactly at the endpoint.
    func advanceTransition(to time: TimeInterval) {
        guard let activeTransition else { return }
        if reduceMotionProvider() || activeTransition.isFinished(at: time) {
            settleTransition()
        }
        requestRedraw()
    }

    func revealImportedSeries() {
        guard shouldAnimateTransitions, !series.isEmpty else {
            settleTransition()
            requestRedraw()
            return
        }
        activeTransition = MetalBarTransition(
            keys: series.map(\.key), fromMilliseconds: Array(repeating: 0, count: series.count),
            toMilliseconds: series.map { Double($0.milliseconds) },
            fromAverageMilliseconds: 0, toAverageMilliseconds: max(0, dailyAverage) * 60_000,
            startTime: CACurrentMediaTime(), duration: 0.65, staggerFraction: 0.35
        )
        startTransitionLinkIfNeeded()
        requestRedraw()
    }

    /// Ends any in-flight transition immediately and shows exact destination data.
    func settleTransition() {
        transitionLink?.invalidate()
        transitionLink = nil
        activeTransition = nil
    }

    // MARK: - Horizontal Scrolling (native NSScrollView above viewport-sized Metal)

    /// Current maximum horizontal scroll offset for the active series/layout.
    var maxScrollOffset: CGFloat {
        ChartScrollMetrics.maxOffset(bucketCount: series.count, plotWidth: geometryPlotWidth)
    }

    /// Programmatically shows the native overlay scroller (preview capture/tests).
    func flashScrollIndicator() {
        guard isScrollable else { return }
        scrollView.flashScrollers()
    }

    /// Programmatically scrolls (clamped) and keeps labels/tooltip/GPU in sync.
    func setScrollOffset(_ offset: CGFloat, redraw: Bool = true) {
        guard geometryPlotWidth > 0 else { return }
        applyScrollOffset(offset, redraw: redraw)
    }

    func syncScrollGeometry(explicitIntent: ScrollIntent? = nil) {
        let rect = plotRect
        let plotWidth = rect.width
        let count = series.count
        let previousScrollable = isScrollable
        let previousOffset = scrollOffset
        let newScrollable = ChartScrollMetrics.isScrollable(bucketCount: count, plotWidth: plotWidth)
        let newSlot = ChartScrollMetrics.slotWidth(bucketCount: count, plotWidth: plotWidth)
        let newContent = ChartScrollMetrics.contentWidth(bucketCount: count, plotWidth: plotWidth)
        let intent = explicitIntent ?? pendingScrollIntent

        geometryPlotWidth = plotWidth
        isScrollable = newScrollable
        contentSlotWidth = newSlot
        contentWidth = newContent

        guard plotWidth > 0, rect.height > 0 else {
            scrollView.isHidden = true
            scrollView.hasHorizontalScroller = false
            if let explicitIntent {
                pendingScrollIntent = explicitIntent
            }
            updateScrollAccessibilityIfNeeded()
            return
        }
        pendingScrollIntent = nil

        if newScrollable {
            scrollView.isHidden = false
            if !scrollView.hasHorizontalScroller {
                scrollView.hasHorizontalScroller = true
            }
            if !(scrollView.horizontalScroller is GraphiteHorizontalScroller) {
                let scroller = GraphiteHorizontalScroller(frame: .zero)
                scroller.controlSize = .small
                scrollView.horizontalScroller = scroller
            }
            // The scroll view spans the chart body + label gutter so the native
            // overlay scroller sits cleanly below the date labels instead of
            // painting over the baseline.
            let updatedRect = plotRect
            let frame = CGRect(
                x: updatedRect.minX,
                y: updatedRect.minY,
                width: updatedRect.width,
                height: max(1, bounds.height - updatedRect.minY)
            )
            if scrollView.frame != frame {
                scrollView.frame = frame
            }
            // Frame changes during tiling can reset scroller visibility.
            if !scrollView.hasHorizontalScroller {
                scrollView.hasHorizontalScroller = true
            }
            let docFrame = CGRect(x: 0, y: 0, width: newContent, height: max(1, frame.height))
            if scrollDocumentView.frame != docFrame {
                scrollDocumentView.frame = docFrame
            }
        } else {
            scrollView.isHidden = true
            if scrollView.hasHorizontalScroller {
                scrollView.hasHorizontalScroller = false
            }
        }

        let target: CGFloat
        if let intent {
            switch intent {
            case .leading:
                target = 0
            case .trailing:
                target = newScrollable
                    ? ChartScrollMetrics.maxOffset(bucketCount: count, plotWidth: plotWidth)
                    : 0
            case .preserve:
                target = previousOffset
            case .revealSelection:
                if let selectedIndex {
                    target = ChartScrollMetrics.revealOffset(
                        forBucket: selectedIndex,
                        currentOffset: previousOffset,
                        bucketCount: count,
                        plotWidth: plotWidth
                    )
                } else {
                    target = newScrollable
                        ? ChartScrollMetrics.maxOffset(bucketCount: count, plotWidth: plotWidth)
                        : 0
                }
            }
        } else if !newScrollable {
            target = 0
        } else if !previousScrollable {
            // Resize from a fit layout into overflow: keep the latest dates in
            // view, matching the default trailing anchor.
            target = ChartScrollMetrics.maxOffset(bucketCount: count, plotWidth: plotWidth)
        } else {
            // Pure resize while scrollable: fixed slot width preserves the
            // same leading date; only clamp if the viewport grew.
            target = previousOffset
        }
        applyScrollOffset(target, redraw: false)
        updateScrollAccessibilityIfNeeded()
    }

    func applyScrollOffset(_ target: CGFloat, redraw: Bool) {
        let clamped = ChartScrollMetrics.clampedOffset(
            target,
            bucketCount: series.count,
            plotWidth: geometryPlotWidth
        )
        let changed = abs(clamped - scrollOffset) > 0.001
        scrollOffset = clamped
        if isScrollable {
            let clip = scrollView.contentView
            if abs(clip.bounds.origin.x - clamped) > 0.001 {
                isSyncingScroll = true
                clip.setBoundsOrigin(NSPoint(x: clamped, y: 0))
                scrollView.reflectScrolledClipView(clip)
                isSyncingScroll = false
            }
        }
        guard changed else { return }
        refreshHoverAfterScroll()
        layoutAxisLabels()
        positionTooltip()
        if redraw {
            requestRedraw()
        }
    }

    @objc func clipViewBoundsDidChange(_ notification: Notification) {
        guard !isSyncingScroll, isScrollable else { return }
        let originX = scrollView.contentView.bounds.origin.x
        applyScrollOffset(originX, redraw: true)
    }

    override func scrollWheel(with event: NSEvent) {
        guard isScrollable else {
            lockedScrollAxis = nil
            super.scrollWheel(with: event)
            return
        }
        let phase = event.phase
        let momentum = event.momentumPhase
        let isGestureEnd = phase == .ended || phase == .cancelled || momentum == .ended || momentum == .cancelled
        if phase == .began {
            lockedScrollAxis = nil
        }

        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let hasPrecise = event.hasPreciseScrollingDeltas
        let shifted = event.modifierFlags.contains(.shift)

        if !hasPrecise {
            // Discrete mouse wheels have no gesture phases; evaluate per notch.
            lockedScrollAxis = nil
            if let delta = ChartScrollMetrics.horizontalWheelDelta(
                dx: dx, dy: dy, hasPreciseDeltas: false, shifted: shifted
            ) {
                setScrollOffset(scrollOffset - delta, redraw: true)
                return
            }
            super.scrollWheel(with: event)
            return
        }

        guard dx != 0 || dy != 0 else {
            if isGestureEnd { lockedScrollAxis = nil }
            return
        }

        if lockedScrollAxis == nil {
            lockedScrollAxis = ChartScrollMetrics.lockedAxis(
                dx: dx,
                dy: dy,
                hasPreciseDeltas: true,
                shifted: shifted
            )
        }

        switch lockedScrollAxis {
        case .horizontal:
            let rawDelta = (shifted && abs(dy) > abs(dx)) ? dy : dx
            if rawDelta != 0 {
                // Apply directly instead of forwarding to the nested NSScrollView,
                // and swallow opposing vertical drift while locked horizontally.
                setScrollOffset(scrollOffset - rawDelta, redraw: true)
            }
            if isGestureEnd { lockedScrollAxis = nil }
            return
        case .vertical:
            super.scrollWheel(with: event)
            if isGestureEnd { lockedScrollAxis = nil }
            return
        case nil:
            // Below axis-lock deadzone; wait for clear direction without jerking.
            if isGestureEnd { lockedScrollAxis = nil }
            return
        }
    }

    func updateScrollAccessibilityIfNeeded() {
        guard isScrollable != lastScrollableFlag else { return }
        lastScrollableFlag = isScrollable
        if isScrollable {
            let earlier = NSAccessibilityCustomAction(name: "Scroll to earlier dates", target: self, selector: #selector(accessibilityScrollEarlier))
            let later = NSAccessibilityCustomAction(name: "Scroll to later dates", target: self, selector: #selector(accessibilityScrollLater))
            setAccessibilityCustomActions([earlier, later])
        } else {
            setAccessibilityCustomActions(nil)
        }
    }

    @objc func accessibilityScrollEarlier() -> Bool {
        guard isScrollable else { return false }
        let step = max(contentSlotWidth, geometryPlotWidth * 0.6)
        setScrollOffset(scrollOffset - step, redraw: true)
        return true
    }

    @objc func accessibilityScrollLater() -> Bool {
        guard isScrollable else { return false }
        let step = max(contentSlotWidth, geometryPlotWidth * 0.6)
        setScrollOffset(scrollOffset + step, redraw: true)
        return true
    }

    var shouldAnimateTransitions: Bool {
        guard !reduceMotionProvider() else { return false }
        if let animationsEnabledForTesting { return animationsEnabledForTesting }
        guard window != nil, !isHiddenOrHasHiddenAncestor else { return false }
        return true
    }

    func startTransitionLinkIfNeeded() {
        guard transitionLink == nil else { return }
        let link = mtkView.displayLink(target: self, selector: #selector(transitionTick(_:)))
        link.add(to: .main, forMode: .common)
        transitionLink = link
    }

    @objc func transitionTick(_ link: CADisplayLink) {
        advanceTransition(to: CACurrentMediaTime())
    }

    override func viewDidHide() {
        super.viewDidHide()
        if activeTransition != nil {
            settleTransition()
            requestRedraw()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, activeTransition != nil {
            settleTransition()
            requestRedraw()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    func updateAccessibilityValue() {
        guard !series.isEmpty else {
            setAccessibilityValue("No data")
            return
        }
        let total = series.reduce(Int64(0)) { $0 + max(0, $1.milliseconds) }
        let totalText = FormatSupport.formatDuration(milliseconds: total)
        let unit = granularity.noun
        if let selectedIndex, series.indices.contains(selectedIndex) {
            let bucket = series[selectedIndex]
            let duration = FormatSupport.formatDuration(milliseconds: bucket.milliseconds)
            setAccessibilityValue("Selected \(bucket.tooltipLabel), \(duration). Total \(totalText) across \(series.count) \(unit)s.")
        } else {
            setAccessibilityValue("\(series.count) \(unit)s, total \(totalText). Use left and right arrow keys to select a day.")
        }
    }

    /// Programmatic hover setter (used by automated verification & keyboard accessibility if needed).
    func setHoveredIndex(_ index: Int?) {
        let clamped: Int? = {
            guard let index, index >= 0, index < series.count else { return nil }
            return index
        }()
        guard clamped != hoveredIndex else { return }
        hoveredIndex = clamped
        updateTooltipContent()
        positionTooltip()
        requestRedraw()
        onHoverChanged?(clamped)
    }

    /// Programmatic selection setter for daily bars only. Independent from hover.
    func setSelectedIndex(_ index: Int?, notify: Bool = true) {
        let resolved: Int?
        if granularity == .day, let index, index >= 0, index < series.count {
            resolved = index
        } else {
            resolved = nil
        }
        let resolvedKey = resolved.map { series[$0].key }
        guard resolved != selectedIndex || resolvedKey != selectedKey else { return }
        selectedIndex = resolved
        selectedKey = resolvedKey
        if let resolved {
            if geometryPlotWidth > 0 {
                let target = ChartScrollMetrics.revealOffset(
                    forBucket: resolved,
                    currentOffset: scrollOffset,
                    bucketCount: series.count,
                    plotWidth: geometryPlotWidth
                )
                if abs(target - scrollOffset) > 0.001 {
                    applyScrollOffset(target, redraw: false)
                }
            } else {
                pendingScrollIntent = .revealSelection
            }
        }
        updateAccessibilityValue()
        requestRedraw()
        if notify {
            onSelectBucket?(resolved)
        }
    }

    func setSelectedKey(_ key: String?, notify: Bool = true) {
        guard granularity == .day, let key,
              let idx = series.firstIndex(where: { $0.key == key }) else {
            setSelectedIndex(nil, notify: notify)
            return
        }
        setSelectedIndex(idx, notify: notify)
    }

    /// Forces one synchronous Metal draw frame if needed during verification.
    func redrawNow() {
        needsDrawWhenVisible = false
        redrawScheduled = false
        pendingBusyRetry = false
        mtkView.draw()
    }

    // MARK: - Pointer Hit Testing & Keyboard Navigation

    var suspendHover = false

    override func mouseMoved(with event: NSEvent) {
        guard !suspendHover else { return }
        let pt = convert(event.locationInWindow, from: nil)
        lastMousePoint = pt
        let hit = hitTestBarIndex(at: pt)
        setHoveredIndex(hit)
    }

    override func mouseExited(with event: NSEvent) {
        lastMousePoint = nil
        setHoveredIndex(nil)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard granularity == .day else {
            // Never map monthly or yearly bars to a fake day.
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        lastMousePoint = pt
        guard let hit = hitTestBarIndex(at: pt) else { return }
        if selectedIndex == hit {
            setSelectedIndex(nil, notify: true)
        } else {
            setSelectedIndex(hit, notify: true)
        }
    }

    override func keyDown(with event: NSEvent) {
        guard granularity == .day, !series.isEmpty else {
            super.keyDown(with: event)
            return
        }
        let blocked: NSEvent.ModifierFlags = [.command, .option, .control]
        guard event.modifierFlags.intersection(blocked).isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 123: // Left arrow
            let next = selectedIndex.map { max(0, $0 - 1) } ?? (series.count - 1)
            setSelectedIndex(next, notify: true)
        case 124: // Right arrow
            let next = selectedIndex.map { min(series.count - 1, $0 + 1) } ?? (series.count - 1)
            setSelectedIndex(next, notify: true)
        case 36, 49: // Return / Space
            if selectedIndex == nil {
                if let hoveredIndex {
                    setSelectedIndex(hoveredIndex, notify: true)
                } else {
                    setSelectedIndex(series.count - 1, notify: true)
                }
            }
        case 53: // Escape clears selected day first
            if selectedIndex != nil {
                setSelectedIndex(nil, notify: true)
            } else {
                super.keyDown(with: event)
            }
        default:
            super.keyDown(with: event)
        }
    }

    override func resetCursorRects() {
        if granularity == .day && !series.isEmpty {
            addCursorRect(plotRect, cursor: .pointingHand)
        }
    }

    func hitTestBarIndex(at point: CGPoint) -> Int? {
        let rect = plotRect
        guard !series.isEmpty,
              rect.width > 0,
              point.x >= rect.minX,
              point.x <= rect.maxX,
              point.y >= rect.minY,
              point.y <= rect.maxY else {
            return nil
        }
        let slot = contentSlotWidth > 0 ? contentSlotWidth : rect.width / CGFloat(series.count)
        let totalWidth = CGFloat(series.count) * slot
        return Self.bucketIndex(
            atX: point.x,
            minX: rect.minX - scrollOffset,
            width: totalWidth,
            count: series.count
        )
    }

    /// Re-maps hover to the pointer after the content scrolls beneath it.
    func refreshHoverAfterScroll() {
        guard !suspendHover else {
            if hoveredIndex != nil {
                hoveredIndex = nil
                tooltipView.isHidden = true
                onHoverChanged?(nil)
            }
            return
        }
        guard let pt = lastMousePoint else {
            // Programmatic hover (previews/tests) stays pinned to its bucket;
            // it only hides if that bucket scrolls out of the viewport.
            updateTooltipContent()
            positionTooltip()
            return
        }
        let hit = hitTestBarIndex(at: pt)
        if hit != hoveredIndex {
            hoveredIndex = hit
            updateTooltipContent()
            onHoverChanged?(hit)
        } else {
            updateTooltipContent()
        }
        positionTooltip()
    }

    /// Maps a horizontal plot coordinate to the hovered bucket slot.
    static func bucketIndex(atX x: CGFloat, minX: CGFloat, width: CGFloat, count: Int) -> Int? {
        guard count > 0, width > 0, x >= minX, x <= minX + width else { return nil }
        let step = width / CGFloat(count)
        let idx = Int((x - minX) / step)
        return max(0, min(count - 1, idx))
    }
}
