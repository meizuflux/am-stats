import AppKit
import MetalKit

/// Continuous Liquid Glass timeline Metal hero view synchronized to `ImportPhase`.
/// Visual accompaniment only; adjacent status labels own progress and accessibility.
@MainActor
final class ImportFlowView: NSView, MTKViewDelegate {
    private var canvas: MTKView?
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

    private var effectiveReduceMotion: Bool {
        reduceMotionOverride ?? Motion.systemReduceMotion
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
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

    /// Executes one offscreen GPU render pass of the import hero shader without requiring a window.
    func renderOffscreen(size: CGSize) -> Bool {
        let width = max(1, Int(ceil(size.width)))
        let height = max(1, Int(ceil(size.height)))
        guard let engine = MetalChartEngine.shared,
              let pipeline = engine.importPipeline else {
            return false
        }

        let textureDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        textureDesc.usage = [.renderTarget]
        guard let texture = engine.device.makeTexture(descriptor: textureDesc),
              let commandBuffer = engine.commandQueue.makeCommandBuffer() else {
            return false
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            return false
        }

        var uniforms = currentUniformsForTesting()
        uniforms.viewportSize = SIMD2<Float>(Float(width), Float(height))
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ImportHeroUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ImportHeroUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        return commandBuffer.status == .completed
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
        let onScreen = !isHiddenOrHasHiddenAncestor && window?.occlusionState.contains(.visible) == true
        guard onScreen,
              let engine = MetalChartEngine.shared,
              engine.importPipeline != nil else {
            canvas?.isPaused = true
            canvas?.isHidden = true
            needsDisplay = true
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
        canvas?.isHidden = false
        if shouldAnimate {
            canvas?.enableSetNeedsDisplay = false
            canvas?.preferredFramesPerSecond = 60
            canvas?.isPaused = false
        } else {
            canvas?.isPaused = true
            canvas?.enableSetNeedsDisplay = true
            canvas?.setNeedsDisplay(canvas?.bounds ?? bounds)
        }
    }

    override func layout() {
        super.layout()
        if let canvas, !canvas.isHidden, canvas.isPaused {
            canvas.setNeedsDisplay(canvas.bounds)
        }
    }

    // MARK: - CoreGraphics Static Fallback (Reduce Motion / Offscreen / Non-Metal)

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard canvas?.isHidden != false, bounds.width > 0, bounds.height > 0 else { return }

        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()

        let scale = currentPhase == .select
            ? max(min(bounds.height * 0.56, bounds.width * 0.44), 1.0)
            : max(min(bounds.height / 2.08, bounds.width / 4.75), 1.0)
        // Flip into top-left-origin scaled coordinates centered at bounds.mid so geometry matches Metal shader.
        ctx.translateBy(x: bounds.midX, y: bounds.midY)
        ctx.scaleBy(x: scale, y: -scale)

        let core = isFailed ? Theme.onboardingFailureText : Theme.raspberry
        let soft = isFailed ? (Theme.onboardingFailureText.blended(withFraction: 0.25, of: .white) ?? Theme.onboardingFailureText) : Theme.raspberrySoft
        let peak = isFailed ? (Theme.onboardingFailureText.blended(withFraction: 0.45, of: .white) ?? Theme.onboardingFailureText) : Theme.raspberryDeep

        if currentPhase == .select {
            drawFallbackSelectFile(in: ctx, core: core, soft: soft, peak: peak)
        } else {
            let fillFraction: CGFloat = currentPhase == .ready ? 1.0 : min(1, max(0.28, 0.28 + 0.64 * CGFloat(targetProgress)))
            drawFallbackTimelineGrid(
                in: ctx,
                fillFraction: fillFraction,
                showBadge: currentPhase == .ready || isFailed,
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

    private func drawFallbackSelectFile(in ctx: CGContext, core: NSColor, soft: NSColor, peak: NSColor) {
        let docRect = CGRect(x: -0.58, y: -0.72, width: 1.16, height: 1.44)
        drawRoundedRect(
            in: ctx,
            rect: docRect,
            radius: 0.13,
            fill: NSColor(hex: 0x2F2F34).withAlphaComponent(0.84),
            stroke: NSColor.white.withAlphaComponent(0.22),
            lineWidth: 0.018
        )

        let heights: [CGFloat] = [0.15, 0.28, 0.41, 0.28, 0.15]
        let spacing: CGFloat = 0.128
        let halfW: CGFloat = 0.037
        for (idx, hh) in heights.enumerated() {
            let x = (CGFloat(idx) - 2.0) * spacing
            let color = idx == 2 ? peak : (idx == 1 || idx == 3 ? soft : core)
            let rect = CGRect(x: x - halfW, y: 0.07 - hh, width: halfW * 2, height: hh * 2)
            drawRoundedRect(in: ctx, rect: rect, radius: halfW, fill: color)
        }
    }

    private func drawFallbackTimelineGrid(
        in ctx: CGContext,
        fillFraction: CGFloat,
        showBadge: Bool,
        core: NSColor,
        soft: NSColor,
        peak: NSColor
    ) {
        let cols = 12
        let rows = 5
        let pitchX: CGFloat = 0.32
        let pitchY: CGFloat = 0.255
        let halfW: CGFloat = 0.128
        let halfH: CGFloat = 0.098
        let gridWidth = CGFloat(cols) * pitchX
        let originX = -gridWidth * 0.5
        let originY: CGFloat = -0.46
        let headerY: CGFloat = -0.68
        let dividerY: CGFloat = -0.555

        // Sticky top header pills + hairline divider.
        for col in 0..<cols {
            let cx = originX + (CGFloat(col) + 0.5) * pitchX
            let pillFill = fillFraction >= 0.99
                ? soft.withAlphaComponent(0.55)
                : NSColor(hex: 0x383840).withAlphaComponent(0.75)
            drawRoundedRect(
                in: ctx,
                rect: CGRect(x: cx - 0.112, y: headerY - 0.022, width: 0.224, height: 0.044),
                radius: 0.011,
                fill: pillFill
            )
        }
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
        ctx.setLineWidth(0.012)
        ctx.move(to: CGPoint(x: originX, y: dividerY))
        ctx.addLine(to: CGPoint(x: originX + gridWidth, y: dividerY))
        ctx.strokePath()

        // 12x5 timeline blocks filled in reading order.
        let litCount = Int(round(fillFraction * CGFloat(cols * rows)))
        for row in 0..<rows {
            for col in 0..<cols {
                let order = row * cols + col
                let cx = originX + (CGFloat(col) + 0.5) * pitchX
                let cy = originY + (CGFloat(row) + 0.5) * pitchY
                let seed = deterministicSeed(col + 5, row + 11)
                let fill: NSColor
                if order < litCount {
                    if seed <= 0.16 {
                        fill = NSColor(hex: 0x2A2327)
                    } else {
                        let heat = min(1, max(0, 0.18 + 0.62 * ((seed - 0.16) / 0.84) + 0.22 * CGFloat(col) / CGFloat(cols - 1)))
                        fill = heatNSColor(heat, core: core, soft: soft, peak: peak)
                    }
                } else {
                    fill = NSColor(hex: 0x202024).withAlphaComponent(0.65)
                }
                drawRoundedRect(
                    in: ctx,
                    rect: CGRect(x: cx - halfW, y: cy - halfH, width: halfW * 2, height: halfH * 2),
                    radius: 0.036,
                    fill: fill
                )
            }
        }

        if showBadge {
            let badgeCenter = CGPoint(x: originX + gridWidth - 0.04, y: 0.72)
            let r: CGFloat = 0.25
            let accent = isFailed ? Theme.onboardingFailureText : core
            ctx.setFillColor(Theme.canvas.cgColor)
            ctx.fillEllipse(in: CGRect(x: badgeCenter.x - r - 0.05, y: badgeCenter.y - r - 0.05, width: (r + 0.05) * 2, height: (r + 0.05) * 2))
            ctx.setFillColor(accent.cgColor)
            ctx.fillEllipse(in: CGRect(x: badgeCenter.x - r, y: badgeCenter.y - r, width: r * 2, height: r * 2))

            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(0.064)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            if isFailed {
                ctx.move(to: CGPoint(x: badgeCenter.x - 0.08, y: badgeCenter.y - 0.08))
                ctx.addLine(to: CGPoint(x: badgeCenter.x + 0.08, y: badgeCenter.y + 0.08))
                ctx.move(to: CGPoint(x: badgeCenter.x - 0.08, y: badgeCenter.y + 0.08))
                ctx.addLine(to: CGPoint(x: badgeCenter.x + 0.08, y: badgeCenter.y - 0.08))
            } else {
                ctx.move(to: CGPoint(x: badgeCenter.x - 0.10, y: badgeCenter.y + 0.01))
                ctx.addLine(to: CGPoint(x: badgeCenter.x - 0.022, y: badgeCenter.y + 0.086))
                ctx.addLine(to: CGPoint(x: badgeCenter.x + 0.114, y: badgeCenter.y - 0.076))
            }
            ctx.strokePath()
        }
    }

    // MARK: - MTKViewDelegate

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
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}
