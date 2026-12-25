import AppKit
import MetalKit

/// Visual accompaniment only. The adjacent status label owns progress and accessibility.
@MainActor
final class ImportFlowView: NSView, MTKViewDelegate {
    private var canvas: MTKView?
    private var running = false
    private var start = CACurrentMediaTime()
    private var phase: Float = 0
    private var target: Float = 0
    private var lastFrame: CFTimeInterval?
    var isAnimating: Bool { canvas?.isPaused == false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(syncPlayback),
                              name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setProgress(step: Int, total: Int, running: Bool) {
        let nextTarget = min(1, max(0, Float(step) / Float(max(1, total))))
        if running && !self.running && step == 0 {
            start = CACurrentMediaTime()
            phase = 0
            lastFrame = nil
        } else if !running && step == 0 {
            phase = 0
            lastFrame = nil
        } else if running && !self.running {
            lastFrame = nil
        }
        self.running = running
        target = nextTarget
        syncPlayback()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            center.addObserver(self, selector: #selector(syncPlayback),
                               name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        syncPlayback()
    }

    override func viewDidHide() { super.viewDidHide(); syncPlayback() }
    override func viewDidUnhide() { super.viewDidUnhide(); syncPlayback() }

    @objc private func syncPlayback() {
        let visible = running && !isHiddenOrHasHiddenAncestor && window?.occlusionState.contains(.visible) == true
        guard visible, !Motion.systemReduceMotion, let engine = MetalChartEngine.shared,
              engine.importPipeline != nil else {
            canvas?.isPaused = true
            canvas?.isHidden = true
            needsDisplay = true
            return
        }
        if canvas == nil {
            let view = MTKView(frame: bounds, device: engine.device)
            view.isPaused = true
            view.autoresizingMask = [.width, .height]
            view.preferredFramesPerSecond = 30
            view.delegate = self
            view.setAccessibilityElement(false)
            let color = Theme.simdColor(Theme.canvas)
            view.clearColor = MTLClearColorMake(Double(color.x), Double(color.y), Double(color.z), 1)
            addSubview(view)
            canvas = view
        }
        canvas?.isHidden = false
        canvas?.isPaused = false
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard canvas?.isHidden != false else { return }
        Theme.raspberrySoft.setFill()
        for i in 0..<12 {
            let x = bounds.midX + (CGFloat(i) - 5.5) * 12
            NSBezierPath(ovalIn: NSRect(x: x - 3, y: bounds.midY - 3, width: 6, height: 6)).fill()
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard running, !view.isPaused, bounds.width > 0, bounds.height > 0,
              let engine = MetalChartEngine.shared, let pipeline = engine.importPipeline,
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = engine.commandQueue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let now = CACurrentMediaTime()
        let elapsed = now - (lastFrame ?? now)
        lastFrame = now
        phase += (target - phase) * Float(1 - exp(-elapsed * 3))
        var frame = SIMD4(Float(bounds.width), Float(bounds.height), Float(now - start), phase)
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&frame, length: MemoryLayout.size(ofValue: frame), index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1800)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}
