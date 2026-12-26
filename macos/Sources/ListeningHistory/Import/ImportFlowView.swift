import AppKit
import MetalKit

/// 6-phase Liquid Glass crimson Metal hero view synchronized to `ImportPhase`.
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
        let wasRunning = self.running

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

        if running && !wasRunning && step == 0 {
            start = CACurrentMediaTime()
            displayPhase = mappedPhase.shaderPhaseValue
            displayProgress = 0
            lastFrame = nil
        }

        setPhase(mappedPhase, progress: subProgress, running: running, failed: false)
    }

    /// Sets the active import phase, sub-phase progress (`0...1`), playback state, and failure tint.
    func setPhase(_ phase: ImportPhase, progress: Float = 0, running: Bool = true, failed: Bool = false) {
        let clampedProgress = min(1, max(0, progress))
        let enteringFresh = running && !self.running && phase == .select

        currentPhase = phase
        targetPhase = phase.shaderPhaseValue
        targetProgress = clampedProgress
        isFailed = failed
        self.running = running

        if enteringFresh {
            start = CACurrentMediaTime()
            displayPhase = targetPhase
            displayProgress = clampedProgress
            lastFrame = nil
        } else if !running || effectiveReduceMotion {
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
        let intensity: Float = running ? (isFailed ? 0.58 : 1.0) : 0.78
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

    // MARK: - CoreGraphics Static Fallback (Reduce Motion / Paused / Non-Metal)

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard canvas?.isHidden != false, bounds.width > 0, bounds.height > 0 else { return }

        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()

        let scale = currentPhase == .select
            ? max(min(bounds.height * 0.54, bounds.width * 0.42), 1.0)
            : max(min(bounds.height * 0.50, bounds.width * 0.195), 1.0)
        // Flip into top-left-origin scaled coordinates centered at bounds.mid so geometry matches Metal shader.
        ctx.translateBy(x: bounds.midX, y: bounds.midY)
        ctx.scaleBy(x: scale, y: -scale)

        let core = isFailed ? Theme.onboardingFailureText : Theme.raspberry
        let soft = isFailed ? (Theme.onboardingFailureText.blended(withFraction: 0.25, of: .white) ?? Theme.onboardingFailureText) : Theme.raspberrySoft
        let peak = isFailed ? (Theme.onboardingFailureText.blended(withFraction: 0.45, of: .white) ?? Theme.onboardingFailureText) : Theme.raspberryDeep

        switch currentPhase {
        case .select:
            drawFallbackWaveform(in: ctx, center: .zero, scale: 1.0, core: core, soft: soft, peak: peak, medallion: true)
        case .prepare:
            drawFallbackPrepare(in: ctx, core: core, soft: soft, peak: peak)
        case .read:
            drawFallbackRead(in: ctx, core: core, soft: soft, peak: peak)
        case .merge:
            drawFallbackMerge(in: ctx, core: core, soft: soft, peak: peak)
        case .build:
            drawFallbackBuild(in: ctx, core: core, soft: soft, peak: peak)
        case .ready:
            drawFallbackReady(in: ctx, core: core, soft: soft, peak: peak)
        }

        ctx.restoreGState()
    }

    private func heatNSColor(_ t: CGFloat, core: NSColor, soft: NSColor, peak: NSColor) -> NSColor {
        let low = NSColor(hex: 0x4A1928)
        let mid = NSColor(hex: 0x6F2037)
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

    private func drawFallbackWaveform(
        in ctx: CGContext,
        center: CGPoint,
        scale: CGFloat,
        core: NSColor,
        soft: NSColor,
        peak: NSColor,
        medallion: Bool
    ) {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: scale, y: scale)

        // Subtle crimson halo.
        let haloRect = CGRect(x: -1.15, y: -1.15, width: 2.30, height: 2.30)
        ctx.setFillColor(core.withAlphaComponent(0.11).cgColor)
        ctx.fillEllipse(in: haloRect)

        if medallion {
            let disc = CGRect(x: -0.84, y: -0.84, width: 1.68, height: 1.68)
            ctx.setFillColor(NSColor(hex: 0x20181C).withAlphaComponent(0.72).cgColor)
            ctx.fillEllipse(in: disc)
            ctx.setStrokeColor(soft.withAlphaComponent(0.28).cgColor)
            ctx.setLineWidth(0.018)
            ctx.strokeEllipse(in: disc)
        }

        let heights: [CGFloat] = [0.23, 0.40, 0.56, 0.39, 0.21]
        let spacing: CGFloat = 0.185
        let halfW: CGFloat = 0.056
        for (idx, hh) in heights.enumerated() {
            let x = (CGFloat(idx) - 2.0) * spacing
            let color = idx == 2 ? peak : (idx == 1 || idx == 3 ? soft : core)
            let rect = CGRect(x: x - halfW, y: -hh, width: halfW * 2, height: hh * 2)
            drawRoundedRect(in: ctx, rect: rect, radius: halfW, fill: color)
        }
        ctx.restoreGState()
    }

    private func drawFallbackPrepare(in ctx: CGContext, core: NSColor, soft: NSColor, peak: NSColor) {
        drawFallbackWaveform(in: ctx, center: CGPoint(x: -1.62, y: 0), scale: 0.82, core: core, soft: soft, peak: peak, medallion: false)

        // Directional flow rail and chevrons.
        ctx.setStrokeColor(soft.withAlphaComponent(0.32).cgColor)
        ctx.setLineWidth(0.022)
        ctx.move(to: CGPoint(x: -0.84, y: 0))
        ctx.addLine(to: CGPoint(x: 0.46, y: 0))
        ctx.strokePath()

        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(0.036)
        for (idx, cx) in [-0.52 as CGFloat, -0.14, 0.24].enumerated() {
            ctx.setStrokeColor(peak.withAlphaComponent(0.50 + CGFloat(idx) * 0.22).cgColor)
            ctx.move(to: CGPoint(x: cx - 0.11, y: -0.11))
            ctx.addLine(to: CGPoint(x: cx, y: 0))
            ctx.addLine(to: CGPoint(x: cx - 0.11, y: 0.11))
            ctx.strokePath()
        }

        // Scattered tiles on right.
        let tiles: [(CGFloat, CGFloat)] = [
            (0.92, -0.34), (1.24, -0.46), (1.58, -0.28), (1.94, -0.40),
            (0.84, 0.04), (1.18, -0.06), (1.52, 0.12), (1.88, -0.04),
            (1.02, 0.40), (1.38, 0.34), (1.74, 0.44), (2.14, 0.18)
        ]
        let litCutoff = Int(ceil((0.25 + 0.75 * CGFloat(targetProgress)) * CGFloat(tiles.count)))
        for (idx, pt) in tiles.enumerated() {
            let seed = deterministicSeed(idx, 7)
            let halfS: CGFloat = 0.072 + 0.022 * seed
            let fill = idx < litCutoff ? heatNSColor(0.32 + 0.62 * seed, core: core, soft: soft, peak: peak) : NSColor(hex: 0x261B20)
            drawRoundedRect(
                in: ctx,
                rect: CGRect(x: pt.0 - halfS, y: pt.1 - halfS, width: halfS * 2, height: halfS * 2),
                radius: 0.026,
                fill: fill
            )
        }
    }

    private func drawFallbackRead(in ctx: CGContext, core: NSColor, soft: NSColor, peak: NSColor) {
        drawFallbackWaveform(in: ctx, center: CGPoint(x: -2.06, y: 0), scale: 0.74, core: core, soft: soft, peak: peak, medallion: false)

        for i in 0..<8 {
            let u = 0.14 + CGFloat(i) * 0.105
            let sx = -1.46 + u * 1.12
            let lane = (CGFloat(i) - 3.5) / 3.5
            let sy = sin(u * .pi) * lane * 0.34
            drawRoundedRect(
                in: ctx,
                rect: CGRect(x: sx - 0.044, y: sy - 0.034, width: 0.088, height: 0.068),
                radius: 0.016,
                fill: i.isMultiple(of: 2) ? soft : core
            )
        }

        // Dense 12x5 horizontal record matrix.
        let cols = 12
        let rows = 5
        let pitch: CGFloat = 0.212
        let halfCell: CGFloat = 0.078
        let plateW = CGFloat(cols) * pitch + 0.22
        let plateH = CGFloat(rows) * pitch + 0.22
        drawRoundedRect(
            in: ctx,
            rect: CGRect(x: 1.06 - plateW * 0.5, y: -plateH * 0.5, width: plateW, height: plateH),
            radius: 0.11,
            fill: NSColor(hex: 0x1A171B).withAlphaComponent(0.84),
            stroke: NSColor.white.withAlphaComponent(0.11)
        )

        let frontier = 0.28 + 0.72 * CGFloat(targetProgress)
        let originX = 1.06 - CGFloat(cols) * pitch * 0.5
        let originY = -CGFloat(rows) * pitch * 0.5
        for c in 0..<cols {
            let isLit = (CGFloat(c) + 0.5) / CGFloat(cols) <= frontier
            for r in 0..<rows {
                let cx = originX + (CGFloat(c) + 0.5) * pitch
                let cy = originY + (CGFloat(r) + 0.5) * pitch
                let seed = deterministicSeed(c + 11, r + 4)
                let fill = isLit ? heatNSColor(0.28 + 0.64 * seed, core: core, soft: soft, peak: peak) : NSColor(hex: 0x261F23)
                drawRoundedRect(
                    in: ctx,
                    rect: CGRect(x: cx - halfCell, y: cy - halfCell, width: halfCell * 2, height: halfCell * 2),
                    radius: 0.024,
                    fill: fill
                )
            }
        }
    }

    private func drawFallbackMerge(in ctx: CGContext, core: NSColor, soft: NSColor, peak: NSColor) {
        ctx.setStrokeColor(soft.withAlphaComponent(0.24).cgColor)
        ctx.setLineWidth(0.02)
        ctx.move(to: CGPoint(x: -1.6, y: 0))
        ctx.addLine(to: CGPoint(x: 1.6, y: 0))
        ctx.strokePath()

        let centers: [(CGFloat, CGFloat)] = [(-1.42, 0.84), (0, 1.0), (1.42, 0.84)]
        for (ci, info) in centers.enumerated() {
            let sc = info.1
            let pitch = 0.242 * sc
            let halfCell = 0.094 * sc
            let gridSize = 4.0 * pitch
            let plateSize = gridSize + 0.16 * sc
            drawRoundedRect(
                in: ctx,
                rect: CGRect(x: info.0 - plateSize * 0.5, y: -plateSize * 0.5, width: plateSize, height: plateSize),
                radius: 0.09 * sc,
                fill: NSColor(hex: 0x1C181B).withAlphaComponent(0.84),
                stroke: soft.withAlphaComponent(ci == 1 ? 0.30 : 0.18)
            )

            let originX = info.0 - gridSize * 0.5
            let originY = -gridSize * 0.5
            for x in 0..<4 {
                for y in 0..<4 {
                    let seed = deterministicSeed(x + ci * 7, y + ci * 3)
                    let cx = originX + (CGFloat(x) + 0.5) * pitch
                    let cy = originY + (CGFloat(y) + 0.5) * pitch
                    let fill = heatNSColor((ci == 1 ? 0.36 : 0.24) + seed * 0.62, core: core, soft: soft, peak: peak)
                    drawRoundedRect(
                        in: ctx,
                        rect: CGRect(x: cx - halfCell, y: cy - halfCell, width: halfCell * 2, height: halfCell * 2),
                        radius: 0.026 * sc,
                        fill: fill
                    )
                }
            }
        }
    }

    private func drawFallbackBuild(in ctx: CGContext, core: NSColor, soft: NSColor, peak: NSColor) {
        // Dual plates.
        drawRoundedRect(
            in: ctx,
            rect: CGRect(x: -2.54, y: -0.66, width: 2.32, height: 1.32),
            radius: 0.12,
            fill: NSColor(hex: 0x1A171B).withAlphaComponent(0.84),
            stroke: NSColor.white.withAlphaComponent(0.12)
        )
        drawRoundedRect(
            in: ctx,
            rect: CGRect(x: 0.22, y: -0.66, width: 2.32, height: 1.32),
            radius: 0.12,
            fill: NSColor(hex: 0x1A171B).withAlphaComponent(0.84),
            stroke: NSColor.white.withAlphaComponent(0.12)
        )

        // Left: 9x5 calendar intensity heatmap.
        let fillProg = 0.28 + 0.72 * CGFloat(targetProgress)
        let pitchX: CGFloat = 0.222
        let pitchY: CGFloat = 0.214
        let originX: CGFloat = -1.38 - 9.0 * pitchX * 0.5
        let originY: CGFloat = -5.0 * pitchY * 0.5
        for c in 0..<9 {
            for r in 0..<5 {
                let diag = (CGFloat(c) * 0.72 + CGFloat(r) * 0.28) / 8.0
                let isLit = diag <= fillProg
                let seed = deterministicSeed(c + 5, r + 13)
                let fill = isLit ? heatNSColor(0.20 + 0.78 * seed, core: core, soft: soft, peak: peak) : NSColor(hex: 0x261F23)
                let cx = originX + (CGFloat(c) + 0.5) * pitchX
                let cy = originY + (CGFloat(r) + 0.5) * pitchY
                drawRoundedRect(
                    in: ctx,
                    rect: CGRect(x: cx - 0.084, y: cy - 0.080, width: 0.168, height: 0.160),
                    radius: 0.024,
                    fill: fill
                )
            }
        }

        // Divider hairline.
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(0.014)
        ctx.move(to: CGPoint(x: 0, y: -0.58))
        ctx.addLine(to: CGPoint(x: 0, y: 0.58))
        ctx.strokePath()

        // Right: sparkline with soft vertical area fill and nodes.
        let knots: [CGFloat] = [0.34, 0.20, 0.30, -0.02, 0.10, -0.32, -0.14, -0.38]
        let xStart: CGFloat = 0.44
        let xSpan: CGFloat = 1.88
        let drawEndT = 0.35 + 0.65 * CGFloat(targetProgress)
        let lastIdx = max(1, Int(ceil(drawEndT * CGFloat(knots.count - 1))))

        let area = CGMutablePath()
        area.move(to: CGPoint(x: xStart, y: 0.48))
        for i in 0...lastIdx {
            let x = xStart + (CGFloat(i) / CGFloat(knots.count - 1)) * xSpan
            area.addLine(to: CGPoint(x: x, y: knots[i]))
        }
        let endX = xStart + (CGFloat(lastIdx) / CGFloat(knots.count - 1)) * xSpan
        area.addLine(to: CGPoint(x: endX, y: 0.48))
        area.closeSubpath()
        ctx.addPath(area)
        ctx.setFillColor(core.withAlphaComponent(0.22).cgColor)
        ctx.fillPath()

        let strokePath = CGMutablePath()
        for i in 0...lastIdx {
            let pt = CGPoint(x: xStart + (CGFloat(i) / CGFloat(knots.count - 1)) * xSpan, y: knots[i])
            if i == 0 { strokePath.move(to: pt) } else { strokePath.addLine(to: pt) }
        }
        ctx.addPath(strokePath)
        ctx.setStrokeColor(peak.cgColor)
        ctx.setLineWidth(0.044)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        for idx in [1, 3, 5, 6, 7] where idx <= lastIdx {
            let pt = CGPoint(x: xStart + (CGFloat(idx) / CGFloat(knots.count - 1)) * xSpan, y: knots[idx])
            ctx.setFillColor(peak.cgColor)
            ctx.fillEllipse(in: CGRect(x: pt.x - 0.052, y: pt.y - 0.052, width: 0.104, height: 0.104))
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.92).cgColor)
            ctx.fillEllipse(in: CGRect(x: pt.x - 0.024, y: pt.y - 0.024, width: 0.048, height: 0.048))
        }
    }

    private func drawFallbackReady(in ctx: CGContext, core: NSColor, soft: NSColor, peak: NSColor) {
        let cols = 10
        let rows = 5
        let pitchX: CGFloat = 0.282
        let pitchY: CGFloat = 0.228
        let plateW = CGFloat(cols) * pitchX + 0.32
        let plateH = CGFloat(rows) * pitchY + 0.28
        drawRoundedRect(
            in: ctx,
            rect: CGRect(x: -plateW * 0.5, y: -0.02 - plateH * 0.5, width: plateW, height: plateH),
            radius: 0.14,
            fill: NSColor(hex: 0x1B171C).withAlphaComponent(0.88),
            stroke: soft.withAlphaComponent(0.30)
        )

        let originX = -CGFloat(cols) * pitchX * 0.5
        let originY = -0.02 - CGFloat(rows) * pitchY * 0.5
        for c in 0..<cols {
            for r in 0..<rows {
                let seed = deterministicSeed(c + 19, r + 3)
                let cx = originX + (CGFloat(c) + 0.5) * pitchX
                let cy = originY + (CGFloat(r) + 0.5) * pitchY
                drawRoundedRect(
                    in: ctx,
                    rect: CGRect(x: cx - 0.108, y: cy - 0.084, width: 0.216, height: 0.168),
                    radius: 0.028,
                    fill: heatNSColor(0.24 + 0.76 * seed, core: core, soft: soft, peak: peak)
                )
            }
        }

        // Circular checkmark badge in lower-right corner.
        let badgeCenter = CGPoint(x: 1.42, y: 0.48)
        let r: CGFloat = 0.30
        let accent = isFailed ? Theme.onboardingFailureText : Theme.onboardingSuccessText
        ctx.setFillColor(Theme.canvas.cgColor)
        ctx.fillEllipse(in: CGRect(x: badgeCenter.x - r - 0.055, y: badgeCenter.y - r - 0.055, width: (r + 0.055) * 2, height: (r + 0.055) * 2))
        ctx.setFillColor(accent.withAlphaComponent(0.24).cgColor)
        ctx.fillEllipse(in: CGRect(x: badgeCenter.x - r - 0.09, y: badgeCenter.y - r - 0.09, width: (r + 0.09) * 2, height: (r + 0.09) * 2))
        let badgeDeep = isFailed ? NSColor(hex: 0x5C221E) : NSColor(hex: 0x1E5E3E)
        ctx.setFillColor((accent.blended(withFraction: 0.32, of: badgeDeep) ?? accent).cgColor)
        ctx.fillEllipse(in: CGRect(x: badgeCenter.x - r, y: badgeCenter.y - r, width: r * 2, height: r * 2))
        ctx.setStrokeColor(accent.cgColor)
        ctx.setLineWidth(0.028)
        ctx.strokeEllipse(in: CGRect(x: badgeCenter.x - r + 0.014, y: badgeCenter.y - r + 0.014, width: (r - 0.014) * 2, height: (r - 0.014) * 2))

        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(0.072)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if isFailed {
            ctx.move(to: CGPoint(x: badgeCenter.x - 0.10, y: badgeCenter.y - 0.10))
            ctx.addLine(to: CGPoint(x: badgeCenter.x + 0.10, y: badgeCenter.y + 0.10))
            ctx.move(to: CGPoint(x: badgeCenter.x - 0.10, y: badgeCenter.y + 0.10))
            ctx.addLine(to: CGPoint(x: badgeCenter.x + 0.10, y: badgeCenter.y - 0.10))
        } else {
            ctx.move(to: CGPoint(x: badgeCenter.x - 0.125, y: badgeCenter.y + 0.015))
            ctx.addLine(to: CGPoint(x: badgeCenter.x - 0.032, y: badgeCenter.y + 0.108))
            ctx.addLine(to: CGPoint(x: badgeCenter.x + 0.145, y: badgeCenter.y - 0.095))
        }
        ctx.strokePath()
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

            let phaseBlend = Float(1.0 - exp(-elapsed * 8.5))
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
