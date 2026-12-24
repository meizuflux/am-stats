import AppKit
import Metal
import MetalKit
import QuartzCore
import simd

// MARK: - Shared Metal availability & buffers

@MainActor
enum InsightMetalRuntime {
    /// Test seam to simulate a machine where Metal is unavailable.
    static var availabilityOverride: Bool?
    /// Test seam to force Reduce Motion for deterministic spring tests.
    static var reduceMotionOverride: Bool?

    static var reduceMotion: Bool {
        reduceMotionOverride ?? Motion.systemReduceMotion
    }

    static var isAvailable: Bool {
        if let availabilityOverride {
            return availabilityOverride && MetalChartEngine.shared != nil
        }
        return MetalChartEngine.shared != nil
    }

    static var engine: MetalChartEngine? {
        isAvailable ? MetalChartEngine.shared : nil
    }
}

@MainActor
final class InsightMetalBuffers {
    static let shared: InsightMetalBuffers? = {
        guard let engine = MetalChartEngine.shared else { return nil }
        guard let rectRing = MetalChartBufferRing(device: engine.device),
              let ribbonRing = MetalChartBufferRing(device: engine.device) else { return nil }
        return InsightMetalBuffers(rectRing: rectRing, ribbonRing: ribbonRing)
    }()

    let rectRing: MetalChartBufferRing
    let ribbonRing: MetalChartBufferRing

    private init(rectRing: MetalChartBufferRing, ribbonRing: MetalChartBufferRing) {
        self.rectRing = rectRing
        self.ribbonRing = ribbonRing
    }
}

// MARK: - Shared frame driver (one display link only while visible springs run)

@MainActor
final class InsightMetalCoordinator: NSObject {
    static let shared = InsightMetalCoordinator()

    private final class WeakCanvas {
        weak var value: InsightMetalCanvasView?
        init(_ value: InsightMetalCanvasView) { self.value = value }
    }

    private var drivers: [WeakCanvas] = []
    private var displayLink: CADisplayLink?
    private(set) var createdDisplayLinkCount = 0

    var isDisplayLinkActive: Bool { displayLink != nil }
    var activeDriverCount: Int {
        drivers.compactMap(\.value).filter { $0.needsAnimationFrame && $0.engine != nil }.count
    }

    private override init() {
        super.init()
    }

    func addDriver(_ canvas: InsightMetalCanvasView) {
        drivers.removeAll { $0.value == nil || $0.value === canvas }
        if canvas.needsAnimationFrame {
            drivers.append(WeakCanvas(canvas))
        }
        startLinkIfNeeded()
    }

    func removeDriver(_ canvas: InsightMetalCanvasView) {
        drivers.removeAll { $0.value == nil || $0.value === canvas }
        stopLinkIfNeeded()
    }

    private func startLinkIfNeeded() {
        compact()
        guard displayLink == nil else { return }
        guard let anchor = drivers.compactMap(\.value).first(where: { $0.canAnchorDisplayLink }) else { return }
        let link = anchor.displayLink(target: self, selector: #selector(displayLinkTick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        createdDisplayLinkCount += 1
    }

    private func stopLinkIfNeeded() {
        compact()
        guard drivers.isEmpty else { return }
        displayLink?.invalidate()
        displayLink = nil
    }

    private func compact() {
        drivers = drivers.filter { $0.value?.needsAnimationFrame == true }
    }

    @objc private func displayLinkTick(_ link: CADisplayLink) {
        tick(now: CACurrentMediaTime())
    }

    /// Advances every active spring and invalidates the link at settle.
    /// Internal so tests can drive deterministic timestamps without waiting.
    func tick(now: TimeInterval) {
        let current = drivers.compactMap(\.value)
        guard !current.isEmpty else {
            stopLinkIfNeeded()
            return
        }
        for canvas in current where canvas.needsAnimationFrame {
            if canvas.isEffectivelyVisible {
                canvas.advanceFrame(to: now)
            } else {
                canvas.pauseAnimationForVisibility()
            }
        }
        compact()
        stopLinkIfNeeded()
    }
}

/// Shared scene output for one canvas frame.
struct InsightMetalScene {
    var rects: [RectInstance] = []
    var ribbons: [RibbonInstance] = []
    var busy: Bool = false
}

// MARK: - Shared on-demand Metal canvas

@MainActor
class InsightMetalCanvasView: NSView, MTKViewDelegate {
    let engine: MetalChartEngine?
    private let buffers: InsightMetalBuffers?
    let canvasBackground: SIMD4<Float>

