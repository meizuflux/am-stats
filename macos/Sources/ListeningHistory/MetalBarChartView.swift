import AppKit
import Metal
import MetalKit
import QuartzCore
import simd

/// On-demand Metal GPU daily bar chart with native AppKit axis labels and crisp hover tooltip.
final class MetalBarChartView: NSView, MTKViewDelegate {
    let mtkView: MTKView
    private let engine: MetalChartEngine?

    private var rectBuffer: MTLBuffer?
    private var rectCapacity = 0
    private var barBuffer: MTLBuffer?
    private var barCapacity = 0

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
    private let tooltipView = BarTooltipView()
    private var trackingArea: NSTrackingArea?

    private(set) var drawCount = 0
    private(set) var lastBarInstanceCount = 0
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
        layer?.backgroundColor = Theme.canvas.cgColor

        mtkView.delegate = self
        mtkView.isPaused = true
        mtkView.enableSetNeedsDisplay = true
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.framebufferOnly = true
        mtkView.sampleCount = 1
        mtkView.autoResizeDrawable = true
        mtkView.clearColor = MTLClearColor(
            red: Double(0xFC) / 255.0,
            green: Double(0xFC) / 255.0,
            blue: Double(0xFA) / 255.0,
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
        mtkView.frame = bounds
        layoutAxisLabels()
        positionTooltip()
        mtkView.setNeedsDisplay(mtkView.bounds)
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
        var presentedByKey: [String: Double] = [:]
        var presentedAverageMilliseconds: Double
        if let activeTransition {
            let sample = activeTransition.sample(at: now)
            for (key, value) in zip(activeTransition.keys, sample.milliseconds) {
                presentedByKey[key] = value
            }
            presentedAverageMilliseconds = sample.averageMilliseconds
        } else {
            for point in self.series {
                presentedByKey[point.key] = Double(point.milliseconds)
            }
            presentedAverageMilliseconds = dailyAverage * 60_000
        }

        self.series = series
        self.range = range
        self.granularity = granularity
        self.selectedArtist = selectedArtist
        self.dailyAverage = dailyAverage
        self.yAxisUpperBound = max(yAxisUpperBound, 10)
        self.hoveredIndex = nil
        tooltipView.isHidden = true
        rebuildAxisLabels()
        layoutAxisLabels()

        let keys = series.map(\.key)
        let targetMilliseconds = series.map { Double($0.milliseconds) }
        let fromMilliseconds = keys.map { presentedByKey[$0] ?? 0 }
        let targetAverageMilliseconds = max(0, dailyAverage) * 60_000
        let unchanged = fromMilliseconds == targetMilliseconds
            && presentedAverageMilliseconds == targetAverageMilliseconds
        let canAnimate = shouldAnimateTransitions && hasAppliedUpdate && !unchanged
        hasAppliedUpdate = true

        if canAnimate {
            transitionLink?.invalidate()
            transitionLink = nil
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

        mtkView.revealChartUpdate()
        mtkView.setNeedsDisplay(mtkView.bounds)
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
            mtkView.setNeedsDisplay(mtkView.bounds)
        } else {
            mtkView.setNeedsDisplay(mtkView.bounds)
        }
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
            mtkView.setNeedsDisplay(mtkView.bounds)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, activeTransition != nil {
            settleTransition()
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
        mtkView.setNeedsDisplay(mtkView.bounds)
        onHoverChanged?(clamped)
    }

    /// Forces one synchronous Metal draw frame if needed during verification.
    func redrawNow() {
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
        yTickLabels.forEach { $0.removeFromSuperview() }
        yTickLabels.removeAll(keepingCapacity: true)
        for tick in yTickValues() {
            let text = tick <= 0.5 ? "0" : "\(Int(tick.rounded()))m"
            let label = NSTextField(labelWithString: text)
            label.font = FontSupport.monospacedDigit(size: 10.5, weight: .medium)
            label.textColor = Theme.textTertiary
            label.alignment = .right
            label.sizeToFit()
            addSubview(label, positioned: .below, relativeTo: tooltipView)
            yTickLabels.append(label)
        }

        xTickLabels.forEach { $0.removeFromSuperview() }
        xTickLabels.removeAll(keepingCapacity: true)
        for idx in xTickIndices() {
            let pt = series[idx]
            let text = (granularity == .day && range == .days7) ? pt.weekdayLabel : pt.shortLabel
            let label = NSTextField(labelWithString: text)
            label.font = FontSupport.system(size: 10.5, weight: .medium)
            label.textColor = Theme.textTertiary
            label.alignment = .center
            label.sizeToFit()
            addSubview(label, positioned: .below, relativeTo: tooltipView)
            xTickLabels.append(label)
        }
    }

    private func layoutAxisLabels() {
        let rect = plotRect
        let yTicks = yTickValues()
        for (idx, label) in yTickLabels.enumerated() where idx < yTicks.count {
            let frac = CGFloat(yTicks[idx] / yAxisUpperBound)
            let y = rect.maxY - frac * rect.height
            let size = label.frame.size
            label.frame = CGRect(
                x: max(0, leftInset - size.width - 8),
                y: y - size.height * 0.5,
                width: size.width,
                height: size.height
            )
        }

        let xIndices = xTickIndices()
        guard !series.isEmpty else { return }
        let slotWidth = rect.width / CGFloat(series.count)
        for (i, label) in xTickLabels.enumerated() where i < xIndices.count {
            let dataIdx = xIndices[i]
            let centerX = rect.minX + (CGFloat(dataIdx) + 0.5) * slotWidth
            let size = label.frame.size
            let x: CGFloat
            if !(granularity == .day && range == .days7) && i == 0 {
                x = rect.minX
                label.alignment = .left
            } else if !(granularity == .day && range == .days7) && i == xIndices.count - 1 {
                x = rect.maxX - size.width
                label.alignment = .right
            } else {
                x = centerX - size.width * 0.5
                label.alignment = .center
            }
            label.frame = CGRect(
                x: x,
                y: rect.maxY + 7,
                width: size.width,
                height: size.height
            )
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
        tooltipView.frame = CGRect(x: originX, y: originY, width: tipSize.width, height: tipSize.height)
    }

    // MARK: - Buffer Reuse

    private func ensureRectBuffer(count: Int, device: MTLDevice) -> MTLBuffer? {
        guard count > 0 else { return nil }
        if count > rectCapacity || rectBuffer == nil {
            let newCap = max(count, 32)
            rectBuffer = device.makeBuffer(
                length: newCap * MemoryLayout<RectInstance>.stride,
                options: .storageModeShared
            )
            rectCapacity = newCap
        }
        return rectBuffer
    }

    private func ensureBarBuffer(count: Int, device: MTLDevice) -> MTLBuffer? {
        guard count > 0 else { return nil }
        if count > barCapacity || barBuffer == nil {
            let newCap = max(count, 96)
            barBuffer = device.makeBuffer(
                length: newCap * MemoryLayout<BarInstance>.stride,
                options: .storageModeShared
            )
            barCapacity = newCap
        }
        return barBuffer
    }

    // MARK: - MTKViewDelegate (Actual GPU Rendering)

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        view.setNeedsDisplay(view.bounds)
    }

    func draw(in view: MTKView) {
        guard let engine,
              let descriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = engine.commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return
        }

        let barCount = encodeBars(into: encoder, engine: engine)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()

        drawCount += 1
        lastBarInstanceCount = barCount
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
        _ = encodeBars(into: encoder, engine: engine)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        return MetalCaptureHelper.cgImage(from: texture)
    }

