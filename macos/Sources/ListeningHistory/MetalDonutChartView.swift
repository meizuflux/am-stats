import AppKit
import Metal
import MetalKit
import QuartzCore
import simd

/// On-demand Metal GPU analytical SDF donut chart with native crisp center readout.
final class MetalDonutChartView: NSView, MTKViewDelegate, AppearanceRefreshable {
    let mtkView: MTKView
    private let engine: MetalChartEngine?

    private var genres: [GenreStat] = []
    private var totalMilliseconds: Int64 = 0
    private(set) var hoveredGenreKey: String?

    private var segmentRanges: [MetalDonutSegmentRange] = []
    private let segmentRing: MetalChartBufferRing?
    private var reusableSegments: [DonutSegment] = []
    private var colorCache: [String: SIMD4<Float>] = [:]
    private var readoutColorCache: [String: NSColor] = [:]
    private var centerGenreIndex: Int?
    private var cachedLayoutSize: CGSize = .zero
    private var needsDrawWhenVisible = false
    private var redrawScheduled = false

    // On-demand display-link driven transition state. Never active at rest.
    private(set) var activeTransition: MetalDonutTransition?
    private var transitionLink: CADisplayLink?
    private var hasAppliedUpdate = false
    var reduceMotionProvider: () -> Bool = {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    var animationsEnabledForTesting: Bool?

    private let centerTitleLabel = NSTextField(labelWithString: "TOTAL")
    private let centerValueLabel = NSTextField(labelWithString: "0m")
    private let centerSubLabel = NSTextField(labelWithString: "0 genres")
    private var trackingArea: NSTrackingArea?

    private(set) var drawCount = 0
    private(set) var redrawRequestCount = 0
    private(set) var skippedBusyFrameCount = 0
    private var pendingBusyRetry = false
    var hasPendingRedraw: Bool { needsDrawWhenVisible || pendingBusyRetry }
    var hasPendingBusyRetry: Bool { pendingBusyRetry }
    /// Test seam to deterministically simulate all ring slots being GPU-owned.
    var forceBusyFrameForTesting: (() -> Bool)?
    var onHoverGenreChanged: ((String?) -> Void)?

    override var isFlipped: Bool { true }

    func refreshAppearance() {
        refreshChartAppearance()
        requestRedraw()
    }

    private func refreshChartAppearance() {
        if layer != nil { setLayerBackground(Theme.canvas) }
        let appearance = effectiveAppearance
        let canvas = Theme.simdColor(Theme.canvas, appearance: appearance)
        mtkView.clearColor = MTLClearColor(
            red: Double(canvas.x),
            green: Double(canvas.y),
            blue: Double(canvas.z),
            alpha: 1.0
        )
        colorCache.removeAll(keepingCapacity: true)
        readoutColorCache.removeAll(keepingCapacity: true)
        centerTitleLabel.textColor = Theme.textTertiary
        centerValueLabel.textColor = Theme.textPrimary
        centerSubLabel.textColor = Theme.textSecondary
        updateCenterReadout()
        mtkView.setNeedsDisplay(mtkView.bounds)
    }

    override init(frame frameRect: NSRect) {
        let engine = MetalChartEngine.shared
        let device = engine?.device
        self.engine = engine
        self.mtkView = MTKView(frame: .zero, device: device)
        self.segmentRing = device.flatMap { MetalChartBufferRing(device: $0) }
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        let engine = MetalChartEngine.shared
        let device = engine?.device
        self.engine = engine
        self.mtkView = MTKView(frame: .zero, device: device)
        self.segmentRing = device.flatMap { MetalChartBufferRing(device: $0) }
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
        addSubview(mtkView)

        centerTitleLabel.font = FontSupport.system(size: 9.5, weight: .semibold)
        centerTitleLabel.textColor = Theme.textTertiary
        centerTitleLabel.alignment = .center

        centerValueLabel.font = FontSupport.monospacedDigit(size: 16, weight: .semibold)
        centerValueLabel.textColor = Theme.textPrimary
        centerValueLabel.alignment = .center
        centerValueLabel.lineBreakMode = .byClipping

        centerSubLabel.font = FontSupport.monospacedDigit(size: 10.5, weight: .regular)
        centerSubLabel.textColor = Theme.textSecondary
        centerSubLabel.alignment = .center

        [centerTitleLabel, centerValueLabel, centerSubLabel].forEach { addSubview($0) }

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Genre breakdown")
        setAccessibilityHelp("Genre listening time donut chart. Hover a slice for its duration and share.")
        updateAccessibilityValue()
    }

    override func layout() {
        super.layout()
        if mtkView.frame != bounds {
            mtkView.frame = bounds
        }
        let size = bounds.size
        guard size != cachedLayoutSize else { return }
        cachedLayoutSize = size
        let cx = bounds.midX
        let cy = bounds.midY
        let innerW = max(92, min(bounds.width, bounds.height) * 0.64)
        centerTitleLabel.frame = CGRect(x: cx - innerW * 0.5, y: cy - 26, width: innerW, height: 14)
        centerValueLabel.frame = CGRect(x: cx - innerW * 0.5, y: cy - 11, width: innerW, height: 22)
        centerSubLabel.frame = CGRect(x: cx - innerW * 0.5, y: cy + 12, width: innerW, height: 15)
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

    func update(genres: [GenreStat], totalMilliseconds: Int64) {
        let now = CACurrentMediaTime()
        let previousGenres = self.genres
        let previousTotal = self.totalMilliseconds
        let previousHover = hoveredGenreKey
        let hadAppliedUpdate = hasAppliedUpdate
        let hadActiveTransition = activeTransition != nil
        let presented = activeTransition?.sample(at: now).segments ?? segmentRanges
        let inputsChanged = previousGenres != genres || previousTotal != totalMilliseconds

        if inputsChanged {
            colorCache.removeAll(keepingCapacity: true)
            readoutColorCache.removeAll(keepingCapacity: true)
        }
        self.genres = genres
        self.totalMilliseconds = totalMilliseconds
        if let hoveredGenreKey, !genres.contains(where: { $0.key == hoveredGenreKey }) {
            self.hoveredGenreKey = nil
        }
        centerGenreIndex = nil
        let hoverCleared = self.hoveredGenreKey != previousHover
        if hoverCleared {
            onHoverGenreChanged?(nil)
        }

        var cursor: Float = 0
        let twoPi: Float = .pi * 2
        let sum = Float(max(genres.reduce(Int64(0)) { $0 + $1.milliseconds }, 1))
        let targetRanges = genres.map { g in
            let span = Float(g.milliseconds) / sum * twoPi
            let start = cursor
            let end = cursor + span
            cursor = end
            return MetalDonutSegmentRange(key: g.key, name: g.name, start: start, end: end)
        }
        segmentRanges = targetRanges

        let unchanged = presented == targetRanges
        let canAnimate = inputsChanged && shouldAnimateTransitions && hadAppliedUpdate && !unchanged
        hasAppliedUpdate = true

        if canAnimate {
            activeTransition = MetalDonutTransition(
                fromSegments: presented,
                toSegments: targetRanges,
                startTime: now
            )
            startTransitionLinkIfNeeded()
        } else if activeTransition != nil && !inputsChanged && shouldAnimateTransitions {
            // An identical update must not restart or cancel an in-flight transition.
        } else {
            settleTransition()
        }

        if inputsChanged || hoverCleared || !hadAppliedUpdate {
            updateCenterReadout()
        }
        if inputsChanged || !hadAppliedUpdate {
            Motion.pulse(mtkView, from: Motion.contentFadeFrom, duration: Motion.quick, key: "chartRefresh", reduceMotion: reduceMotionProvider())
        }
        if inputsChanged || hoverCleared || !hadAppliedUpdate || canAnimate || hadActiveTransition {
            requestRedraw()
        }
    }

    /// Whether a transient transition is currently running.
    var hasActiveTransition: Bool { activeTransition != nil }

    /// Whether the transient frame driver is scheduled. Must be false at rest.
    var isTransitionLinkActive: Bool { transitionLink != nil }

    /// Displayed donut slices at a given media time, in draw order.
    func displayedSegmentRanges(at time: TimeInterval) -> [MetalDonutSegmentRange] {
        activeTransition?.sample(at: time).segments ?? segmentRanges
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

    func setHoveredGenre(_ key: String?, notify: Bool = false) {
        let resolved = key.flatMap { candidate in
            genres.contains(where: { $0.key == candidate }) ? candidate : nil
        }
        guard resolved != hoveredGenreKey else { return }
        hoveredGenreKey = resolved
        centerGenreIndex = nil
        updateCenterReadout()
        requestRedraw()
        if notify {
            onHoverGenreChanged?(resolved)
        }
    }

    func setHoveredGenreKey(_ key: String?, notify: Bool = false) {
        setHoveredGenre(key, notify: notify)
    }

    func redrawNow() {
        needsDrawWhenVisible = false
        redrawScheduled = false
        pendingBusyRetry = false
        mtkView.draw()
    }

    private func updateCenterReadout() {
        if let key = hoveredGenreKey,
           let index = centerGenreIndex ?? genres.firstIndex(where: { $0.key == key }) {
            centerGenreIndex = index
            let g = genres[index]
            let title = g.name.uppercased()
            if centerTitleLabel.stringValue != title {
                centerTitleLabel.stringValue = title
            }
            let color = readoutColorCache[g.key] ?? Theme.genreColor(forKey: g.key, name: g.name)
            readoutColorCache[g.key] = color
            if centerTitleLabel.textColor != color {
                centerTitleLabel.textColor = color
            }
            let value = FormatSupport.formatDuration(milliseconds: g.milliseconds)
            if centerValueLabel.stringValue != value {
                centerValueLabel.stringValue = value
            }
            let sub = FormatSupport.formatPercent(g.share)
            if centerSubLabel.stringValue != sub {
                centerSubLabel.stringValue = sub
            }
            updateAccessibilityValue()
        } else {
            centerGenreIndex = nil
            if centerTitleLabel.stringValue != "TOTAL" {
                centerTitleLabel.stringValue = "TOTAL"
            }
            if centerTitleLabel.textColor != Theme.textTertiary {
                centerTitleLabel.textColor = Theme.textTertiary
            }
            let value = FormatSupport.formatDuration(milliseconds: totalMilliseconds)
            if centerValueLabel.stringValue != value {
                centerValueLabel.stringValue = value
            }
            let sub = "\(genres.count) slice\(genres.count == 1 ? "" : "s")"
            if centerSubLabel.stringValue != sub {
                centerSubLabel.stringValue = sub
            }
            updateAccessibilityValue()
        }
    }

    private func updateAccessibilityValue() {
        let total = FormatSupport.formatDuration(milliseconds: totalMilliseconds)
        let value: String
        if let key = hoveredGenreKey, let index = genres.firstIndex(where: { $0.key == key }) {
            let genre = genres[index]
            value = "\(genre.name), \(FormatSupport.formatDuration(milliseconds: genre.milliseconds)), \(FormatSupport.formatPercent(genre.share)) of total \(total)"
        } else {
            let top = genres.sorted { $0.milliseconds > $1.milliseconds }.prefix(3)
            let summary = top.map {
                "\($0.name) \(FormatSupport.formatPercent($0.share))"
            }.joined(separator: ", ")
            let base = "Total \(total) across \(genres.count) slice\(genres.count == 1 ? "" : "s")"
            value = summary.isEmpty ? base : "\(base). Top: \(summary)."
        }
        setAccessibilityValue(value)
    }

    var suspendHover = false

    override func mouseMoved(with event: NSEvent) {
        guard !suspendHover else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let dx = Float(pt.x - bounds.midX)
        let dy = Float(pt.y - bounds.midY)
        let dist = sqrt(dx * dx + dy * dy)
        let outerR = Float(min(bounds.width, bounds.height) * 0.45)
        let innerR = outerR * 0.72

        guard dist >= innerR - 4 && dist <= outerR + 4 else {
            setHoveredGenre(nil, notify: true)
            return
        }

        // Match shader angle convention: clockwise from 12 o'clock.
        var angle = atan2(dx, -dy)
        if angle < 0 { angle += Float.pi * 2 }

        let now = CACurrentMediaTime()
        let hit: String?
        if let activeTransition {
            hit = activeTransition.segmentKey(atAngle: angle, at: now)
        } else {
            hit = segmentRanges.first { $0.end - $0.start > 0.0001 && angle >= $0.start && angle <= $0.end }?.key
        }
        setHoveredGenre(hit, notify: true)
    }

    override func mouseExited(with event: NSEvent) {
        setHoveredGenre(nil, notify: true)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        requestRedraw()
    }

    private enum EncodeResult {
        case encoded(segmentSlot: Int?)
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

        let result = encodeDonut(into: encoder, engine: engine, respectBusyTestHook: true)
        encoder.endEncoding()
        switch result {
        case .busy:
            scheduleBusyRetry()
            return
        case .encoded(let segmentSlot):
            pendingBusyRetry = false
            if let segmentSlot {
                guard let ring = segmentRing, ring.bindCompletion(to: commandBuffer, slot: segmentSlot) else {
                    scheduleBusyRetry()
                    return
                }
            }
            commandBuffer.present(drawable)
            commandBuffer.commit()
            drawCount += 1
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
        let result = encodeDonut(into: encoder, engine: engine, respectBusyTestHook: false)
        encoder.endEncoding()
        if case .encoded(let segmentSlot) = result, let segmentSlot {
            _ = segmentRing?.bindCompletion(to: commandBuffer, slot: segmentSlot)
        }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        return MetalCaptureHelper.cgImage(from: texture)
    }

    private func encodeDonut(
        into encoder: MTLRenderCommandEncoder,
        engine: MetalChartEngine,
        respectBusyTestHook: Bool
    ) -> EncodeResult {
        let vpW = Float(max(bounds.width, 1))
        let vpH = Float(max(bounds.height, 1))
        let outerR = min(vpW, vpH) * 0.45
        let innerR = outerR * 0.72

        reusableSegments.removeAll(keepingCapacity: true)
        if reusableSegments.capacity < segmentRanges.count {
            reusableSegments.reserveCapacity(segmentRanges.count)
        }

        let activeHover = hoveredGenreKey
        let displayed = activeTransition?.sample(at: CACurrentMediaTime()).segments ?? segmentRanges
        for item in displayed where item.end - item.start > 0.0001 {
            let dimmed = activeHover != nil && activeHover != item.key
            var color: SIMD4<Float>
            if let cached = colorCache[item.key] {
                color = cached
            } else {
                color = Theme.genreSIMD(forKey: item.key, name: item.name, appearance: effectiveAppearance, alpha: 1.0)
                colorCache[item.key] = color
            }
            color.w = dimmed ? 0.28 : 1.0
            reusableSegments.append(DonutSegment(
                color: color,
                angles: SIMD4<Float>(item.start, item.end, 3.5, 0.0)
            ))
        }
        if reusableSegments.count == 1 {
            reusableSegments[0].angles.z = 0.0
        }

        if respectBusyTestHook, forceBusyFrameForTesting?() == true {
            return .busy
        }

        var segmentSlot: Int?
        var segmentBuffer: MTLBuffer?
        if !reusableSegments.isEmpty {
            guard let ring = segmentRing,
                  let slot = ring.acquire(minimumLength: reusableSegments.count * MemoryLayout<DonutSegment>.stride),
                  let buffer = ring.buffer(at: slot) else {
                return .busy
            }
            segmentSlot = slot
            segmentBuffer = buffer
        }

        if let sBuf = segmentBuffer {
            reusableSegments.withUnsafeBytes { ptr in
                if let base = ptr.baseAddress {
                    memcpy(sBuf.contents(), base, ptr.count)
                }
            }
            var uniforms = DonutUniforms(
                viewportSize: SIMD2<Float>(vpW, vpH),
                center: SIMD2<Float>(vpW * 0.5, vpH * 0.5),
                innerRadius: innerR,
                outerRadius: outerR,
                segmentCount: UInt32(reusableSegments.count),
                gapPixels: reusableSegments.count > 1 ? 2.5 : 0.0
            )

            encoder.setRenderPipelineState(engine.donutPipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<DonutUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<DonutUniforms>.stride, index: 0)
            encoder.setFragmentBuffer(sBuf, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        return .encoded(segmentSlot: segmentSlot)
    }
}
