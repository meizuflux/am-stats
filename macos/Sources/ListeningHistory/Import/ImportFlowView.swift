import AppKit
import MetalKit

/// Dedicated CoreGraphics fallback layer (Reduce Motion / offscreen / non-Metal).
/// Kept as a separate child view so it can be hidden cleanly whenever the transparent
/// `MTKView` is active, guaranteeing stale fallback pixels never ghost behind Metal.
@MainActor
private final class ImportFlowFallbackView: NSView {
    var phase: ImportPhase = .select
    var progress: Float = 0
    var isFailed = false

    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              bounds.width > 0, bounds.height > 0 else { return }
        ctx.clear(dirtyRect)
        ctx.saveGState()

        let scale = phase == .select
            ? max(min(bounds.height * 0.56, bounds.width * 0.44), 1.0)
            : max(min(bounds.height / 2.10, bounds.width / 5.40), 1.0)
        // Flip into top-left-origin scaled coordinates centered at bounds.mid so geometry matches Metal shader.
        ctx.translateBy(x: bounds.midX, y: bounds.midY)
        ctx.scaleBy(x: scale, y: -scale)

        let core = isFailed ? Theme.onboardingFailureText : Theme.raspberry
        let soft = isFailed ? (Theme.onboardingFailureText.blended(withFraction: 0.25, of: .white) ?? Theme.onboardingFailureText) : Theme.raspberrySoft
        let peak = isFailed ? (Theme.onboardingFailureText.blended(withFraction: 0.45, of: .white) ?? Theme.onboardingFailureText) : Theme.raspberryDeep

        if phase == .select {
            drawIdleWave(in: ctx, core: core)
        } else {
            let fillFraction: CGFloat = phase == .ready ? 1.0 : min(1, max(0.28, 0.28 + 0.64 * CGFloat(progress)))
            drawTimelineGrid(
                in: ctx,
                fillFraction: fillFraction,
                showFailedBadge: isFailed,
                core: core,
                soft: soft,
                peak: peak
            )
        }

