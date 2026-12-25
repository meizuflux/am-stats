import AppKit
import Metal
import MetalKit
import QuartzCore
import simd

// MARK: - Accessibility Elements

final class CalendarJournalAccessibilityElement: NSAccessibilityElement {
    enum Kind: Equatable {
        case month(year: Int, month: Int)
        case day(dayNumber: Int)
    }

    weak var owner: CalendarJournalMetalView?
    let kind: Kind

    init(owner: CalendarJournalMetalView, kind: Kind) {
        self.owner = owner
        self.kind = kind
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityElement(true)
        setAccessibilityParent(owner)
    }

    override func accessibilityFrame() -> NSRect {
        guard Thread.isMainThread, let owner else { return .zero }
        return MainActor.assumeIsolated { [kind] in
            guard let window = owner.window else { return .zero }
            let docRect: CGRect?
            switch kind {
            case .month(let year, let month):
                docRect = owner.monthHeaderDocRect(year: year, month: month)
            case .day(let dayNumber):
                docRect = owner.dayDocRect(dayNumber: dayNumber)
            }
            guard let docRect else { return .zero }
            let viewRect = docRect.offsetBy(dx: 0, dy: -owner.scrollOffsetY)
            return window.convertToScreen(owner.convert(viewRect, to: nil))
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard Thread.isMainThread, let owner else { return false }
        return MainActor.assumeIsolated { [kind] in
            owner.activateAccessibilityElement(kind)
        }
    }
}

// MARK: - Crisp Overlay Layer (Visible Month Headers, Weekdays, Day Numbers)

private final class CalendarJournalOverlayView: NSView {
    weak var owner: CalendarJournalMetalView?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let owner else { return }
        owner.drawOverlays(in: bounds)
    }
}

// MARK: - Virtualized Metal Journal Viewport

/// On-demand Metal renderer for the scrollable physical calendar journal and
/// 3×4 / 4×3 year overview mode. Draws strictly on demand (`isPaused = true`,
/// `enableSetNeedsDisplay = true`); an interaction-only decay timer runs solely
/// while scroll-velocity momentum or hover/selection shimmer settles and stops
/// immediately at rest.
@MainActor
final class CalendarJournalMetalView: NSView, MTKViewDelegate {
    let mtkView: MTKView
    let engine: MetalChartEngine?
    private let dayRing: MetalChartBufferRing?
    private let gapRing: MetalChartBufferRing?
    private let overlayView = CalendarJournalOverlayView()

    private(set) var dataset: CalendarJournalDataset = .empty
    private(set) var mode: CalendarJournalMode = .journal
    private(set) var layoutModel: CalendarJournalLayout = .empty
    private(set) var scrollOffsetY: CGFloat = 0
    private(set) var selectedDayISO: String?
    private(set) var focusedDayNumber: Int?
    private(set) var hoveredDayISO: String?
    private(set) var hoveredMonthIndex: Int?
    private(set) var accentColor: NSColor = Theme.raspberrySoft

    // Interaction-only motion state (decays to zero; zero idle loops at rest).
    private(set) var velocityTracker = CalendarVelocityTracker()
    private(set) var shimmerPhase: Float = 0.0
    private var shimmerActive = false
    nonisolated(unsafe) private var interactionTimer: Timer?
    private var lastTickTime: TimeInterval = 0

    // Reusable instance arrays to avoid per-frame allocations during scrolling.
    private var dayInstances: [CalendarDayInstance] = []
    private var gapInstances: [CalendarGapInstance] = []
    private var trackingArea: NSTrackingArea?
    private var visibleA11yElements: [CalendarJournalAccessibilityElement] = []
    private var lastA11yVisibleRange: Range<Int> = 0..<0
    private var lastA11yDatasetID = 0
    private var datasetGeneration = 0

    // Callbacks
    var onSelectDay: ((String) -> Void)?
    var onClearDay: (() -> Void)?
    var onSelectMonth: ((Int, Int) -> Void)?
    var onHoverText: ((String?) -> Void)?
    var onEscape: (() -> Void)?
    var onRequestRevealDocRect: ((CGRect) -> Void)?