    private func encodeBars(into encoder: MTLRenderCommandEncoder, engine: MetalChartEngine) -> Int {
        let vpW = Float(max(bounds.width, 1))
        let vpH = Float(max(bounds.height, 1))
        var uniforms = ChartUniforms(viewportSize: SIMD2<Float>(vpW, vpH))

        let rect = plotRect
        let yTicks = yTickValues()
        let transitionSample = activeTransition?.sample(at: CACurrentMediaTime())

        // Build rect instances: gridlines, baseline, hover column band, dashed average line.
        var rects: [RectInstance] = []
        rects.reserveCapacity(yTicks.count + 3)

        let gridColor = Theme.simdColor(hex: 0xECEAE3, alpha: 1.0)
        let baseColor = Theme.simdColor(hex: 0xD8D5CC, alpha: 1.0)
        for tick in yTicks {
            let frac = CGFloat(tick / yAxisUpperBound)
            let y = Float(rect.maxY - frac * rect.height)
            let isBase = tick <= 0.5
            rects.append(RectInstance(
                rect: SIMD4<Float>(Float(rect.minX), y - 0.5, Float(rect.width), isBase ? 1.0 : 0.7),
                color: isBase ? baseColor : gridColor,
                params: SIMD4<Float>(0, 0, 0, 0)
            ))
        }

        // Hover vertical soft band behind the hovered bar.
        if let hIdx = hoveredIndex, hIdx >= 0, hIdx < series.count, rect.width > 0 {
            let slotW = rect.width / CGFloat(series.count)
            let colX = rect.minX + CGFloat(hIdx) * slotW
            rects.append(RectInstance(
                rect: SIMD4<Float>(Float(colX), Float(rect.minY), Float(slotW), Float(rect.height)),
                color: Theme.simdColor(hex: 0xEFEBFF, alpha: 0.72),
                params: SIMD4<Float>(0, 0, 4, 0)
            ))
        }

        // Build bar instances.
        let barCount = series.count
        var bars: [BarInstance] = []
        bars.reserveCapacity(barCount)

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

            let peakMs = series.map(\.milliseconds).max() ?? 0
            let barTop = Theme.simdColor(hex: 0x5B3FD9, alpha: 0.96)
            let barBottom = Theme.simdColor(hex: 0x9B8CFA, alpha: 0.68)
            let peakTop = Theme.simdColor(hex: 0x4528BF, alpha: 1.0)
            let peakBottom = Theme.simdColor(hex: 0x7A62ED, alpha: 0.85)
            let hoverTop = Theme.simdColor(hex: 0x4A2FC0, alpha: 1.0)
            let hoverBottom = Theme.simdColor(hex: 0x6E56E6, alpha: 0.95)

            let axisMilliseconds = yAxisUpperBound * 60_000.0
            for (idx, pt) in series.enumerated() {
                let displayedMilliseconds = transitionSample?.milliseconds[idx] ?? Double(pt.milliseconds)
                guard displayedMilliseconds > 0 else { continue }
                let frac = CGFloat(displayedMilliseconds / axisMilliseconds)
                let h = max(2.0, frac * rect.height)
                let x = rect.minX + (CGFloat(idx) + 0.5) * slotW - barW * 0.5
                let y = rect.maxY - h
                let isHovered = (hoveredIndex == idx)
                let isPeak = peakMs > 0 && pt.milliseconds == peakMs && series.count > 1
                let alpha: Float = isHovered ? 1.0 : (hasHover ? 0.32 : 1.0)

                bars.append(BarInstance(
                    rect: SIMD4<Float>(Float(x), Float(y), Float(barW), Float(h)),
                    topColor: isHovered ? hoverTop : (isPeak ? peakTop : barTop),
                    bottomColor: isHovered ? hoverBottom : (isPeak ? peakBottom : barBottom),
                    params: SIMD4<Float>(topRadius, alpha, isHovered ? 1.0 : 0.0, 0.0)
                ))
            }
        }

