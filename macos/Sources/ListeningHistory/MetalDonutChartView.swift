import AppKit
import Metal
import MetalKit
import QuartzCore
import simd

/// On-demand Metal GPU analytical SDF donut chart with native crisp center readout.
final class MetalDonutChartView: NSView, MTKViewDelegate {
    let mtkView: MTKView
    private let engine: MetalChartEngine?

    private var genres: [GenreStat] = []
    private var totalMilliseconds: Int64 = 0
    private(set) var hoveredGenreKey: String?

    private var segmentRanges: [MetalDonutSegmentRange] = []
    private var segmentBuffer: MTLBuffer?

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
    var onHoverGenreChanged: ((String?) -> Void)?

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
    }

    override func layout() {
        super.layout()
        mtkView.frame = bounds
        let cx = bounds.midX
        let cy = bounds.midY
        let innerW = max(92, min(bounds.width, bounds.height) * 0.64)
        centerTitleLabel.frame = CGRect(x: cx - innerW * 0.5, y: cy - 26, width: innerW, height: 14)
        centerValueLabel.frame = CGRect(x: cx - innerW * 0.5, y: cy - 11, width: innerW, height: 22)
        centerSubLabel.frame = CGRect(x: cx - innerW * 0.5, y: cy + 12, width: innerW, height: 15)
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

    func update(genres: [GenreStat], totalMilliseconds: Int64) {
        let now = CACurrentMediaTime()
        let presented = activeTransition?.sample(at: now).segments ?? segmentRanges

        self.genres = genres
        self.totalMilliseconds = totalMilliseconds
        if let hoveredGenreKey, !genres.contains(where: { $0.key == hoveredGenreKey }) {
            self.hoveredGenreKey = nil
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
        let canAnimate = shouldAnimateTransitions && hasAppliedUpdate && !unchanged
        hasAppliedUpdate = true

        if canAnimate {
            transitionLink?.invalidate()
            transitionLink = nil
            activeTransition = MetalDonutTransition(
                fromSegments: presented,
                toSegments: targetRanges,
                startTime: now
            )
            startTransitionLinkIfNeeded()
        } else {
            settleTransition()
        }

        updateCenterReadout()
        mtkView.revealChartUpdate()
        mtkView.setNeedsDisplay(mtkView.bounds)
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

    func setHoveredGenre(_ key: String?, notify: Bool = false) {
        guard key != hoveredGenreKey else { return }
        hoveredGenreKey = key
        updateCenterReadout()
        mtkView.setNeedsDisplay(mtkView.bounds)
        if notify {
            onHoverGenreChanged?(key)
        }
    }

    func setHoveredGenreKey(_ key: String?, notify: Bool = false) {
        setHoveredGenre(key, notify: notify)
    }

    func redrawNow() {
        mtkView.draw()
    }

    private func updateCenterReadout() {
        if let key = hoveredGenreKey, let g = genres.first(where: { $0.key == key }) {
            centerTitleLabel.stringValue = g.name.uppercased()
            centerTitleLabel.textColor = Theme.genreColor(forKey: g.key, name: g.name)
            centerValueLabel.stringValue = FormatSupport.formatDuration(milliseconds: g.milliseconds)
            centerSubLabel.stringValue = FormatSupport.formatPercent(g.share)
        } else {
            centerTitleLabel.stringValue = "TOTAL"
            centerTitleLabel.textColor = Theme.textTertiary
            centerValueLabel.stringValue = FormatSupport.formatDuration(milliseconds: totalMilliseconds)
            centerSubLabel.stringValue = "\(genres.count) slice\(genres.count == 1 ? "" : "s")"
        }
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

        let hit = displayedSegmentRanges(at: CACurrentMediaTime())
            .first { $0.end - $0.start > 0.0001 && angle >= $0.start && angle <= $0.end }?.key
        setHoveredGenre(hit, notify: true)
    }

    override func mouseExited(with event: NSEvent) {
        setHoveredGenre(nil, notify: true)
    }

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

        encodeDonut(into: encoder, engine: engine)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()

        drawCount += 1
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
        encodeDonut(into: encoder, engine: engine)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        return MetalCaptureHelper.cgImage(from: texture)
    }

    private func encodeDonut(into encoder: MTLRenderCommandEncoder, engine: MetalChartEngine) {
        let vpW = Float(max(bounds.width, 1))
        let vpH = Float(max(bounds.height, 1))
        let outerR = min(vpW, vpH) * 0.45
        let innerR = outerR * 0.72

        var segments: [DonutSegment] = []
        segments.reserveCapacity(segmentRanges.count)

        let activeHover = hoveredGenreKey
        let displayed = (activeTransition?.sample(at: CACurrentMediaTime()).segments ?? segmentRanges)
            .filter { $0.end - $0.start > 0.0001 }
        for item in displayed {
            let dimmed = activeHover != nil && activeHover != item.key
            segments.append(DonutSegment(
                color: Theme.genreSIMD(forKey: item.key, name: item.name, alpha: dimmed ? 0.25 : 1.0),
                angles: SIMD4<Float>(item.start, item.end, displayed.count > 1 ? 3.5 : 0.0, 0.0)
            ))
        }

        if !segments.isEmpty {
            let byteCount = segments.count * MemoryLayout<DonutSegment>.stride
            if segmentBuffer == nil || segmentBuffer!.length < byteCount {
                segmentBuffer = engine.device.makeBuffer(
                    length: max(byteCount, 16 * MemoryLayout<DonutSegment>.stride),
                    options: .storageModeShared
                )
            }
            if let sBuf = segmentBuffer {
                segments.withUnsafeBytes { ptr in
                    if let base = ptr.baseAddress {
                        memcpy(sBuf.contents(), base, ptr.count)
                    }
                }
                var uniforms = DonutUniforms(
                    viewportSize: SIMD2<Float>(vpW, vpH),
                    center: SIMD2<Float>(vpW * 0.5, vpH * 0.5),
                    innerRadius: innerR,
                    outerRadius: outerR,
                    segmentCount: UInt32(segments.count),
                    gapPixels: segments.count > 1 ? 2.5 : 0.0
                )

                encoder.setRenderPipelineState(engine.donutPipeline)
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<DonutUniforms>.stride, index: 0)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<DonutUniforms>.stride, index: 0)
                encoder.setFragmentBuffer(sBuf, offset: 0, index: 1)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }
    }
}