    // Testing & diagnostics seams
    var reduceMotionOverride: Bool?
    private(set) var drawCount = 0
    private(set) var lastUploadedDayCount = 0
    private(set) var lastUploadedGapCount = 0
    private(set) var lastFocusAnnouncement: String?
    var hasActiveAnimationTimer: Bool { interactionTimer != nil }
    var isAnimating: Bool { interactionTimer != nil }
    var scrollVelocity: Float { velocityTracker.velocity }
    var isMotionReduced: Bool {
        reduceMotionOverride ?? AppSettings.shared.shouldReduceMotion()
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        let engine = MetalChartEngine.shared
        let device = engine?.device
        self.engine = engine
        self.mtkView = MTKView(frame: .zero, device: device)
        self.dayRing = device.flatMap { MetalChartBufferRing(device: $0) }
        self.gapRing = device.flatMap { MetalChartBufferRing(device: $0) }
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        let engine = MetalChartEngine.shared
        let device = engine?.device
        self.engine = engine
        self.mtkView = MTKView(frame: .zero, device: device)
        self.dayRing = device.flatMap { MetalChartBufferRing(device: $0) }
        self.gapRing = device.flatMap { MetalChartBufferRing(device: $0) }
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
        mtkView.wantsLayer = true
        mtkView.layer?.isOpaque = true
        addSubview(mtkView)

        overlayView.owner = self
        overlayView.wantsLayer = true
        overlayView.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(overlayView)

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Listening calendar journal")
        focusRingType = .default
        refreshAppearance()
    }

