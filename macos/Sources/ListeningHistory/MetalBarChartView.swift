import AppKit
import Metal
import MetalKit
import QuartzCore
import simd

/// On-demand Metal GPU daily bar chart with native AppKit axis labels and crisp hover tooltip.
final class MetalBarChartView: NSView, MTKViewDelegate {
    let mtkView: MTKView
    private let engine: MetalChartEngine?

    private let rectRing = ChartBufferRing()
    private let barRing = ChartBufferRing()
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

    private static let gridColor = Theme.simdColor(hex: 0xEEEEF2, alpha: 1.0)
    private static let baseColor = Theme.simdColor(hex: 0xE5E4E9, alpha: 1.0)
    private static let hoverBandColor = Theme.simdColor(hex: 0xF0ECFF, alpha: 0.72)
    private static let averageColor = Theme.simdColor(hex: 0x5734C9, alpha: 0.48)
    private static let raspberryTop = Theme.simdColor(hex: 0x6945E5, alpha: 1.0)
    private static let raspberryBottom = Theme.simdColor(hex: 0x9B85F6, alpha: 0.92)
    private static let raspberryDeepTop = Theme.simdColor(hex: 0x5734C9, alpha: 1.0)
    private static let raspberryDeepBottom = Theme.simdColor(hex: 0x6945E5, alpha: 1.0)

    private(set) var drawCount = 0
    private(set) var lastBarInstanceCount = 0
    private(set) var redrawRequestCount = 0
    var hasPendingRedraw: Bool { needsDrawWhenVisible }
    var onHoverChanged: ((Int?) -> Void)?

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
        self.engine = MetalChartEngine.shared
        self.mtkView = MTKView(frame: .zero, device: engine?.device)
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        self.engine = MetalChartEngine.shared
        self.mtkView = MTKView(frame: .zero, device: engine?.device)
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layer?.backgroundColor = Theme.surface.cgColor

        mtkView.delegate = self
        mtkView.isPaused = true
        mtkView.enableSetNeedsDisplay = true
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.framebufferOnly = true
        mtkView.sampleCount = 1
        mtkView.autoResizeDrawable = true
        mtkView.clearColor = MTLClearColor(
            red: Double(0xFF) / 255.0,
            green: Double(0xFF) / 255.0,
            blue: Double(0xFF) / 255.0,
            alpha: 1.0
        )
        mtkView.layer?.isOpaque = true
        mtkView.wantsLayer = true
        mtkView.autoresizingMask = []

        addSubview(mtkView)

        tooltipView.isHidden = true
        addSubview(tooltipView)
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
        let inputsChanged = previousSeries != series
            || self.range != range
            || self.granularity != granularity
            || self.selectedArtist != selectedArtist
            || self.dailyAverage != dailyAverage
            || previousBound != bound
        let hadAppliedUpdate = hasAppliedUpdate
        let hadActiveTransition = activeTransition != nil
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
        if inputsChanged || !hadAppliedUpdate {
            rebuildAxisLabels()
            layoutAxisLabels()
        }

