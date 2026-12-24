import AppKit
import Metal
import MetalKit
import QuartzCore
import simd

/// On-demand Metal GPU daily bar chart with native AppKit axis labels and crisp hover tooltip.
final class MetalBarChartView: NSView, MTKViewDelegate, AppearanceRefreshable {
    let mtkView: MTKView
    private let engine: MetalChartEngine?

    private let rectRing: MetalChartBufferRing?
    private let barRing: MetalChartBufferRing?
    private var reusableRects: [RectInstance] = []
    private var reusableBars: [BarInstance] = []

    private var cachedYTicks: [Double] = []
    private var cachedXIndices: [Int] = []
    private var cachedLayoutSize: CGSize = .zero
    private var needsDrawWhenVisible = false
    private var redrawScheduled = false

    private var series: [ChartBucket] = []
    private var range: TimeRange = .days30
    private var granularity: ChartGranularity = .day
    private var selectedArtist: String?
    private var dailyAverage: Double = 0
    private var yAxisUpperBound: Double = 100
    private(set) var hoveredIndex: Int?
    private(set) var selectedIndex: Int?
    private(set) var selectedKey: String?

    // Plot insets inside the chart view (reserves clean margins for native crisp axis labels).
    private let leftInset: CGFloat = 42
    private let rightInset: CGFloat = 12
    private let topInset: CGFloat = 12
    private let bottomInset: CGFloat = 24

    private var yTickLabels: [NSTextField] = []
    private var xTickLabels: [NSTextField] = []
    private let yTickFont = FontSupport.monospacedDigit(size: 10.5, weight: .medium)
    private let xTickFont = FontSupport.system(size: 10.5, weight: .medium)
    private let tooltipView = BarTooltipView()
    private var trackingArea: NSTrackingArea?

    private struct Palette {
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

        static func make(appearance: NSAppearance) -> Palette {
            let isDark = AppearanceSupport.isDark(appearance)
            func c(_ light: UInt32, _ dark: UInt32, alpha: Float = 1.0) -> SIMD4<Float> {
                Theme.simdColor(hex: isDark ? dark : light, alpha: alpha)
            }
            var p = Palette()
            p.gridColor = c(0xECEAE3, 0x30303A)
            p.baseColor = c(0xD8D5CC, 0x4A4A56)
            p.hoverBandColor = c(0xEFEBFF, 0x2E2A44, alpha: 0.72)
            p.selectedBandColor = c(0xE4DCFF, 0x352D58, alpha: 0.88)
            p.selectedIndicatorColor = c(0x5B3FD9, 0x9C8CFF)
            p.averageColor = c(0x4A2FC0, 0xB9ABFF, alpha: 0.36)
            p.barTop = c(0x5B3FD9, 0x8E7EF7, alpha: 0.96)
            p.barBottom = c(0x9B8CFA, 0x5B43D9, alpha: 0.68)
            p.peakTop = c(0x4528BF, 0xC7B8FF)
            p.peakBottom = c(0x7A62ED, 0x7A62ED, alpha: 0.85)
            p.hoverTop = c(0x4A2FC0, 0xA99AFF)
            p.hoverBottom = c(0x6E56E6, 0x6E56E6, alpha: 0.95)
            p.selectedTop = c(0x3D1FB8, 0xD2C6FF)
            p.selectedBottom = c(0x5B3FD9, 0x8B7BF5)
            return p
        }
    }

    private var palette = Palette()

    private(set) var drawCount = 0
    private(set) var lastBarInstanceCount = 0
    private(set) var redrawRequestCount = 0
    private(set) var skippedBusyFrameCount = 0
    private var pendingBusyRetry = false
    var hasPendingRedraw: Bool { needsDrawWhenVisible || pendingBusyRetry }
    var hasPendingBusyRetry: Bool { pendingBusyRetry }
    /// Test seam to deterministically simulate all ring slots being GPU-owned.
    var forceBusyFrameForTesting: (() -> Bool)?
    var onHoverChanged: ((Int?) -> Void)?
    var onSelectBucket: ((Int?) -> Void)?
    var selectionEnabled: Bool { granularity == .day && !series.isEmpty }