        // 1. Draw gridlines, baseline, hover column band.
        if !rects.isEmpty, let rBuf = ensureRectBuffer(count: rects.count, device: engine.device) {
            rects.withUnsafeBytes { ptr in
                if let base = ptr.baseAddress {
                    memcpy(rBuf.contents(), base, ptr.count)
                }
            }
            encoder.setRenderPipelineState(engine.rectPipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<ChartUniforms>.stride, index: 0)
            encoder.setVertexBuffer(rBuf, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: rects.count)
        }

        // 2. Draw instanced GPU rounded bars.
        if !bars.isEmpty, let bBuf = ensureBarBuffer(count: bars.count, device: engine.device) {
            bars.withUnsafeBytes { ptr in
                if let base = ptr.baseAddress {
                    memcpy(bBuf.contents(), base, ptr.count)
                }
            }
            encoder.setRenderPipelineState(engine.barPipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<ChartUniforms>.stride, index: 0)
            encoder.setVertexBuffer(bBuf, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: bars.count)
        }

        // 3. Draw dashed average reference line on top so it stays readable across bars.
        let displayedAverage = transitionSample.map { $0.averageMilliseconds / 60_000.0 } ?? dailyAverage
        if displayedAverage > 0 && rect.width > 0 && rect.height > 0 {
            let avgFrac = CGFloat(min(1.0, displayedAverage / yAxisUpperBound))
            let avgY = Float(rect.maxY - avgFrac * rect.height)
            var avgLine = RectInstance(
                rect: SIMD4<Float>(Float(rect.minX), avgY - 0.6, Float(rect.width), 1.2),
                color: Theme.simdColor(hex: 0x4A2FC0, alpha: 0.36),
                params: SIMD4<Float>(7.0, 4.0, 0.0, 1.0)
            )
            encoder.setRenderPipelineState(engine.rectPipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<ChartUniforms>.stride, index: 0)
            encoder.setVertexBytes(&avgLine, length: MemoryLayout<RectInstance>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1)
        }