    private var metalViewStorage: MTKView?
    private var observedClip: NSView?
    private var cachedLayoutSize: CGSize = .zero
    private var lastVisible = false
    private var redrawScheduled = false
    private var needsDrawWhenVisible = false
    private var pendingBusyRetry = false

    private(set) var drawCount = 0
    private(set) var lastDrawStatus = "idle"
    private(set) var redrawRequestCount = 0
    private(set) var skippedBusyFrameCount = 0
    private(set) var attachedMetalViewCount = 0

    var hasPendingRedraw: Bool { needsDrawWhenVisible || pendingBusyRetry }
    var hasAttachedMetalView: Bool { metalViewStorage != nil }
    var metalView: MTKView? { metalViewStorage }
    var needsAnimationFrame: Bool { false }
    var canAnchorDisplayLink: Bool { window != nil && !isHiddenOrHasHiddenAncestor }
    var supportsMetal: Bool { engine != nil && buffers != nil }

    override var isFlipped: Bool { true }

    init(frame frameRect: NSRect, background: SIMD4<Float> = InsightMetalPalette.surface) {
        let runtimeEngine = InsightMetalRuntime.engine
        self.engine = runtimeEngine
        self.buffers = runtimeEngine == nil ? nil : InsightMetalBuffers.shared
        self.canvasBackground = background
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(
            srgbRed: CGFloat(background.x),
            green: CGFloat(background.y),
            blue: CGFloat(background.z),
            alpha: 1
        ).cgColor
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) {
        fatalError("InsightMetalCanvasView does not support NSCoder")
    }

    // MARK: Subclass hooks

    func makeScene(time: TimeInterval) -> InsightMetalScene {
        InsightMetalScene()
    }

    func advanceFrame(to time: TimeInterval) {}

    func pauseAnimationForVisibility() {}

    func layoutDidChange() {}

    func visibilityBecameVisible() {}

    func visibilityBecameHidden() {}

    // MARK: Visibility and lifecycle

    var isEffectivelyVisible: Bool {
        guard window != nil, !isHiddenOrHasHiddenAncestor,
              bounds.width > 0.5, bounds.height > 0.5 else { return false }
        if let scroll = enclosingScrollView {
            let rect = convert(bounds, to: scroll.contentView)
            if !rect.intersects(scroll.contentView.bounds.insetBy(dx: 0, dy: -0.5)) { return false }
        }
        return true
    }

    private func observeScrollClipIfNeeded() {
        if let observedClip {
            NotificationCenter.default.removeObserver(
                self, name: NSView.boundsDidChangeNotification, object: observedClip
            )
        }
        observedClip = nil
        guard let clip = enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        observedClip = clip
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clipBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: clip
        )
    }