        ctx.restoreGState()
    }

    private func heatNSColor(_ t: CGFloat, core: NSColor, soft: NSColor, peak: NSColor) -> NSColor {
        let low = NSColor(hex: 0x3F1723)
        let mid = NSColor(hex: 0x7E253C)
        let u = min(1, max(0, t))
        if u < 0.35 {
            return low.blended(withFraction: u / 0.35, of: mid) ?? low
        } else if u < 0.72 {
            return mid.blended(withFraction: (u - 0.35) / 0.37, of: core) ?? core
        } else if u < 0.90 {
            return core.blended(withFraction: (u - 0.72) / 0.18, of: soft) ?? soft
        }
        return soft.blended(withFraction: (u - 0.90) / 0.10, of: peak) ?? peak
    }

    private func deterministicSeed(_ x: Int, _ y: Int) -> CGFloat {
        let value = sin(Double(x) * 12.9898 + Double(y) * 78.233) * 43758.5453
        return CGFloat(value - floor(value))
    }

    private func drawRoundedRect(in ctx: CGContext, rect: CGRect, radius: CGFloat, fill: NSColor, stroke: NSColor? = nil, lineWidth: CGFloat = 0.014) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(fill.cgColor)
        ctx.fillPath()
        if let stroke {
            ctx.addPath(path)
            ctx.setStrokeColor(stroke.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokePath()
        }
    }

    // Match the resting curve of the Metal particles when no device is available.
    private func drawIdleWave(in ctx: CGContext, core: NSColor) {
        ctx.saveGState()
        ctx.scaleBy(x: 0.78, y: 0.78)
        ctx.setStrokeColor(core.cgColor)
        ctx.setLineWidth(0.045)
        ctx.setLineCap(.round)
        ctx.beginPath()
        for i in -144...144 {
            let x = CGFloat(i) / 144
            let y = sin(x * 10.4) * exp(-4.3 * x * x) * 0.41
            let point = CGPoint(x: x * 1.12, y: y)
            if i == -144 { ctx.move(to: point) } else { ctx.addLine(to: point) }
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawWaveform(in ctx: CGContext, centerX: CGFloat, scale: CGFloat, core: NSColor, soft: NSColor, peak: NSColor) {
        ctx.saveGState()
        ctx.translateBy(x: centerX, y: 0)
        ctx.scaleBy(x: scale, y: scale)
        let waveHeights: [CGFloat] = [0.22, 0.42, 0.62, 0.42, 0.22]
        let waveSpacing: CGFloat = 0.195
        let waveHalfW: CGFloat = 0.056
        for (idx, hh) in waveHeights.enumerated() {
            let x = (CGFloat(idx) - 2.0) * waveSpacing
            let color = idx == 2 ? peak : (idx == 1 || idx == 3 ? soft : core)
            drawRoundedRect(
                in: ctx,
                rect: CGRect(x: x - waveHalfW, y: -hh, width: waveHalfW * 2, height: hh * 2),
                radius: waveHalfW,
                fill: color
            )
        }
        ctx.restoreGState()
    }

    private func drawTimelineGrid(
        in ctx: CGContext,
        fillFraction: CGFloat,
        showFailedBadge: Bool,
        core: NSColor,
        soft: NSColor,
        peak: NSColor
    ) {
        drawWaveform(in: ctx, centerX: -2.02, scale: 0.84, core: core, soft: soft, peak: peak)

        let cols = 10
        let rows = 5
        let pitchX: CGFloat = 0.295
        let pitchY: CGFloat = 0.255
        let halfW: CGFloat = 0.118
        let halfH: CGFloat = 0.098
        let originX: CGFloat = -0.50
        let gridWidth = CGFloat(cols) * pitchX
        let originY: CGFloat = -0.5 * CGFloat(rows) * pitchY

        // 10x5 timeline blocks filled in bijective random order (zero skipped blocks).
        let litCount = Int(round(fillFraction * CGFloat(cols * rows)))
        for row in 0..<rows {
            for col in 0..<cols {
                let cellLinear = row * cols + col
                let rank = (cellLinear * 23 + 11) % 50
                let cx = originX + (CGFloat(col) + 0.5) * pitchX
                let cy = originY + (CGFloat(row) + 0.5) * pitchY
                let seed = deterministicSeed(col + 5, row + 11)
                let fill: NSColor
                if rank < litCount {
                    let heat = min(1, max(0, 0.18 + 0.62 * seed + 0.20 * CGFloat(col) / CGFloat(cols - 1)))
                    fill = heatNSColor(heat, core: core, soft: soft, peak: peak)
                } else {
                    fill = NSColor(hex: 0x202024).withAlphaComponent(0.56)
                }
                drawRoundedRect(
                    in: ctx,
                    rect: CGRect(x: cx - halfW, y: cy - halfH, width: halfW * 2, height: halfH * 2),
                    radius: 0.034,
                    fill: fill
                )
            }
        }

        if showFailedBadge {
            let badgeCenter = CGPoint(x: originX + gridWidth - 0.04, y: 0.56)
            let r: CGFloat = 0.24
            let accent = Theme.onboardingFailureText
            ctx.setFillColor(Theme.canvas.cgColor)
            ctx.fillEllipse(in: CGRect(x: badgeCenter.x - r - 0.05, y: badgeCenter.y - r - 0.05, width: (r + 0.05) * 2, height: (r + 0.05) * 2))
            ctx.setFillColor(accent.cgColor)
            ctx.fillEllipse(in: CGRect(x: badgeCenter.x - r, y: badgeCenter.y - r, width: r * 2, height: r * 2))

            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(0.062)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.move(to: CGPoint(x: badgeCenter.x - 0.078, y: badgeCenter.y - 0.078))
            ctx.addLine(to: CGPoint(x: badgeCenter.x + 0.078, y: badgeCenter.y + 0.078))
            ctx.move(to: CGPoint(x: badgeCenter.x - 0.078, y: badgeCenter.y + 0.078))
            ctx.addLine(to: CGPoint(x: badgeCenter.x + 0.078, y: badgeCenter.y - 0.078))
            ctx.strokePath()
        }
    }
}

/// Continuous Liquid Glass timeline Metal hero view synchronized to `ImportPhase`.
/// Visual accompaniment only; adjacent status labels own progress and accessibility.
@MainActor
final class ImportFlowView: NSView, MTKViewDelegate {
    private var canvas: MTKView?
    private let fallbackView = ImportFlowFallbackView(frame: .zero)
    private var running = false
    private var start = CACurrentMediaTime()
    private var displayPhase: Float = 0
    private var targetPhase: Float = 0
    private var displayProgress: Float = 0
    private var lastFrame: CFTimeInterval?
    private var reduceMotionOverride: Bool?

    private(set) var currentPhase: ImportPhase = .select
    private(set) var targetProgress: Float = 0
    private(set) var isFailed = false

    var isAnimating: Bool { canvas?.isPaused == false }
    var isFallbackHiddenForTesting: Bool { fallbackView.isHidden }

    private var effectiveReduceMotion: Bool {
        reduceMotionOverride ?? Motion.systemReduceMotion
    }

    override var isOpaque: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        setAccessibilityElement(false)

        fallbackView.frame = bounds
        addSubview(fallbackView)

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self,
            selector: #selector(syncPlayback),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Backward-compatible wrapper mapping step/total progress onto phases `.prepare`...`.build`.
    func setProgress(step: Int, total: Int, running: Bool) {
        let clampedTotal = max(1, total)
        let fraction = min(1, max(0, Float(step) / Float(clampedTotal)))

        if !running && step == 0 {
            setPhase(.select, progress: 0, running: false, failed: false)
            return
        }

        if fraction >= 1.0 && !running {
            setPhase(.ready, progress: 1.0, running: false, failed: false)
            return
        }

        let mappedPhase: ImportPhase
        let subProgress: Float
        if fraction >= 1.0 {
            mappedPhase = .build
            subProgress = 1.0
        } else {
            let scaled = fraction * 4.0
            let bucket = min(3, max(0, Int(scaled)))
            switch bucket {
            case 0: mappedPhase = .prepare
            case 1: mappedPhase = .read
            case 2: mappedPhase = .merge
            default: mappedPhase = .build
            }
            subProgress = min(1, max(0, scaled - Float(bucket)))
        }

        setPhase(mappedPhase, progress: subProgress, running: running, failed: false)
    }

    /// Sets the active import phase, sub-phase progress (`0...1`), playback state, and failure tint.
    func setPhase(_ phase: ImportPhase, progress: Float = 0, running: Bool = true, failed: Bool = false) {
        let clampedProgress = min(1, max(0, progress))
        let wasRunning = self.running
        let wasSelect = currentPhase == .select
        let isSelect = phase == .select

        currentPhase = phase
        targetPhase = phase.shaderPhaseValue
        targetProgress = clampedProgress
        isFailed = failed
        self.running = running

        // Snap immediately when entering a fresh run or crossing between Select emblem and Timeline grid.
        if (running && !wasRunning) || wasSelect != isSelect || !running || effectiveReduceMotion {
            if running && !wasRunning {
                start = CACurrentMediaTime()
            }
            displayPhase = targetPhase
            displayProgress = clampedProgress
            lastFrame = nil
        }

        syncPlayback()
    }

    /// Overrides system Reduce Motion for deterministic testing or previewing.
    func setReduceMotionOverride(_ override: Bool?) {
        reduceMotionOverride = override
        if effectiveReduceMotion {
            displayPhase = targetPhase
            displayProgress = targetProgress
            lastFrame = nil
        }
        syncPlayback()
    }

    /// Returns the exact uniform payload corresponding to the view's current state.
    func currentUniformsForTesting() -> ImportHeroUniforms {
        let elapsedTime: Float = (running && !effectiveReduceMotion) ? Float(max(0, CACurrentMediaTime() - start)) : 0
        let intensity: Float = running ? (isFailed ? 0.58 : 1.0) : 0.88
        return ImportHeroUniforms(
            viewportSize: SIMD2<Float>(Float(max(bounds.width, 1)), Float(max(bounds.height, 1))),
            time: elapsedTime,
            phase: displayPhase,
            stageProgress: displayProgress,
            failed: isFailed ? 1.0 : 0.0,
            intensity: intensity,
            reducedMotion: effectiveReduceMotion ? 1.0 : 0.0
        )
    }

    /// Renders one offscreen GPU frame of the import hero shader and returns the premultiplied RGBA `CGImage`.
    func renderOffscreenCGImage(
        size: CGSize,
        timeOverride: Float? = nil,
        phaseOverride: Float? = nil,
        reducedMotionOverride: Float? = nil
    ) -> CGImage? {
        let width = max(1, Int(ceil(size.width)))
        let height = max(1, Int(ceil(size.height)))
        guard let engine = MetalChartEngine.shared,
              let pipeline = engine.importPipeline else {
            return nil
        }

        let textureDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        textureDesc.usage = [.renderTarget]
        textureDesc.storageMode = .shared
        guard let texture = engine.device.makeTexture(descriptor: textureDesc),
              let commandBuffer = engine.commandQueue.makeCommandBuffer() else {
            return nil
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            return nil
        }

        var uniforms = currentUniformsForTesting()
        uniforms.viewportSize = SIMD2<Float>(Float(width), Float(height))
        if let timeOverride { uniforms.time = timeOverride }
        if let phaseOverride { uniforms.phase = phaseOverride }
        if let reducedMotionOverride { uniforms.reducedMotion = reducedMotionOverride }

        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ImportHeroUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ImportHeroUniforms>.stride, index: 0)
        drawHero(encoder, uniforms: uniforms)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else { return nil }

        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        texture.getBytes(
            &bytes,
            bytesPerRow: bytesPerRow,
            from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0
        )
        // Swap BGRA -> RGBA (premultipliedLast)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let b = bytes[i]
            bytes[i] = bytes[i + 2]
            bytes[i + 2] = b
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// Executes one offscreen GPU render pass of the import hero shader without requiring a window.
    func renderOffscreen(size: CGSize) -> Bool {
        renderOffscreenCGImage(size: size) != nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            center.addObserver(
                self,
                selector: #selector(syncPlayback),
                name: NSWindow.didChangeOcclusionStateNotification,
                object: window
            )
        }
        syncPlayback()
    }

    override func viewDidHide() { super.viewDidHide(); syncPlayback() }
    override func viewDidUnhide() { super.viewDidUnhide(); syncPlayback() }

    @objc private func syncPlayback() {
        fallbackView.phase = currentPhase
        fallbackView.progress = targetProgress
        fallbackView.isFailed = isFailed

        let onScreen = !isHiddenOrHasHiddenAncestor && window?.occlusionState.contains(.visible) == true
        guard onScreen,
              let engine = MetalChartEngine.shared,
              engine.importPipeline != nil else {
            canvas?.isPaused = true
            canvas?.isHidden = true
            fallbackView.frame = bounds
            fallbackView.isHidden = false
            fallbackView.needsDisplay = true
            return
        }
        if canvas == nil {
            let view = MTKView(frame: bounds, device: engine.device)
            view.wantsLayer = true
            view.layer?.isOpaque = false
            view.layer?.backgroundColor = NSColor.clear.cgColor
            view.isPaused = true
            view.enableSetNeedsDisplay = true
            view.autoresizingMask = [.width, .height]
            view.preferredFramesPerSecond = 60
            view.delegate = self
            view.setAccessibilityElement(false)
            view.clearColor = MTLClearColorMake(0, 0, 0, 0)
            addSubview(view)
            canvas = view
        }
        let shouldAnimate = running && !effectiveReduceMotion
        fallbackView.isHidden = true
        canvas?.frame = bounds
        canvas?.isHidden = false
        if shouldAnimate {
            canvas?.enableSetNeedsDisplay = false
            canvas?.preferredFramesPerSecond = currentPhase == .select ? 30 : 60
            canvas?.isPaused = false
        } else {
            canvas?.isPaused = true
            canvas?.enableSetNeedsDisplay = true
            canvas?.setNeedsDisplay(canvas?.bounds ?? bounds)
        }
    }

    override func layout() {
        super.layout()
        if fallbackView.frame != bounds {
            fallbackView.frame = bounds
        }
        if let canvas {
            if canvas.frame != bounds {
                canvas.frame = bounds
            }
            if !canvas.isHidden, canvas.isPaused {
                canvas.setNeedsDisplay(canvas.bounds)
            }
        }
    }

    // MARK: - MTKViewDelegate

    private func drawHero(_ encoder: MTLRenderCommandEncoder, uniforms: ImportHeroUniforms) {
        // Select samples each half of the wave with 144 particles. The timeline uses one quad.
        let particleCount = 2 * 144
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                               instanceCount: uniforms.phase < 0.5 ? particleCount : 1)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard !view.isHidden,
              bounds.width > 0, bounds.height > 0,
              let engine = MetalChartEngine.shared,
              let pipeline = engine.importPipeline,
              let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let buffer = engine.commandQueue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        let animate = running && !view.isPaused && !effectiveReduceMotion
        if animate {
            let now = CACurrentMediaTime()
            let elapsed = min(0.05, max(0.0, now - (lastFrame ?? now)))
            lastFrame = now

            let phaseBlend = Float(1.0 - exp(-elapsed * 10.0))
            let progressBlend = Float(1.0 - exp(-elapsed * 10.0))
            displayPhase += (targetPhase - displayPhase) * phaseBlend
            displayProgress += (targetProgress - displayProgress) * progressBlend
        } else {
            displayPhase = targetPhase
            displayProgress = targetProgress
            lastFrame = nil
        }

        var uniforms = ImportHeroUniforms(
            viewportSize: SIMD2<Float>(Float(bounds.width), Float(bounds.height)),
            time: animate ? Float(max(0, CACurrentMediaTime() - start)) : 0,
            phase: displayPhase,
            stageProgress: displayProgress,
            failed: isFailed ? 1.0 : 0.0,
            intensity: isFailed ? 0.58 : (animate ? 1.0 : 0.88),
            reducedMotion: (effectiveReduceMotion || !animate) ? 1.0 : 0.0
        )

        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ImportHeroUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ImportHeroUniforms>.stride, index: 0)
        drawHero(encoder, uniforms: uniforms)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}