        return bars.count
    }
}

// MARK: - Native Floating Tooltip Card

private final class BarTooltipView: NSView {
    private let dateLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let topArtistLabel = NSTextField(labelWithString: "")
    private let divider = NSView()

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

    func configure(point: ChartBucket, selectedArtist: String?) {
        dateLabel.stringValue = point.tooltipLabel

        if point.milliseconds == 0 {
            valueLabel.stringValue = "0 min"
            divider.isHidden = true
            topArtistLabel.isHidden = true
            detailLabel.isHidden = false
            detailLabel.stringValue = "No recorded time"
            preferredSize = CGSize(width: 186, height: 68)
        } else if let selectedArtist {
            valueLabel.stringValue = Self.valueText(milliseconds: point.milliseconds)
            divider.isHidden = true
            topArtistLabel.isHidden = false
            topArtistLabel.textColor = Theme.raspberryDeep
            topArtistLabel.stringValue = "\(selectedArtist) only"
            detailLabel.isHidden = true
            preferredSize = CGSize(width: 196, height: 70)
        } else {
            valueLabel.stringValue = Self.valueText(milliseconds: point.milliseconds)
            divider.isHidden = false
            topArtistLabel.isHidden = false
            topArtistLabel.textColor = Theme.textPrimary
            let topName = point.topArtist ?? "—"
            topArtistLabel.stringValue = "Top: \(topName) · \(FormatSupport.formatMinutesShort(milliseconds: point.topArtistMilliseconds))"
            detailLabel.isHidden = false
            let attributed = "\(point.artistCount) artist\(point.artistCount == 1 ? "" : "s")"
            let activity = point.isoStart == point.isoEnd ? "played" : "active"
            if point.hasUnknownArtist {
                detailLabel.stringValue = point.artistCount > 0 ? "\(attributed) + unassigned" : "Unassigned attribution only"
            } else {
                detailLabel.stringValue = "\(attributed) \(activity)"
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

        dateLabel.frame = CGRect(x: padX, y: 9, width: innerW, height: 15)
        valueLabel.frame = CGRect(x: padX, y: 25, width: innerW, height: 22)

        if !divider.isHidden {
            divider.frame = CGRect(x: padX, y: 51, width: innerW, height: 1)
            topArtistLabel.frame = CGRect(x: padX, y: 56, width: innerW, height: 15)
            detailLabel.frame = CGRect(x: padX, y: 71, width: innerW, height: 14)
        } else if !topArtistLabel.isHidden {
            topArtistLabel.frame = CGRect(x: padX, y: 48, width: innerW, height: 15)
        } else {
            detailLabel.frame = CGRect(x: padX, y: 48, width: innerW, height: 15)
        }

        layer?.shadowPath = CGPath(
            roundedRect: CGRect(origin: .zero, size: preferredSize),
            cornerWidth: 11,
            cornerHeight: 11,
            transform: nil
        )
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