        let targetAverageMilliseconds = max(0, dailyAverage) * 60_000
        let unchanged = fromMilliseconds == targetMilliseconds
            && presentedAverageMilliseconds == targetAverageMilliseconds
        let canAnimate = shouldAnimateTransitions && hadAppliedUpdate && !unchanged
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
        } else {
            settleTransition()
        }

        if inputsChanged || !hadAppliedUpdate {
            mtkView.revealChartUpdate()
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

    /// Forces one synchronous Metal draw frame if needed during verification.
    func redrawNow() {
        needsDrawWhenVisible = false
        redrawScheduled = false
        mtkView.draw()
    }

    // MARK: - Pointer Hit Testing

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
        } else if rawStep <= 50 {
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

        let vpW = Float(max(bounds.width, 1))
        let vpH = Float(max(bounds.height, 1))
        var uniforms = ChartUniforms(viewportSize: SIMD2<Float>(vpW, vpH))

        let rect = plotRect
        let yTicks = cachedYTicks.isEmpty ? yTickValues() : cachedYTicks
        let transitionSample = activeTransition?.sample(at: CACurrentMediaTime())

        // Build rect instances: gridlines, baseline, hover column band, dashed average line.
        reusableRects.removeAll(keepingCapacity: true)
        if reusableRects.capacity < yTicks.count + 3 {
            reusableRects.reserveCapacity(yTicks.count + 3)
        }

        for tick in yTicks {
            let frac = CGFloat(tick / yAxisUpperBound)
            let y = Float(rect.maxY - frac * rect.height)
            let isBase = tick <= 0.5
            reusableRects.append(RectInstance(
                rect: SIMD4<Float>(Float(rect.minX), y - 0.5, Float(rect.width), isBase ? 1.0 : 0.85),
                color: isBase ? Self.baseColor : Self.gridColor,
                params: SIMD4<Float>(0, 0, 0, 0)
            ))
        }

        // Hover vertical soft band behind the hovered bar.
        if let hIdx = hoveredIndex, hIdx >= 0, hIdx < series.count, rect.width > 0 {
            let slotW = rect.width / CGFloat(series.count)
            let colX = rect.minX + CGFloat(hIdx) * slotW
            reusableRects.append(RectInstance(
                rect: SIMD4<Float>(Float(colX), Float(rect.minY), Float(slotW), Float(rect.height)),
                color: Self.hoverBandColor,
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
            case .month: ratio = 0.58
            case .year: ratio = 0.42
            case .day:
                switch range {
                case .days7: ratio = 0.44
                case .days30: ratio = 0.68
                case .days90, .allTime: ratio = 0.76
                }
            }
            let maxBarW: CGFloat = granularity == .day ? .greatestFiniteMagnitude : (granularity == .month ? 44 : 52)
            let barW = min(maxBarW, max(2.0, slotW * ratio))
            let topRadius: Float = (granularity == .day && range == .days90) ? 2.5 : (granularity == .day ? 4.0 : 3.5)
            let hasHover = hoveredIndex != nil

            let axisMilliseconds = yAxisUpperBound * 60_000.0
            for (idx, pt) in series.enumerated() {
                let displayedMilliseconds = transitionSample?.milliseconds[idx] ?? Double(pt.milliseconds)
                guard displayedMilliseconds > 0 else { continue }
                let frac = CGFloat(displayedMilliseconds / axisMilliseconds)
                let h = max(2.0, frac * rect.height)
                let x = rect.minX + (CGFloat(idx) + 0.5) * slotW - barW * 0.5
                let y = rect.maxY - h
                let isHovered = (hoveredIndex == idx)
                let alpha: Float = isHovered ? 1.0 : (hasHover ? 0.34 : 1.0)

                reusableBars.append(BarInstance(
                    rect: SIMD4<Float>(Float(x), Float(y), Float(barW), Float(h)),
                    topColor: isHovered ? Self.raspberryDeepTop : Self.raspberryTop,
                    bottomColor: isHovered ? Self.raspberryDeepBottom : Self.raspberryBottom,
                    params: SIMD4<Float>(topRadius, alpha, isHovered ? 1.0 : 0.0, 0.0)
                ))
            }
        }

        var rectSlot = -1
        var barSlot = -1

        // 1. Draw gridlines, baseline, hover column band.
        if !reusableRects.isEmpty {
            let acquired = rectRing.acquire(
                count: reusableRects.count,
                stride: MemoryLayout<RectInstance>.stride,
                minCapacity: 32,
                device: engine.device
            )
            if let rBuf = acquired.buffer {
                rectSlot = acquired.slot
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
        }

        // 2. Draw instanced GPU rounded bars.
        if !reusableBars.isEmpty {
            let acquired = barRing.acquire(
                count: reusableBars.count,
                stride: MemoryLayout<BarInstance>.stride,
                minCapacity: 96,
                device: engine.device
            )
            if let bBuf = acquired.buffer {
                barSlot = acquired.slot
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
        }

        // 3. Draw dashed average reference line on top so it stays readable across bars.
        let displayedAverage = transitionSample.map { $0.averageMilliseconds / 60_000.0 } ?? dailyAverage
        if displayedAverage > 0 && rect.width > 0 && rect.height > 0 {
            let avgFrac = CGFloat(min(1.0, displayedAverage / yAxisUpperBound))
            let avgY = Float(rect.maxY - avgFrac * rect.height)
            var avgLine = RectInstance(
                rect: SIMD4<Float>(Float(rect.minX), avgY - 0.65, Float(rect.width), 1.3),
                color: Self.averageColor,
                params: SIMD4<Float>(8.0, 4.5, 0.0, 1.0)
            )
            encoder.setRenderPipelineState(engine.rectPipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<ChartUniforms>.stride, index: 0)
            encoder.setVertexBytes(&avgLine, length: MemoryLayout<RectInstance>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1)
        }

        encoder.endEncoding()
        if rectSlot != -1 || barSlot != -1 {
            let rectRing = self.rectRing
            let barRing = self.barRing
            commandBuffer.addCompletedHandler { _ in
                rectRing.release(slot: rectSlot)
                barRing.release(slot: barSlot)
            }
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()

        drawCount += 1
        lastBarInstanceCount = reusableBars.count
    }
}

/// Small retained ring of shared CPU-writable instance buffers.
/// A slot is only reused after its command buffer completes, keeping GPU reads safe.
final class ChartBufferRing: @unchecked Sendable {
    private struct Slot {
        var buffer: MTLBuffer?
        var capacity = 0
        var inFlight = false
    }

    private let lock = NSLock()
    private var slots: [Slot] = []
    private var cursor = 0
    private let maxRetained: Int

    init(maxRetained: Int = 3) {
        self.maxRetained = maxRetained
    }

    /// Returns a slot index (>= 0) to release on command completion, -2 for a transient
    /// overflow buffer, or -1 with a nil buffer if allocation failed.
    func acquire(
        count: Int,
        stride: Int,
        minCapacity: Int,
        device: MTLDevice
    ) -> (slot: Int, buffer: MTLBuffer?) {
        guard count > 0 else { return (-1, nil) }
        lock.lock()
        defer { lock.unlock() }
        if slots.isEmpty {
            slots.append(Slot())
        }
        var chosen = -1
        for offset in 0..<slots.count {
            let index = (cursor + offset) % slots.count
            if !slots[index].inFlight {
                chosen = index
                break
            }
        }
        if chosen == -1, slots.count < maxRetained {
            slots.append(Slot())
            chosen = slots.count - 1
        }
        if chosen >= 0 {
            if slots[chosen].buffer == nil || slots[chosen].capacity < count {
                let capacity = max(count, minCapacity)
                guard let buffer = device.makeBuffer(
                    length: capacity * stride,
                    options: .storageModeShared
                ) else {
                    return (-1, nil)
                }
                slots[chosen].buffer = buffer
                slots[chosen].capacity = capacity
            }
            slots[chosen].inFlight = true
            cursor = (chosen + 1) % slots.count
            return (chosen, slots[chosen].buffer)
        }
        let capacity = max(count, minCapacity)
        guard let buffer = device.makeBuffer(
            length: capacity * stride,
            options: .storageModeShared
        ) else {
            return (-1, nil)
        }
        return (-2, buffer)
    }

    func release(slot: Int) {
        guard slot >= 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        if slot < slots.count {
            slots[slot].inFlight = false
        }
    }
}

// MARK: - Native Floating Tooltip Card

private final class BarTooltipView: NSView {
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
        layer?.backgroundColor = Theme.surface.withAlphaComponent(0.98).cgColor
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.borderColor = Theme.border.cgColor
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
        divider.layer?.backgroundColor = Theme.borderSubtle.cgColor

        topArtistLabel.font = FontSupport.system(size: 11, weight: .medium)
        topArtistLabel.textColor = Theme.textPrimary
        topArtistLabel.lineBreakMode = .byTruncatingTail

        detailLabel.font = FontSupport.system(size: 10.5, weight: .regular)
        detailLabel.textColor = Theme.textTertiary

        [dateLabel, valueLabel, divider, topArtistLabel, detailLabel].forEach { addSubview($0) }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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