    deinit {
        interactionTimer?.invalidate()
        interactionTimer = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            interactionTimer?.invalidate()
            interactionTimer = nil
            velocityTracker.reset()
            shimmerActive = false
            shimmerPhase = 0
        }
    }

    override func layout() {
        super.layout()
        mtkView.frame = bounds
        overlayView.frame = bounds
        recomputeLayout(force: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    func refreshAppearance() {
        setLayerBackground(Theme.canvas)
        let canvas = Theme.simdColor(Theme.canvas)
        mtkView.clearColor = MTLClearColor(
            red: Double(canvas.x),
            green: Double(canvas.y),
            blue: Double(canvas.z),
            alpha: 1.0
        )
        requestRedraw()
    }

    // MARK: - State Updates

    func configure(
        dataset: CalendarJournalDataset,
        mode: CalendarJournalMode,
        selectedDayISO: String?,
        width: CGFloat? = nil
    ) {
        let dataChanged = dataset != self.dataset
        let modeChanged = mode != self.mode
        self.dataset = dataset
        self.mode = mode
        if dataChanged {
            datasetGeneration &+= 1
            hoveredDayISO = nil
            hoveredMonthIndex = nil
            if let focused = focusedDayNumber, !dataset.validRange.contains(focused) {
                focusedDayNumber = nil
            }
        }
        let selectionChanged = self.selectedDayISO != selectedDayISO
        self.selectedDayISO = selectedDayISO
        if let selectedDayISO, let civil = CivilDate.parseISO(selectedDayISO) {
            focusedDayNumber = civil.dayNumber
        }
        if selectionChanged && selectedDayISO != nil && !isMotionReduced {
            triggerShimmerPulse()
        }
        recomputeLayout(force: dataChanged || modeChanged, widthOverride: width)
        rebuildAccessibilityIfNeeded(force: dataChanged || modeChanged)
        requestRedraw()
    }

    func setScrollOffset(_ y: CGFloat, ingestVelocity: Bool, timestamp: TimeInterval = CACurrentMediaTime()) {
        let clampedY = max(0, y)
        let delta = clampedY - scrollOffsetY
        scrollOffsetY = clampedY
        if ingestVelocity && abs(delta) > 0.25 && !isMotionReduced {
            velocityTracker.ingestScroll(deltaY: delta, timestamp: timestamp)
            ensureInteractionTimerRunning()
        }
        rebuildAccessibilityIfNeeded(force: false)
        requestRedraw()
    }

    func stopAllMotion() {
        velocityTracker.reset()
        shimmerActive = false
        shimmerPhase = 0
        interactionTimer?.invalidate()
        interactionTimer = nil
        requestRedraw()
    }

    func recomputeLayout(force: Bool, widthOverride: CGFloat? = nil) {
        let w = widthOverride ?? bounds.width
        guard w > 0 else {
            layoutModel = .empty
            return
        }
        if !force && abs(layoutModel.contentWidth - w) < 0.5 && layoutModel.mode == mode && !layoutModel.monthLayouts.isEmpty {
            return
        }
        layoutModel = CalendarJournalLayout.build(dataset: dataset, mode: mode, width: w)
    }

    func requestRedraw() {
        mtkView.setNeedsDisplay(mtkView.bounds)
        overlayView.needsDisplay = true
    }

    func redrawNow() {
        mtkView.draw()
        overlayView.needsDisplay = true
    }

    // MARK: - Interaction-Only Decay Timer (Zero Idle Loops)

    private func triggerShimmerPulse() {
        guard !isMotionReduced else { return }
        shimmerPhase = 0.0
        shimmerActive = true
        ensureInteractionTimerRunning()
    }

    private func ensureInteractionTimerRunning() {
        guard interactionTimer == nil, !isMotionReduced else { return }
        lastTickTime = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stepInteractionMotion()
            }
        }
        timer.tolerance = 0.004
        RunLoop.main.add(timer, forMode: .common)
        interactionTimer = timer
    }

    private func stepInteractionMotion() {
        let now = CACurrentMediaTime()
        let dt = max(0.001, min(0.1, now - lastTickTime))
        lastTickTime = now

        let stillScrolling = velocityTracker.decay(dt: dt)
        var stillShimmering = false
        if shimmerActive {
            shimmerPhase += Float(dt * 1.45)
            if shimmerPhase >= 1.0 {
                shimmerPhase = 0.0
                shimmerActive = false
            } else {
                stillShimmering = true
            }
        }

        requestRedraw()
        if !stillScrolling && !stillShimmering {
            interactionTimer?.invalidate()
            interactionTimer = nil
        }
    }

    // MARK: - Metal Rendering (Single Virtualized Frame)

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        requestRedraw()
    }

    func draw(in view: MTKView) {
        guard let engine,
              let dayPipe = engine.calendarDayPipeline,
              let commandBuffer = engine.commandQueue.makeCommandBuffer(),
              let rpd = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable else {
            return
        }

        let vpWidth = max(1.0, Float(view.bounds.width))
        let vpHeight = max(1.0, Float(view.bounds.height))
        let scrollY = scrollOffsetY
        let visibleRange = layoutModel.visibleMonthIndices(
            scrollY: scrollY,
            viewportHeight: max(1, view.bounds.height),
            overscan: 140
        )

        buildVisibleInstances(for: visibleRange)
        lastUploadedDayCount = dayInstances.count
        lastUploadedGapCount = gapInstances.count

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else { return }

        var uniforms = CalendarUniforms(
            viewportSize: SIMD2<Float>(vpWidth, vpHeight),
            scrollOffset: SIMD2<Float>(0, Float(scrollY)),
            shimmerPhase: shimmerPhase,
            scrollVelocity: isMotionReduced ? 0 : velocityTracker.velocity,
            timeSeconds: 0,
            reducedMotion: isMotionReduced ? 1.0 : 0.0
        )

        // Pass 1: Quiet-stretch diagonal gap-hatch bands beneath zero-listening weeks.
        if let gapPipe = engine.calendarGapPipeline,
           !gapInstances.isEmpty,
           let gapRing,
           let gapSlot = gapRing.acquire(minimumLength: gapInstances.count * MemoryLayout<CalendarGapInstance>.stride),
           let gapBuffer = gapRing.buffer(at: gapSlot) {
            gapInstances.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress {
                    gapBuffer.contents().copyMemory(from: base, byteCount: bytes.count)
                }
            }
            encoder.setRenderPipelineState(gapPipe)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<CalendarUniforms>.stride, index: 0)
            encoder.setVertexBuffer(gapBuffer, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: gapInstances.count)
            gapRing.bindCompletion(to: commandBuffer, slot: gapSlot)
        }

        // Pass 2: Instanced SDF day cells (intensity + bevel + quiet ticks + hover lens + peak shimmer + selection ring).
        if !dayInstances.isEmpty,
           let dayRing,
           let daySlot = dayRing.acquire(minimumLength: dayInstances.count * MemoryLayout<CalendarDayInstance>.stride),
           let dayBuffer = dayRing.buffer(at: daySlot) {
            dayInstances.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress {
                    dayBuffer.contents().copyMemory(from: base, byteCount: bytes.count)
                }
            }
            encoder.setRenderPipelineState(dayPipe)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<CalendarUniforms>.stride, index: 0)
            encoder.setVertexBuffer(dayBuffer, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: dayInstances.count)
            dayRing.bindCompletion(to: commandBuffer, slot: daySlot)
        }

        // Pass 3: Interaction-only scroll-velocity momentum streak (skipped completely at rest).
        if let streakPipe = engine.calendarStreakPipeline,
           !isMotionReduced,
           velocityTracker.isActive {
            var streakUniforms = CalendarStreakUniforms(
                viewportSize: SIMD2<Float>(vpWidth, vpHeight),
                velocity: velocityTracker.velocity,
                reducedMotion: 0
            )
            encoder.setRenderPipelineState(streakPipe)
            encoder.setVertexBytes(&streakUniforms, length: MemoryLayout<CalendarStreakUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&streakUniforms, length: MemoryLayout<CalendarStreakUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
        drawCount &+= 1
    }

    private func buildVisibleInstances(for range: Range<Int>) {
        dayInstances.removeAll(keepingCapacity: true)
        gapInstances.removeAll(keepingCapacity: true)
        guard !range.isEmpty else { return }

        let accent = Theme.simdColor(accentColor, appearance: effectiveAppearance)
        let accentRGB = SIMD3<Float>(accent.x, accent.y, accent.z)
        let gapTint = Theme.simdColor(hex: 0x808088, alpha: 0.16)
        let hasSelectedDay = selectedDayISO != nil

        for idx in range where layoutModel.monthLayouts.indices.contains(idx) && dataset.months.indices.contains(idx) {
            let monthLayout = layoutModel.monthLayouts[idx]
            let month = dataset.months[idx]

            // Emit quiet-stretch spanning gap bands for full quiet week rows.
            for bandRect in monthLayout.gapBandRects {
                gapInstances.append(CalendarGapInstance(
                    rect: SIMD4<Float>(Float(bandRect.minX), Float(bandRect.minY), Float(bandRect.width), Float(bandRect.height)),
                    color: gapTint,
                    params: SIMD4<Float>(7.0, 0.85, Float(monthLayout.cornerRadius), 0.75)
                ))
            }

            let isHoveredMonth = (hoveredMonthIndex == idx)
            for (dIdx, day) in month.days.enumerated() where monthLayout.dayRects.indices.contains(dIdx) {
                let rect = monthLayout.dayRects[dIdx]
                let isSelected = (day.iso == selectedDayISO)
                let isHovered = (day.iso == hoveredDayISO)
                let isFocused = (day.dayNumber == focusedDayNumber)

                var flags: UInt32 = 0
                if day.inRange { flags |= CalendarDayFlags.inRange }
                if isFocused { flags |= CalendarDayFlags.focused }
                if day.isGapStretch { flags |= CalendarDayFlags.gapStretch }
                if day.isPeakDay { flags |= CalendarDayFlags.peakDay }
                if day.isWeekend { flags |= CalendarDayFlags.weekend }
                if hasSelectedDay && !isSelected && !isHovered && !isHoveredMonth && day.milliseconds <= 0 {
                    flags |= CalendarDayFlags.dimmed
                }

                let hoverBlend: Float = isHovered ? 1.0 : 0.0
                let selBlend: Float = isSelected ? 1.0 : 0.0
                let shimmerAmt: Float = day.isPeakDay ? (isHovered || isSelected ? 1.0 : 0.35) : 0.0

                dayInstances.append(CalendarDayInstance(
                    rect: SIMD4<Float>(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height)),
                    metrics: SIMD4<Float>(day.rawIntensity, day.logPercentile, Float(monthLayout.cornerRadius), Float(flags)),
                    colors: SIMD4<Float>(accentRGB.x, accentRGB.y, accentRGB.z, hoverBlend),
                    extra: SIMD4<Float>(selBlend, shimmerAmt, Float(month.month) * 0.13, day.seed)
                ))
            }
        }
    }

    // MARK: - Crisp Native Text Overlays (Virtualized)

    fileprivate func drawOverlays(in bounds: NSRect) {
        let visibleRange = layoutModel.visibleMonthIndices(scrollY: scrollOffsetY, viewportHeight: bounds.height, overscan: 60)
        guard !visibleRange.isEmpty else { return }

        let isOverview = (mode == .yearOverview)
        let titleFont = FontSupport.system(size: isOverview ? 12.5 : 17, weight: .semibold)
        let metaFont = FontSupport.monospacedDigit(size: isOverview ? 10 : 11.5, weight: .medium)
        let weekdayFont = FontSupport.system(size: isOverview ? 8.5 : 10, weight: .medium)
        let dayNumFont = FontSupport.monospacedDigit(size: isOverview ? 9 : 10.5, weight: .medium)
        let dayDurFont = FontSupport.monospacedDigit(size: 9.5, weight: .regular)

        let weekdayAttrs: [NSAttributedString.Key: Any] = [
            .font: weekdayFont,
            .foregroundColor: Theme.textTertiary.withAlphaComponent(0.78)
        ]

        for idx in visibleRange where layoutModel.monthLayouts.indices.contains(idx) && dataset.months.indices.contains(idx) {
            let mLayout = layoutModel.monthLayouts[idx]
            let month = dataset.months[idx]
            let isHoveredMonth = hoveredMonthIndex == idx

            // Subtle overview card background frame for each month in 3×4 / 4×3 mode.
            if isOverview {
                let cardRect = mLayout.frame.offsetBy(dx: 0, dy: -scrollOffsetY)
                let path = NSBezierPath(roundedRect: cardRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 11, yRadius: 11)
                (isHoveredMonth ? Theme.surfaceHover.withAlphaComponent(0.78) : Theme.surface.withAlphaComponent(0.55)).setFill()
                path.fill()
                (isHoveredMonth ? Theme.borderStrong.withAlphaComponent(0.8) : Theme.borderSubtle.withAlphaComponent(0.75)).setStroke()
                path.lineWidth = 0.75
                path.stroke()
            }

            // Month header title + duration metadata.
            let hRect = mLayout.headerFrame.offsetBy(dx: 0, dy: -scrollOffsetY)
            if hRect.maxY >= -20 && hRect.minY <= bounds.height + 20 {
                let titleText = (isOverview ? month.shortTitle : month.title) as NSString
                let titleAttrs: [NSAttributedString.Key: Any] = [
                    .font: titleFont,
                    .foregroundColor: isHoveredMonth ? Theme.raspberryDeep : Theme.textPrimary
                ]
                let tSize = titleText.size(withAttributes: titleAttrs)
                titleText.draw(at: NSPoint(x: hRect.minX, y: hRect.midY - tSize.height * 0.5), withAttributes: titleAttrs)

                let durText: String
                if month.totalMilliseconds > 0 {
                    durText = isOverview
                        ? FormatSupport.formatDuration(milliseconds: month.totalMilliseconds)
                        : "\(FormatSupport.formatDuration(milliseconds: month.totalMilliseconds)) · \(month.activeDays)d"
                } else if month.isInRange {
                    durText = month.gapDayCount >= dataset.quietStretchThresholdDays ? "Quiet stretch" : "No listening"
                } else {
                    durText = "Outside span"
                }
                let metaStr = durText as NSString
                let metaAttrs: [NSAttributedString.Key: Any] = [
                    .font: metaFont,
                    .foregroundColor: month.totalMilliseconds > 0 ? Theme.textSecondary : Theme.textTertiary.withAlphaComponent(0.7)
                ]
                let mSize = metaStr.size(withAttributes: metaAttrs)
                metaStr.draw(at: NSPoint(x: hRect.maxX - mSize.width, y: hRect.midY - mSize.height * 0.5), withAttributes: metaAttrs)
            }

            // Weekday header row (Monday-first).
            let wRect = mLayout.weekdayFrame.offsetBy(dx: 0, dy: -scrollOffsetY)
            if wRect.maxY >= 0 && wRect.minY <= bounds.height {
                let symbols = isOverview ? CalendarJournalDataset.mondayShortSymbols : CalendarJournalDataset.mondayWeekdaySymbols
                for (col, sym) in symbols.enumerated() {
                    let s = sym as NSString
                    let sz = s.size(withAttributes: weekdayAttrs)
                    let cellX = mLayout.gridFrame.minX + CGFloat(col) * (mLayout.cellSize.width + mLayout.cellGap)
                    let tx = isOverview
                        ? cellX + (mLayout.cellSize.width - sz.width) * 0.5
                        : cellX + 7
                    s.draw(at: NSPoint(x: tx, y: wRect.midY - sz.height * 0.5), withAttributes: weekdayAttrs)
                }
            }

            // Day numerals (and crisp compact durations inside large journal cells).
            let showDurationInCell = !isOverview && mLayout.cellSize.width >= 76 && mLayout.cellSize.height >= 40
            for (dIdx, day) in month.days.enumerated() where mLayout.dayRects.indices.contains(dIdx) {
                let rect = mLayout.dayRects[dIdx].offsetBy(dx: 0, dy: -scrollOffsetY)
                guard rect.maxY >= 0 && rect.minY <= bounds.height else { continue }
                guard day.inRange else { continue }

                let isSelected = day.iso == selectedDayISO
                let isBrightFill = day.logPercentile >= 0.52
                let numColor: NSColor
                if isSelected {
                    numColor = .white
                } else if isBrightFill {
                    numColor = NSColor(white: 1.0, alpha: 0.94)
                } else if day.milliseconds > 0 {
                    numColor = Theme.textPrimary.withAlphaComponent(0.86)
                } else {
                    numColor = Theme.textTertiary.withAlphaComponent(day.isGapStretch ? 0.52 : 0.68)
                }

                let numStr = "\(day.date.day)" as NSString
                let numAttrs: [NSAttributedString.Key: Any] = [
                    .font: dayNumFont,
                    .foregroundColor: numColor
                ]
                let nSize = numStr.size(withAttributes: numAttrs)
                if isOverview {
                    if rect.width >= 18 && rect.height >= 16 {
                        numStr.draw(at: NSPoint(x: rect.midX - nSize.width * 0.5, y: rect.midY - nSize.height * 0.5), withAttributes: numAttrs)
                    }
                } else {
                    numStr.draw(at: NSPoint(x: rect.minX + 7, y: rect.minY + 5), withAttributes: numAttrs)
                    if showDurationInCell && day.milliseconds > 0 {
                        let dur = FormatSupport.formatDuration(milliseconds: day.milliseconds) as NSString
                        let durColor = isBrightFill
                            ? NSColor(white: 1.0, alpha: 0.88)
                            : Theme.textSecondary.withAlphaComponent(0.88)
                        let durAttrs: [NSAttributedString.Key: Any] = [
                            .font: dayDurFont,
                            .foregroundColor: durColor
                        ]
                        let dSize = dur.size(withAttributes: durAttrs)
                        dur.draw(at: NSPoint(x: rect.minX + 7, y: rect.maxY - dSize.height - 5), withAttributes: durAttrs)
                    }
                }
            }
        }
    }

    // MARK: - Pointer Interaction

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let docPoint = CGPoint(x: local.x, y: local.y + scrollOffsetY)
        let hitDay = layoutModel.hitTestDay(at: docPoint, in: dataset)
        let hitMonth = hitDay == nil ? layoutModel.hitTestMonthHeader(at: docPoint) : nil

        let newDayISO = hitDay?.day.iso
        let newMonthIdx = hitMonth
        if newDayISO != hoveredDayISO || newMonthIdx != hoveredMonthIndex {
            let enteredPeak = (hitDay?.day.isPeakDay == true && newDayISO != hoveredDayISO)
            hoveredDayISO = newDayISO
            hoveredMonthIndex = newMonthIdx
            if let hit = hitDay?.day {
                var detail = hit.milliseconds > 0
                    ? FormatSupport.formatDuration(milliseconds: hit.milliseconds)
                    : (hit.inRange ? (hit.isGapStretch ? "Quiet stretch" : "No listening") : "Outside span")
                if hit.isPeakDay { detail += " · Peak" }
                onHoverText?("\(hit.tooltip) · \(detail)")
            } else if let mIdx = newMonthIdx, dataset.months.indices.contains(mIdx) {
                let m = dataset.months[mIdx]
                onHoverText?(mode == .yearOverview ? "Open \(m.title)" : m.title)
            } else {
                onHoverText?(nil)
            }
            if enteredPeak && !isMotionReduced {
                triggerShimmerPulse()
            } else {
                requestRedraw()
            }
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredDayISO != nil || hoveredMonthIndex != nil {
            hoveredDayISO = nil
            hoveredMonthIndex = nil
            onHoverText?(nil)
            requestRedraw()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let local = convert(event.locationInWindow, from: nil)
        let docPoint = CGPoint(x: local.x, y: local.y + scrollOffsetY)
        if let hit = layoutModel.hitTestDay(at: docPoint, in: dataset), hit.day.inRange {
            focusedDayNumber = hit.day.dayNumber
            if hit.day.iso == selectedDayISO {
                onClearDay?()
            } else {
                selectedDayISO = hit.day.iso
                onSelectDay?(hit.day.iso)
                if !isMotionReduced { triggerShimmerPulse() }
            }
            refreshAccessibilityValues()
            requestRedraw()
            return
        }
        if let mIdx = layoutModel.hitTestMonthHeader(at: docPoint),
           dataset.months.indices.contains(mIdx) {
            let m = dataset.months[mIdx]
            onSelectMonth?(m.year, m.month)
        }
    }

    // MARK: - Keyboard Navigation

    override func keyDown(with event: NSEvent) {
        let cmd = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 53: // Escape
            onEscape?()
        case 123: // Left
            moveFocus(dayDelta: -1)
        case 124: // Right
            moveFocus(dayDelta: 1)
        case 126: // Up
            if cmd { moveFocus(monthDelta: -1) }
            else { moveFocus(dayDelta: -7) }
        case 125: // Down
            if cmd { moveFocus(monthDelta: 1) }
            else { moveFocus(dayDelta: 7) }
        case 116: // Page Up
            moveFocus(monthDelta: -1)
        case 121: // Page Down
            moveFocus(monthDelta: 1)
        case 115: // Home
            focusEdge(end: false)
        case 119: // End
            focusEdge(end: true)
        case 36, 76, 49: // Return / Enter / Space
            if let num = focusedDayNumber, dataset.validRange.contains(num) {
                activateAccessibilityElement(.day(dayNumber: num))
            }
        default:
            super.keyDown(with: event)
        }
    }

    private func focusEdge(end: Bool) {
        guard dataset.validRange.lowerBound <= dataset.validRange.upperBound else { return }
        let target = end ? dataset.validRange.upperBound : dataset.validRange.lowerBound
        applyFocusedDay(target)
    }

    func moveFocus(dayDelta: Int = 0, monthDelta: Int = 0) {
        guard dataset.validRange.lowerBound <= dataset.validRange.upperBound else { return }
        let current = focusedDayNumber
            ?? selectedDayISO.flatMap { CivilDate.parseISO($0)?.dayNumber }
            ?? dataset.validRange.upperBound
        let target: Int
        if monthDelta != 0 {
            let civil = CivilDate.fromDayNumber(current)
            var y = civil.year
            var m = civil.month + monthDelta
            while m < 1 { m += 12; y -= 1 }
            while m > 12 { m -= 12; y += 1 }
            let maxD = CalendarJournalDataset.daysInMonth(year: y, month: m)
            let shifted = CivilDate(year: y, month: m, day: min(civil.day, maxD)).dayNumber
            target = min(dataset.validRange.upperBound, max(dataset.validRange.lowerBound, shifted))
        } else {
            target = min(dataset.validRange.upperBound, max(dataset.validRange.lowerBound, current + dayDelta))
        }
        applyFocusedDay(target)
    }

    private func applyFocusedDay(_ dayNumber: Int) {
        focusedDayNumber = dayNumber
        if let docRect = layoutModel.dayRect(forDayNumber: dayNumber, in: dataset) {
            onRequestRevealDocRect?(docRect.insetBy(dx: 0, dy: -24))
        }
        if let day = dataset.day(forDayNumber: dayNumber) {
            var label = day.milliseconds > 0
                ? FormatSupport.formatDuration(milliseconds: day.milliseconds)
                : (day.isGapStretch ? "Quiet stretch" : "No listening")
            if day.isPeakDay { label += " · Peak" }
            let text = "\(day.tooltip) · \(label)"
            onHoverText?(text)
            announceFocus(text)
            if day.isPeakDay && !isMotionReduced {
                triggerShimmerPulse()
            }
        }
        refreshAccessibilityValues()
        requestRedraw()
    }

    // MARK: - VoiceOver Accessibility

    fileprivate func monthHeaderDocRect(year: Int, month: Int) -> CGRect? {
        guard let idx = dataset.monthIndex(year: year, month: month),
              layoutModel.monthLayouts.indices.contains(idx) else { return nil }
        return layoutModel.monthLayouts[idx].headerFrame
    }

    fileprivate func dayDocRect(dayNumber: Int) -> CGRect? {
        layoutModel.dayRect(forDayNumber: dayNumber, in: dataset)
    }

    private func rebuildAccessibilityIfNeeded(force: Bool) {
        let range = layoutModel.visibleMonthIndices(scrollY: scrollOffsetY, viewportHeight: max(1, bounds.height), overscan: 100)
        if !force && range == lastA11yVisibleRange && datasetGeneration == lastA11yDatasetID {
            return
        }
        lastA11yVisibleRange = range
        lastA11yDatasetID = datasetGeneration
        var built: [CalendarJournalAccessibilityElement] = []
        for idx in range where dataset.months.indices.contains(idx) {
            let month = dataset.months[idx]
            let mEl = CalendarJournalAccessibilityElement(owner: self, kind: .month(year: month.year, month: month.month))
            mEl.setAccessibilityIdentifier(String(format: "%04d-%02d", month.year, month.month))
            mEl.setAccessibilityLabel(month.title)
            built.append(mEl)
            for day in month.days where day.inRange {
                let dEl = CalendarJournalAccessibilityElement(owner: self, kind: .day(dayNumber: day.dayNumber))
                dEl.setAccessibilityIdentifier(day.iso)
                dEl.setAccessibilityLabel(day.tooltip)
                built.append(dEl)
            }
        }
        visibleA11yElements = built
        refreshAccessibilityValues()
    }

    private func refreshAccessibilityValues() {
        for element in visibleA11yElements {
            switch element.kind {
            case .month(let year, let month):
                if let idx = dataset.monthIndex(year: year, month: month) {
                    let m = dataset.months[idx]
                    let dur = m.totalMilliseconds > 0
                        ? FormatSupport.formatDuration(milliseconds: m.totalMilliseconds)
                        : (m.gapDayCount >= dataset.quietStretchThresholdDays ? "Quiet stretch" : "No listening")
                    element.setAccessibilityValue("\(m.title) · \(dur)")
                    element.setAccessibilityEnabled(m.isInRange)
                }
            case .day(let dayNumber):
                if let d = dataset.day(forDayNumber: dayNumber) {
                    var status = d.milliseconds > 0
                        ? FormatSupport.formatDuration(milliseconds: d.milliseconds)
                        : (d.isGapStretch ? "Quiet stretch" : "No listening")
                    if d.isPeakDay { status += ", peak day" }
                    element.setAccessibilityValue("\(d.tooltip) · \(status)")
                    element.setAccessibilityEnabled(d.inRange)
                    element.setAccessibilitySelected(d.iso == selectedDayISO)
                    element.setAccessibilityFocused(d.dayNumber == focusedDayNumber)
                }
            }
        }
        let yearDesc = dataset.years.count == 1 ? "\(dataset.years[0])" : "\(dataset.years.first ?? 0)–\(dataset.years.last ?? 0)"
        setAccessibilityLabel("\(yearDesc) listening calendar journal, \(dataset.activeDaysCount) active days")
    }

    @discardableResult
    func activateAccessibilityElement(_ kind: CalendarJournalAccessibilityElement.Kind) -> Bool {
        switch kind {
        case .month(let year, let month):
            window?.makeFirstResponder(self)
            onSelectMonth?(year, month)
            return true
        case .day(let dayNumber):
            guard let day = dataset.day(forDayNumber: dayNumber), day.inRange else { return false }
            window?.makeFirstResponder(self)
            focusedDayNumber = day.dayNumber
            selectedDayISO = day.iso
            onSelectDay?(day.iso)
            refreshAccessibilityValues()
            NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
            let dur = day.milliseconds > 0 ? FormatSupport.formatDuration(milliseconds: day.milliseconds) : "No listening"
            announceFocus("\(day.tooltip) · \(dur)")
            if !isMotionReduced { triggerShimmerPulse() }
            requestRedraw()
            return true
        }
    }

    private func announceFocus(_ text: String) {
        lastFocusAnnouncement = text
        if let focusedDayNumber,
           let el = visibleA11yElements.first(where: { $0.kind == .day(dayNumber: focusedDayNumber) }) {
            NSAccessibility.post(element: el, notification: .focusedUIElementChanged)
        }
        if let app = NSApp {
            NSAccessibility.post(
                element: app,
                notification: .announcementRequested,
                userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue]
            )
        }
    }

    override func accessibilityChildren() -> [Any]? {
        visibleA11yElements
    }

    override func accessibilitySelectedChildren() -> [Any]? {
        visibleA11yElements.filter { $0.isAccessibilitySelected() }
    }

    override var accessibilityFocusedUIElement: Any? {
        guard Thread.isMainThread else { return nil }
        let key = "CalendarJournalMetalView.focusedElement"
        defer { Thread.current.threadDictionary.removeObject(forKey: key) }
        MainActor.assumeIsolated {
            let el: AnyObject
            if let focusedDayNumber,
               let match = visibleA11yElements.first(where: { $0.kind == .day(dayNumber: focusedDayNumber) }) {
                el = match
            } else {
                el = self
            }
            Thread.current.threadDictionary[key] = el
        }
        return Thread.current.threadDictionary[key]
    }
}