    // On-demand display-link driven transition state. Never active at rest.
    private(set) var activeTransition: MetalBarTransition?
    private var transitionLink: CADisplayLink?
    private var hasAppliedUpdate = false
    var reduceMotionProvider: () -> Bool = {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    var animationsEnabledForTesting: Bool?

    private var plotRect: CGRect {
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

    private func setup() {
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

    private func refreshChartAppearance() {
        if layer != nil { setLayerBackground(Theme.canvas) }
        let appearance = effectiveAppearance
        palette = Palette.make(appearance: appearance)
        let canvas = Theme.simdColor(Theme.canvas, appearance: appearance)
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
        layoutAxisLabels()
        positionTooltip()
        if size.width > 0, size.height > 0 {
            requestRedraw()
        }
    }

    private func requestRedraw() {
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

    private func scheduleBusyRetry() {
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
        // Preserve day selection by key when still in a daily series; clear on
        // monthly/yearly granularity so no false day mapping ever exists.
        if granularity == .day, let existingKey = selectedKey,
           let matched = series.firstIndex(where: { $0.key == existingKey }) {
            selectedIndex = matched
        } else {
            selectedIndex = nil
            selectedKey = nil
        }
        setAccessibilityHelp(
            granularity == .day
                ? "Daily listening chart. Click a bar or use left and right arrow keys to open day details. Press Escape to clear."
                : "Aggregated \(granularity.noun) listening chart. Switch to a daily range to inspect individual days."
        )
        updateAccessibilityValue()
        window?.invalidateCursorRects(for: self)
        if axisChanged || !hadAppliedUpdate {
            rebuildAxisLabels()
            layoutAxisLabels()
        }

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

    /// Ends any in-flight transition immediately and shows exact destination data.
    func settleTransition() {
        transitionLink?.invalidate()
        transitionLink = nil
        activeTransition = nil
    }

    private var shouldAnimateTransitions: Bool {
        guard !reduceMotionProvider() else { return false }
        if let animationsEnabledForTesting { return animationsEnabledForTesting }
        guard window != nil, !isHiddenOrHasHiddenAncestor else { return false }
        return true
    }

    private func startTransitionLinkIfNeeded() {
        guard transitionLink == nil else { return }
        let link = mtkView.displayLink(target: self, selector: #selector(transitionTick(_:)))
        link.add(to: .main, forMode: .common)
        transitionLink = link
    }

    @objc private func transitionTick(_ link: CADisplayLink) {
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

    private func updateAccessibilityValue() {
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
        let hit = hitTestBarIndex(at: pt)
        setHoveredIndex(hit)
    }

    override func mouseExited(with event: NSEvent) {
        setHoveredIndex(nil)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard granularity == .day else {
            // Never map monthly or yearly bars to a fake day.
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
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

    private func hitTestBarIndex(at point: CGPoint) -> Int? {
        let rect = plotRect
        guard !series.isEmpty,
              rect.width > 0,
              point.x >= rect.minX,
              point.x <= rect.maxX,
              point.y >= rect.minY,
              point.y <= rect.maxY else {
            return nil
        }
        return Self.bucketIndex(
            atX: point.x,
            minX: rect.minX,
            width: rect.width,
            count: series.count
        )
    }

    /// Maps a horizontal plot coordinate to the hovered bucket slot.
    static func bucketIndex(atX x: CGFloat, minX: CGFloat, width: CGFloat, count: Int) -> Int? {
        guard count > 0, width > 0, x >= minX, x <= minX + width else { return nil }
        let step = width / CGFloat(count)
        let idx = Int((x - minX) / step)
        return max(0, min(count - 1, idx))
    }

    // MARK: - Native Crisp Axis Labels

    private func yTickValues() -> [Double] {
        let maxV = yAxisUpperBound
        let desiredSteps = 4
        let rawStep = maxV / Double(desiredSteps)
        let niceStep: Double
        if rawStep <= 10 {
            niceStep = 10
        } else if rawStep <= 20 {
            niceStep = 20
        } else if rawStep <= 25 {
            niceStep = 25
        } else if rawStep <= 40 {
            niceStep = 40
        } else if rawStep <= 65 {
            niceStep = 50
        } else {
            niceStep = (rawStep / 50.0).rounded(.up) * 50.0
        }
        var ticks: [Double] = [0]
        var cur = niceStep
        while cur <= maxV + 0.01 {
            ticks.append(cur)
            cur += niceStep
        }
        return ticks
    }

    private func xTickIndices() -> [Int] {
        guard !series.isEmpty else { return [] }
        if granularity == .day {
            switch range {
            case .days7:
                return Array(0..<series.count)
            case .days30:
                return uniqueIndices([0, 5, 11, 17, 23, series.count - 1])
            case .days90:
                return uniqueIndices([0, 18, 36, 54, 72, series.count - 1])
            case .allTime:
                return evenlySpacedIndices(target: 6)
            }
        }
        return evenlySpacedIndices(target: 6)
    }

    private func evenlySpacedIndices(target: Int) -> [Int] {
        let count = series.count
        guard count > 0 else { return [] }
        guard count > target, target > 1 else { return Array(0..<count) }
        var result: [Int] = []
        for step in 0..<target {
            let idx = Int((Double(step) * Double(count - 1) / Double(target - 1)).rounded())
            result.append(idx)
        }
        return uniqueIndices(result)
    }

    private func uniqueIndices(_ indices: [Int]) -> [Int] {
        var seen = Set<Int>()
        return indices.filter { $0 >= 0 && $0 < series.count && seen.insert($0).inserted }
    }

    private func rebuildAxisLabels() {
        cachedYTicks = yTickValues()
        cachedXIndices = xTickIndices()
        let yTexts = cachedYTicks.map { tick in
            tick <= 0.5 ? "0" : "\(Int(tick.rounded()))m"
        }
        let weekdays = granularity == .day && range == .days7
        let xTexts = cachedXIndices.map { idx in
            let pt = series[idx]
            return weekdays ? pt.weekdayLabel : pt.shortLabel
        }
        syncTickLabels(&yTickLabels, texts: yTexts, font: yTickFont, alignment: .right)
        syncTickLabels(&xTickLabels, texts: xTexts, font: xTickFont, alignment: .center)
    }

    private func syncTickLabels(
        _ labels: inout [NSTextField],
        texts: [String],
        font: NSFont,
        alignment: NSTextAlignment
    ) {
        while labels.count > texts.count {
            labels.removeLast().removeFromSuperview()
        }
        while labels.count < texts.count {
            let label = NSTextField(labelWithString: "")
            label.font = font
            label.textColor = Theme.textTertiary
            label.alignment = alignment
            addSubview(label, positioned: .below, relativeTo: tooltipView)
            labels.append(label)
        }
        for (index, text) in texts.enumerated() {
            let label = labels[index]
            if label.stringValue != text {
                label.stringValue = text
                label.sizeToFit()
            }
        }
    }

    private func layoutAxisLabels() {
        let rect = plotRect
        let yTicks = cachedYTicks
        for (idx, label) in yTickLabels.enumerated() where idx < yTicks.count {
            let frac = CGFloat(yTicks[idx] / yAxisUpperBound)
            let y = rect.maxY - frac * rect.height
            let size = label.frame.size
            let frame = CGRect(
                x: max(0, leftInset - size.width - 8),
                y: y - size.height * 0.5,
                width: size.width,
                height: size.height
            )
            if label.frame != frame {
                label.frame = frame
            }
        }

        let xIndices = cachedXIndices
        guard !series.isEmpty else { return }
        let weekdays = granularity == .day && range == .days7
        let slotWidth = rect.width / CGFloat(series.count)
        for (i, label) in xTickLabels.enumerated() where i < xIndices.count {
            let dataIdx = xIndices[i]
            let centerX = rect.minX + (CGFloat(dataIdx) + 0.5) * slotWidth
            let size = label.frame.size
            let x: CGFloat
            let alignment: NSTextAlignment
            if !weekdays && i == 0 {
                x = rect.minX
                alignment = .left
            } else if !weekdays && i == xIndices.count - 1 {
                x = rect.maxX - size.width
                alignment = .right
            } else {
                x = centerX - size.width * 0.5
                alignment = .center
            }
            if label.alignment != alignment {
                label.alignment = alignment
            }
            let frame = CGRect(
                x: x,
                y: rect.maxY + 7,
                width: size.width,
                height: size.height
            )
            if label.frame != frame {
                label.frame = frame
            }
        }
    }

    // MARK: - Tooltip

    private func updateTooltipContent() {
        guard let idx = hoveredIndex, idx >= 0, idx < series.count else {
            tooltipView.isHidden = true
            return
        }
        tooltipView.configure(point: series[idx], selectedArtist: selectedArtist)
        tooltipView.isHidden = false
    }

    private func positionTooltip() {
        guard !tooltipView.isHidden,
              let idx = hoveredIndex,
              idx >= 0,
              idx < series.count else {
            return
        }
        let rect = plotRect
        guard rect.width > 0 else { return }
        let slotWidth = rect.width / CGFloat(series.count)
        let barCenterX = rect.minX + (CGFloat(idx) + 0.5) * slotWidth
        let tipSize = tooltipView.preferredSize
        let margin: CGFloat = 12
        let placeLeft = (barCenterX + margin + tipSize.width) > (bounds.width - 4)
        let originX = placeLeft
            ? max(leftInset + 4, barCenterX - margin - tipSize.width)
            : min(bounds.width - tipSize.width - 4, barCenterX + margin)
        let originY = max(4, rect.minY + 4)
        let frame = CGRect(x: originX, y: originY, width: tipSize.width, height: tipSize.height)
        if tooltipView.frame != frame {
            tooltipView.frame = frame
        }
    }

    // MARK: - MTKViewDelegate (Actual GPU Rendering)

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        requestRedraw()
    }

    private enum EncodeResult {
        case encoded(barCount: Int, rectSlot: Int?, barSlot: Int?)
        case busy
    }

    func draw(in view: MTKView) {
        redrawScheduled = false
        needsDrawWhenVisible = false
        guard let engine,
              let descriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = engine.commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return
        }

        let result = encodeBars(into: encoder, engine: engine, respectBusyTestHook: true)
        encoder.endEncoding()
        switch result {
        case .busy:
            scheduleBusyRetry()
            return
        case .encoded(let barCount, let rectSlot, let barSlot):
            pendingBusyRetry = false
            if let rectSlot {
                guard let ring = rectRing, ring.bindCompletion(to: commandBuffer, slot: rectSlot) else {
                    scheduleBusyRetry()
                    return
                }
            }
            if let barSlot {
                guard let ring = barRing, ring.bindCompletion(to: commandBuffer, slot: barSlot) else {
                    scheduleBusyRetry()
                    return
                }
            }
            commandBuffer.present(drawable)
            commandBuffer.commit()
            drawCount += 1
            lastBarInstanceCount = barCount
        }
    }

    func renderCaptureImage(scale: CGFloat = 2.0, clearColor: MTLClearColor? = nil) -> CGImage? {
        guard let engine else { return nil }
        let width = max(1, Int((bounds.width * scale).rounded()))
        let height = max(1, Int((bounds.height * scale).rounded()))
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let texture = engine.device.makeTexture(descriptor: desc) else { return nil }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = clearColor ?? mtkView.clearColor

        guard let commandBuffer = engine.commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        let result = encodeBars(into: encoder, engine: engine, respectBusyTestHook: false)
        encoder.endEncoding()
        if case .encoded(_, let rectSlot, let barSlot) = result {
            if let rectSlot {
                _ = rectRing?.bindCompletion(to: commandBuffer, slot: rectSlot)
            }
            if let barSlot {
                _ = barRing?.bindCompletion(to: commandBuffer, slot: barSlot)
            }
        }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        return MetalCaptureHelper.cgImage(from: texture)
    }

    private func encodeBars(
        into encoder: MTLRenderCommandEncoder,
        engine: MetalChartEngine,
        respectBusyTestHook: Bool
    ) -> EncodeResult {
        let vpW = Float(max(bounds.width, 1))
        let vpH = Float(max(bounds.height, 1))
        var uniforms = ChartUniforms(viewportSize: SIMD2<Float>(vpW, vpH))

        let rect = plotRect
        let yTicks = cachedYTicks.isEmpty ? yTickValues() : cachedYTicks
        let transitionSample = activeTransition?.sample(at: CACurrentMediaTime())

        // Build rect instances: gridlines, baseline, selection/hover column bands, dashed average line.
        reusableRects.removeAll(keepingCapacity: true)
        if reusableRects.capacity < yTicks.count + 5 {
            reusableRects.reserveCapacity(yTicks.count + 5)
        }

        for tick in yTicks {
            let frac = CGFloat(tick / yAxisUpperBound)
            let y = Float(rect.maxY - frac * rect.height)
            let isBase = tick <= 0.5
            reusableRects.append(RectInstance(
                rect: SIMD4<Float>(Float(rect.minX), y - 0.5, Float(rect.width), isBase ? 1.0 : 0.7),
                color: isBase ? palette.baseColor : palette.gridColor,
                params: SIMD4<Float>(0, 0, 0, 0)
            ))
        }

        let activeSelected = (granularity == .day) ? selectedIndex : nil

        // Persistent selection column band + baseline accent underline (independent from hover).
        if let sIdx = activeSelected, sIdx >= 0, sIdx < series.count, rect.width > 0 {
            let slotW = rect.width / CGFloat(series.count)
            let colX = rect.minX + CGFloat(sIdx) * slotW
            reusableRects.append(RectInstance(
                rect: SIMD4<Float>(Float(colX), Float(rect.minY), Float(slotW), Float(rect.height)),
                color: palette.selectedBandColor,
                params: SIMD4<Float>(0, 0, 4, 0)
            ))
            reusableRects.append(RectInstance(
                rect: SIMD4<Float>(Float(colX + 1), Float(rect.maxY - 1.5), Float(max(2, slotW - 2)), 2.5),
                color: palette.selectedIndicatorColor,
                params: SIMD4<Float>(0, 0, 1.25, 0)
            ))
        }

        // Hover vertical soft band behind the hovered bar (skipped only if same slot as selected).
        if let hIdx = hoveredIndex, hIdx >= 0, hIdx < series.count, hIdx != activeSelected, rect.width > 0 {
            let slotW = rect.width / CGFloat(series.count)
            let colX = rect.minX + CGFloat(hIdx) * slotW
            reusableRects.append(RectInstance(
                rect: SIMD4<Float>(Float(colX), Float(rect.minY), Float(slotW), Float(rect.height)),
                color: palette.hoverBandColor,
                params: SIMD4<Float>(0, 0, 4, 0)
            ))
        }

        // Build bar instances.
        let barCount = series.count
        reusableBars.removeAll(keepingCapacity: true)
        if reusableBars.capacity < barCount {
            reusableBars.reserveCapacity(barCount)
        }

        if barCount > 0 && rect.width > 0 && rect.height > 0 {
            let slotW = rect.width / CGFloat(barCount)
            let ratio: CGFloat
            switch granularity {
            case .month: ratio = 0.54
            case .year: ratio = 0.40
            case .day:
                switch range {
                case .days7: ratio = 0.40
                case .days30: ratio = 0.62
                case .days90, .allTime: ratio = 0.72
                }
            }
            let maxBarW: CGFloat = granularity == .day ? .greatestFiniteMagnitude : (granularity == .month ? 40 : 48)
            let barW = min(maxBarW, max(2.0, slotW * ratio))
            let topRadius: Float = (granularity == .day && range == .days90) ? 2.5 : (granularity == .day ? 4.5 : 3.5)
            let hasHover = hoveredIndex != nil
            let hasSelection = activeSelected != nil
            let peakMs = series.map(\.milliseconds).max() ?? 0

            let axisMilliseconds = yAxisUpperBound * 60_000.0
            for (idx, pt) in series.enumerated() {
                let displayedMilliseconds = transitionSample?.milliseconds[idx] ?? Double(pt.milliseconds)
                guard displayedMilliseconds > 0 else { continue }
                let frac = CGFloat(displayedMilliseconds / axisMilliseconds)
                let h = max(2.0, frac * rect.height)
                let x = rect.minX + (CGFloat(idx) + 0.5) * slotW - barW * 0.5
                let y = rect.maxY - h
                let isHovered = (hoveredIndex == idx)
                let isSelected = (activeSelected == idx)
                let isPeak = peakMs > 0 && pt.milliseconds == peakMs && series.count > 1

                let alpha: Float
                if isSelected {
                    alpha = 1.0
                } else if isHovered {
                    alpha = 1.0
                } else if hasSelection && hasHover {
                    alpha = 0.28
                } else if hasSelection {
                    alpha = 0.42
                } else if hasHover {
                    alpha = 0.32
                } else {
                    alpha = 1.0
                }

                let topCol: SIMD4<Float>
                let botCol: SIMD4<Float>
                if isSelected {
                    topCol = palette.selectedTop
                    botCol = palette.selectedBottom
                } else if isHovered {
                    topCol = palette.hoverTop
                    botCol = palette.hoverBottom
                } else if isPeak {
                    topCol = palette.peakTop
                    botCol = palette.peakBottom
                } else {
                    topCol = palette.barTop
                    botCol = palette.barBottom
                }

                reusableBars.append(BarInstance(
                    rect: SIMD4<Float>(Float(x), Float(y), Float(barW), Float(h)),
                    topColor: topCol,
                    bottomColor: botCol,
                    params: SIMD4<Float>(topRadius, alpha, (isHovered || isSelected) ? 1.0 : 0.0, 0.0)
                ))
            }
        }

        if respectBusyTestHook, forceBusyFrameForTesting?() == true {
            return .busy
        }

        var rectSlot: Int?
        var barSlot: Int?
        var rectBuffer: MTLBuffer?
        var barBuffer: MTLBuffer?
        if !reusableRects.isEmpty {
            guard let ring = rectRing,
                  let slot = ring.acquire(minimumLength: reusableRects.count * MemoryLayout<RectInstance>.stride),
                  let buffer = ring.buffer(at: slot) else {
                return .busy
            }
            rectSlot = slot
            rectBuffer = buffer
        }
        if !reusableBars.isEmpty {
            guard let ring = barRing,
                  let slot = ring.acquire(minimumLength: reusableBars.count * MemoryLayout<BarInstance>.stride),
                  let buffer = ring.buffer(at: slot) else {
                return .busy
            }
            barSlot = slot
            barBuffer = buffer
        }

        // 1. Draw gridlines, baseline, selection/hover column bands.
        if let rBuf = rectBuffer {
            reusableRects.withUnsafeBytes { ptr in
                if let base = ptr.baseAddress {
                    memcpy(rBuf.contents(), base, ptr.count)
                }
            }
            encoder.setRenderPipelineState(engine.rectPipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<ChartUniforms>.stride, index: 0)
            encoder.setVertexBuffer(rBuf, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: reusableRects.count)
        }

        // 2. Draw instanced GPU rounded bars.
        if let bBuf = barBuffer {
            reusableBars.withUnsafeBytes { ptr in
                if let base = ptr.baseAddress {
                    memcpy(bBuf.contents(), base, ptr.count)
                }
            }
            encoder.setRenderPipelineState(engine.barPipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<ChartUniforms>.stride, index: 0)
            encoder.setVertexBuffer(bBuf, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: reusableBars.count)
        }

        // 3. Draw dashed average reference line on top so it stays readable across bars.
        let displayedAverage = transitionSample.map { $0.averageMilliseconds / 60_000.0 } ?? dailyAverage
        if displayedAverage > 0 && rect.width > 0 && rect.height > 0 {
            let avgFrac = CGFloat(min(1.0, displayedAverage / yAxisUpperBound))
            let avgY = Float(rect.maxY - avgFrac * rect.height)
            var avgLine = RectInstance(
                rect: SIMD4<Float>(Float(rect.minX), avgY - 0.6, Float(rect.width), 1.2),
                color: palette.averageColor,
                params: SIMD4<Float>(7.0, 4.0, 0.0, 1.0)
            )
            encoder.setRenderPipelineState(engine.rectPipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<ChartUniforms>.stride, index: 0)
            encoder.setVertexBytes(&avgLine, length: MemoryLayout<RectInstance>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1)
        }

        return .encoded(barCount: reusableBars.count, rectSlot: rectSlot, barSlot: barSlot)
    }
}

// MARK: - Native Floating Tooltip Card

private final class BarTooltipView: NSView, AppearanceRefreshable {
    private let dateLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let topArtistLabel = NSTextField(labelWithString: "")
    private let divider = NSView()
    private var lastShadowSize = CGSize.zero

    private(set) var preferredSize = CGSize(width: 204, height: 84)

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.12
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        dateLabel.font = FontSupport.system(size: 11, weight: .semibold)
        dateLabel.textColor = Theme.textSecondary

        valueLabel.font = FontSupport.monospacedDigit(size: 16.5, weight: .bold)
        valueLabel.textColor = Theme.textPrimary

        divider.wantsLayer = true

        topArtistLabel.font = FontSupport.system(size: 11, weight: .medium)
        topArtistLabel.textColor = Theme.textPrimary
        topArtistLabel.lineBreakMode = .byTruncatingTail

        detailLabel.font = FontSupport.system(size: 10.5, weight: .regular)
        detailLabel.textColor = Theme.textTertiary

        [dateLabel, valueLabel, divider, topArtistLabel, detailLabel].forEach { addSubview($0) }
        refreshAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refreshAppearance() {
        setLayerBackground(Theme.surface.withAlphaComponent(0.98))
        setLayerBorder(Theme.border)
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = isDarkAppearance ? 0.45 : 0.12
        divider.layer?.backgroundColor = resolvedCGColor(Theme.borderSubtle)
        dateLabel.textColor = Theme.textSecondary
        valueLabel.textColor = Theme.textPrimary
        topArtistLabel.textColor = Theme.textPrimary
        detailLabel.textColor = Theme.textTertiary
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    private func setText(_ label: NSTextField, _ text: String) {
        if label.stringValue != text {
            label.stringValue = text
        }
    }

    private func setHidden(_ view: NSView, _ hidden: Bool) {
        if view.isHidden != hidden {
            view.isHidden = hidden
        }
    }

    private func setFrame(_ view: NSView, _ frame: CGRect) {
        if view.frame != frame {
            view.frame = frame
        }
    }

    func configure(point: ChartBucket, selectedArtist: String?) {
        setText(dateLabel, point.tooltipLabel)

        if point.milliseconds == 0 {
            setText(valueLabel, "0 min")
            setHidden(divider, true)
            setHidden(topArtistLabel, true)
            setHidden(detailLabel, false)
            setText(detailLabel, "No recorded time")
            preferredSize = CGSize(width: 186, height: 68)
        } else if let selectedArtist {
            setText(valueLabel, Self.valueText(milliseconds: point.milliseconds))
            setHidden(divider, true)
            setHidden(topArtistLabel, false)
            if topArtistLabel.textColor != Theme.raspberryDeep {
                topArtistLabel.textColor = Theme.raspberryDeep
            }
            setText(topArtistLabel, "\(selectedArtist) only")
            setHidden(detailLabel, true)
            preferredSize = CGSize(width: 196, height: 70)
        } else {
            setText(valueLabel, Self.valueText(milliseconds: point.milliseconds))
            setHidden(divider, false)
            setHidden(topArtistLabel, false)
            if topArtistLabel.textColor != Theme.textPrimary {
                topArtistLabel.textColor = Theme.textPrimary
            }
            let topName = point.topArtist ?? "—"
            setText(topArtistLabel, "Top: \(topName) · \(FormatSupport.formatMinutesShort(milliseconds: point.topArtistMilliseconds))")
            setHidden(detailLabel, false)
            let attributed = "\(point.artistCount) artist\(point.artistCount == 1 ? "" : "s")"
            let activity = point.isoStart == point.isoEnd ? "played" : "active"
            if point.hasUnknownArtist {
                setText(detailLabel, point.artistCount > 0 ? "\(attributed) + unassigned" : "Unassigned attribution only")
            } else {
                setText(detailLabel, "\(attributed) \(activity)")
            }
            let measured = (point.tooltipLabel as NSString).size(withAttributes: [.font: dateLabel.font as Any]).width
            preferredSize = CGSize(width: max(210, min(286, ceil(measured) + 26)), height: 92)
        }

        layoutChildren()
    }

    private static func valueText(milliseconds: Int64) -> String {
        let mins = FormatSupport.roundedMinutes(milliseconds: milliseconds)
        if milliseconds > 0 && mins == 0 { return "<1 min" }
        if mins >= 60 {
            return "\(FormatSupport.formatDuration(minutes: mins)) (\(mins)m)"
        }
        return "\(mins) min"
    }

    private func layoutChildren() {
        let w = preferredSize.width
        let padX: CGFloat = 12
        let innerW = w - padX * 2

        setFrame(dateLabel, CGRect(x: padX, y: 9, width: innerW, height: 15))
        setFrame(valueLabel, CGRect(x: padX, y: 25, width: innerW, height: 22))

        if !divider.isHidden {
            setFrame(divider, CGRect(x: padX, y: 51, width: innerW, height: 1))
            setFrame(topArtistLabel, CGRect(x: padX, y: 56, width: innerW, height: 15))
            setFrame(detailLabel, CGRect(x: padX, y: 71, width: innerW, height: 14))
        } else if !topArtistLabel.isHidden {
            setFrame(topArtistLabel, CGRect(x: padX, y: 48, width: innerW, height: 15))
        } else {
            setFrame(detailLabel, CGRect(x: padX, y: 48, width: innerW, height: 15))
        }

        if lastShadowSize != preferredSize {
            lastShadowSize = preferredSize
            layer?.shadowPath = CGPath(
                roundedRect: CGRect(origin: .zero, size: preferredSize),
                cornerWidth: 11,
                cornerHeight: 11,
                transform: nil
            )
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