    @objc private func clipBoundsDidChange(_ notification: Notification) {
        refreshVisibility()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            if let observedClip {
                NotificationCenter.default.removeObserver(
                    self, name: NSView.boundsDidChangeNotification, object: observedClip
                )
            }
            observedClip = nil
        } else {
            observeScrollClipIfNeeded()
        }
        refreshVisibility()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if observedClip == nil { observeScrollClipIfNeeded() }
        refreshVisibility()
    }

    override func viewDidHide() {
        super.viewDidHide()
        refreshVisibility()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        refreshVisibility()
    }

    override func layout() {
        super.layout()
        if bounds.size != cachedLayoutSize {
            cachedLayoutSize = bounds.size
            metalViewStorage?.frame = bounds
            layoutDidChange()
            refreshVisibility()
            if bounds.width > 0.5, bounds.height > 0.5 {
                requestRedraw()
            }
        } else {
            layoutDidChange()
        }
    }

    func refreshVisibility() {
        let visible = isEffectivelyVisible
        if visible != lastVisible {
            lastVisible = visible
            if visible {
                attachMetalViewIfNeeded()
                needsDrawWhenVisible = false
                visibilityBecameVisible()
                requestRedraw()
            } else {
                redrawScheduled = false
                pendingBusyRetry = false
                if window != nil { needsDrawWhenVisible = true }
                visibilityBecameHidden()
            }
        } else if visible, needsDrawWhenVisible {
            needsDrawWhenVisible = false
            requestRedraw()
        }
    }

    private func attachMetalViewIfNeeded() {
        guard metalViewStorage == nil, let engine else { return }
        let view = MTKView(frame: bounds, device: engine.device)
        view.delegate = self
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.sampleCount = 1
        view.autoResizeDrawable = true
        view.clearColor = clearColor
        view.layer?.isOpaque = true
        view.wantsLayer = true
        view.autoresizingMask = [.width, .height]
        view.frame = bounds
        if let first = subviews.first {
            addSubview(view, positioned: .below, relativeTo: first)
        } else {
            addSubview(view)
        }
        metalViewStorage = view
        attachedMetalViewCount += 1
    }

    private var clearColor: MTLClearColor {
        MTLClearColor(
            red: Double(canvasBackground.x),
            green: Double(canvasBackground.y),
            blue: Double(canvasBackground.z),
            alpha: 1
        )
    }

    func requestRedraw() {
        guard engine != nil else { return }
        guard isEffectivelyVisible else {
            needsDrawWhenVisible = true
            redrawScheduled = false
            return
        }
        attachMetalViewIfNeeded()
        guard let metalView = metalViewStorage else { return }
        needsDrawWhenVisible = false
        guard !redrawScheduled else { return }
        redrawScheduled = true
        redrawRequestCount += 1
        metalView.setNeedsDisplay(metalView.bounds)
    }

    private func scheduleBusyRetry() {
        skippedBusyFrameCount += 1
        pendingBusyRetry = true
        guard window != nil, isEffectivelyVisible else {
            needsDrawWhenVisible = true
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingBusyRetry else { return }
            self.pendingBusyRetry = false
            self.redrawScheduled = false
            self.requestRedraw()
        }
    }

    /// Forces one synchronous frame during verification and preview capture.
    func redrawNow() {
        pendingBusyRetry = false
        needsDrawWhenVisible = false
        redrawScheduled = false
        if metalViewStorage == nil { attachMetalViewIfNeeded() }
        metalViewStorage?.draw()
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        requestRedraw()
    }

    func draw(in view: MTKView) {
        redrawScheduled = false
        needsDrawWhenVisible = false
        guard let engine, let buffers else {
            lastDrawStatus = "no-engine-or-buffers"
            return
        }
        guard view.currentRenderPassDescriptor != nil else {
            lastDrawStatus = "no-pass-descriptor"
            return
        }
        guard view.currentDrawable != nil else {
            lastDrawStatus = "no-drawable"
            return
        }
        guard let descriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable else {
            lastDrawStatus = "descriptor-or-drawable-lost"
            return
        }
        guard let commandBuffer = engine.commandQueue.makeCommandBuffer() else {
            lastDrawStatus = "no-command-buffer"
            return
        }
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            lastDrawStatus = "no-encoder"
            return
        }
        let scene = makeScene(time: CACurrentMediaTime())
        if scene.busy {
            lastDrawStatus = "busy"
            encoder.endEncoding()
            scheduleBusyRetry()
            return
        }
        var rectSlot: Int?
        var ribbonSlot: Int?
        var rectBuffer: MTLBuffer?
        var ribbonBuffer: MTLBuffer?
        if !scene.rects.isEmpty {
            guard let slot = buffers.rectRing.acquire(minimumLength: scene.rects.count * MemoryLayout<RectInstance>.stride),
                  let buffer = buffers.rectRing.buffer(at: slot) else {
                lastDrawStatus = "rect-ring-busy"
                encoder.endEncoding()
                scheduleBusyRetry()
                return
            }
            rectSlot = slot
            rectBuffer = buffer
            scene.rects.withUnsafeBytes { raw in
                if let base = raw.baseAddress { memcpy(buffer.contents(), base, raw.count) }
            }
        }
        if !scene.ribbons.isEmpty {
            guard let slot = buffers.ribbonRing.acquire(minimumLength: scene.ribbons.count * MemoryLayout<RibbonInstance>.stride),
                  let buffer = buffers.ribbonRing.buffer(at: slot) else {
                lastDrawStatus = "ribbon-ring-busy"
                encoder.endEncoding()
                scheduleBusyRetry()
                return
            }
            ribbonSlot = slot
            ribbonBuffer = buffer
            scene.ribbons.withUnsafeBytes { raw in
                if let base = raw.baseAddress { memcpy(buffer.contents(), base, raw.count) }
            }
        }
        encode(scene: scene, rectBuffer: rectBuffer, ribbonBuffer: ribbonBuffer, into: encoder, engine: engine)
        encoder.endEncoding()
        if let rectSlot, !buffers.rectRing.bindCompletion(to: commandBuffer, slot: rectSlot) {
            lastDrawStatus = "rect-ring-bind"
            scheduleBusyRetry()
            return
        }
        if let ribbonSlot, !buffers.ribbonRing.bindCompletion(to: commandBuffer, slot: ribbonSlot) {
            lastDrawStatus = "ribbon-ring-bind"
            scheduleBusyRetry()
            return
        }
        pendingBusyRetry = false
        commandBuffer.present(drawable)
        commandBuffer.commit()
        drawCount += 1
        lastDrawStatus = "drew-\(scene.rects.count)-\(scene.ribbons.count)"
    }

    private func encode(
        scene: InsightMetalScene,
        rectBuffer: MTLBuffer?,
        ribbonBuffer: MTLBuffer?,
        into encoder: MTLRenderCommandEncoder,
        engine: MetalChartEngine
    ) {
        let viewport = SIMD2<Float>(Float(max(bounds.width, 1)), Float(max(bounds.height, 1)))
        var uniforms = ChartUniforms(viewportSize: viewport)
        if let rectBuffer, !scene.rects.isEmpty {
            encoder.setRenderPipelineState(engine.rectPipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<ChartUniforms>.stride, index: 0)
            encoder.setVertexBuffer(rectBuffer, offset: 0, index: 1)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: scene.rects.count
            )
        }
        if let ribbonBuffer, !scene.ribbons.isEmpty {
            encoder.setRenderPipelineState(engine.ribbonPipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<ChartUniforms>.stride, index: 0)
            encoder.setVertexBuffer(ribbonBuffer, offset: 0, index: 1)
            // 40 segments * 2 edge vertices + 2 duplicated end vertices = 82.
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 82, instanceCount: scene.ribbons.count
            )
        }
    }

    /// Offscreen GPU capture used by previews and tests. Uses bounded temporary
    /// buffers instead of the live frame ring so capture never competes with a draw.
    func renderCaptureImage(scale: CGFloat = 2.0, time: TimeInterval? = nil) -> CGImage? {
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
        pass.colorAttachments[0].clearColor = clearColor
        let scene = makeScene(time: time ?? CACurrentMediaTime())
        guard let commandBuffer = engine.commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var rectBuffer: MTLBuffer?
        var ribbonBuffer: MTLBuffer?
        if !scene.rects.isEmpty {
            scene.rects.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    rectBuffer = engine.device.makeBuffer(
                        bytes: base, length: raw.count, options: .storageModeShared
                    )
                }
            }
        }
        if !scene.ribbons.isEmpty {
            scene.ribbons.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    ribbonBuffer = engine.device.makeBuffer(
                        bytes: base, length: raw.count, options: .storageModeShared
                    )
                }
            }
        }
        encode(
            scene: scene, rectBuffer: rectBuffer, ribbonBuffer: ribbonBuffer,
            into: encoder, engine: engine
        )
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        return MetalCaptureHelper.cgImage(from: texture)
    }
}
