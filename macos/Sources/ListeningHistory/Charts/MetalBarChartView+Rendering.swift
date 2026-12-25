import AppKit
import Metal
import MetalKit
import QuartzCore
import simd

extension MetalBarChartView {
    // MARK: - Native Crisp Axis Labels

    func yTickValues() -> [Double] {
        let maxV = yAxisUpperBound
        let desiredSteps = 4
        let rawStep = maxV / Double(desiredSteps)
        let niceStep: Double
        if maxV >= 600 {
            // Choose round hour intervals while retaining minutes for geometry.
            let hours = rawStep / 60
            let magnitude = pow(10.0, floor(log10(hours)))
            let factor = [1.0, 2, 2.5, 3, 4, 5, 6, 8, 10].first { $0 * magnitude >= hours } ?? 10
            niceStep = (factor * magnitude).rounded(.up) * 60
        } else if rawStep <= 10 {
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

    func xTickIndices() -> [Int] {
        guard !series.isEmpty else { return [] }
        if granularity == .year && contentSlotWidth > 0 {
            // Leave room for a four-digit year and a gap. Anchor sparse
            // labels in content coordinates so they stay put during scrolling.
            let step = Int(ceil(44 / contentSlotWidth))
            let peak = step > 1 && cachedPeakMilliseconds > 0
                ? series.firstIndex { $0.milliseconds == cachedPeakMilliseconds } ?? 0 : 0
            let start = max(0, Int(scrollOffset / contentSlotWidth))
            let end = min(series.count, Int(ceil((scrollOffset + geometryPlotWidth) / contentSlotWidth)))
            let first = start + (peak % step - start % step + step) % step
            return Array(stride(from: first, to: end, by: step))
        }
        if isScrollable {
            if granularity == .day && range == .days7 {
                return Array(0..<series.count)
            }
            return ChartScrollMetrics.visibleTickIndices(
                bucketCount: series.count,
                plotWidth: geometryPlotWidth,
                offset: scrollOffset,
                slot: contentSlotWidth
            )
        }
        if granularity == .day {
            // Avoid exhaustive range switches: custom N-day ranges fall back
            // to evenly spaced labels when they fit the viewport.
            if range == .days7 {
                return Array(0..<series.count)
            }
            if range == .days30 {
                return uniqueIndices([0, 5, 11, 17, 23, series.count - 1])
            }
            if range == .days90 {
                return uniqueIndices([0, 18, 36, 54, 72, series.count - 1])
            }
        }
        return evenlySpacedIndices(target: 6)
    }

    func evenlySpacedIndices(target: Int) -> [Int] {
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

    func uniqueIndices(_ indices: [Int]) -> [Int] {
        var seen = Set<Int>()
        return indices.filter { $0 >= 0 && $0 < series.count && seen.insert($0).inserted }
    }

    func xTickTexts(for indices: [Int]) -> [String] {
        let weekdays = granularity == .day && range == .days7
        return indices.map { idx in
            guard series.indices.contains(idx) else { return "" }
            let pt = series[idx]
            return weekdays ? pt.weekdayLabel : pt.shortLabel
        }
    }

    func rebuildAxisLabels() {
        cachedYTicks = yTickValues()
        cachedXIndices = xTickIndices()
        let yTexts = cachedYTicks.map { tick in
            if tick <= 0.5 { return "0" }
            if yAxisUpperBound >= 600 { return "\(Int((tick / 60).rounded()))h" }
            return "\(Int(tick.rounded()))m"
        }
        syncTickLabels(&yTickLabels, texts: yTexts, font: yTickFont, alignment: .right, parent: self)
        syncTickLabels(
            &xTickLabels,
            texts: xTickTexts(for: cachedXIndices),
            font: xTickFont,
            alignment: .center,
            parent: xAxisClipView
        )
    }

    func syncTickLabels(
        _ labels: inout [NSTextField],
        texts: [String],
        font: NSFont,
        alignment: NSTextAlignment,
        parent: NSView
    ) {
        while labels.count > texts.count {
            labels.removeLast().removeFromSuperview()
        }
        while labels.count < texts.count {
            let label = NSTextField(labelWithString: "")
            label.font = font
            label.textColor = Theme.textTertiary
            label.alignment = alignment
            if parent === self {
                addSubview(label, positioned: .below, relativeTo: tooltipView)
            } else {
                parent.addSubview(label)
            }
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

    func layoutAxisLabels() {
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

        let axisY = rect.maxY + 7
        let clipFrame = CGRect(
            x: rect.minX,
            y: axisY,
            width: rect.width,
            height: max(0, bounds.height - axisY)
        )
        if xAxisClipView.frame != clipFrame {
            xAxisClipView.frame = clipFrame
        }

        guard !series.isEmpty else { return }
        // Keep the visible date label pool in sync with scroll offset/size.
        let desired = xTickIndices()
        if desired != cachedXIndices {
            cachedXIndices = desired
            syncTickLabels(
                &xTickLabels,
                texts: xTickTexts(for: desired),
                font: xTickFont,
                alignment: .center,
                parent: xAxisClipView
            )
        }
        let xIndices = cachedXIndices
        let centerLabels = granularity == .year || (granularity == .day && range == .days7)
        let slotW = contentSlotWidth > 0 ? contentSlotWidth : rect.width / CGFloat(series.count)
        let contentW = contentWidth > 0 ? contentWidth : rect.width
        for (i, label) in xTickLabels.enumerated() where i < xIndices.count {
            let dataIdx = xIndices[i]
            guard series.indices.contains(dataIdx) else { continue }
            let centerContentX = (CGFloat(dataIdx) + 0.5) * slotW
            let size = label.frame.size
            let x: CGFloat
            let alignment: NSTextAlignment
            if !centerLabels && dataIdx == 0 {
                x = -scrollOffset
                alignment = .left
            } else if !centerLabels && dataIdx == series.count - 1 {
                x = contentW - scrollOffset - size.width
                alignment = .right
            } else {
                x = centerContentX - scrollOffset - size.width * 0.5
                alignment = .center
            }
            if label.alignment != alignment {
                label.alignment = alignment
            }
            let frame = CGRect(
                x: x,
                y: 0,
                width: size.width,
                height: size.height
            )
            if label.frame != frame {
                label.frame = frame
            }
            if isScrollable {
                let hidden = x < -0.5 || x + size.width > clipFrame.width + 0.5
                if label.isHidden != hidden {
                    label.isHidden = hidden
                }
            } else if label.isHidden {
                label.isHidden = false
            }
        }
    }

    // MARK: - Tooltip

    func isSlotVisible(_ idx: Int) -> Bool {
        let rect = plotRect
        guard rect.width > 0 else { return false }
        let slot = contentSlotWidth > 0 ? contentSlotWidth : rect.width / CGFloat(max(series.count, 1))
        let center = (CGFloat(idx) + 0.5) * slot
        return center >= scrollOffset && center <= scrollOffset + rect.width
    }

    func updateTooltipContent() {
        guard let idx = hoveredIndex, idx >= 0, idx < series.count, isSlotVisible(idx) else {
            tooltipView.isHidden = true
            return
        }
        tooltipView.configure(point: series[idx], selectedArtist: selectedArtist)
        tooltipView.isHidden = false
    }

    func positionTooltip() {
        guard !tooltipView.isHidden,
              let idx = hoveredIndex,
              idx >= 0,
              idx < series.count else {
            return
        }
        let rect = plotRect
        guard rect.width > 0 else { return }
        let slotWidth = contentSlotWidth > 0 ? contentSlotWidth : rect.width / CGFloat(series.count)
        let barCenterX = rect.minX + (CGFloat(idx) + 0.5) * slotWidth - scrollOffset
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

    enum EncodeResult {
        case encoded(barCount: Int, rectSlot: Int?, barSlot: Int?)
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

        let result = encodeBars(into: encoder, target: drawable.texture, engine: engine, respectBusyTestHook: true)
        encoder.endEncoding()
        switch result {
        case .busy:
            scheduleBusyRetry()
            return
        case .encoded(let barCount, let rectSlot, let barSlot):
            pendingBusyRetry = false
            if let rectSlot {
                guard let ring = rectRing, ring.bindCompletion(to: commandBuffer, slot: rectSlot) else {
                    scheduleBusyRetry()
                    return
                }
            }
            if let barSlot {
                guard let ring = barRing, ring.bindCompletion(to: commandBuffer, slot: barSlot) else {
                    scheduleBusyRetry()
                    return
                }
            }
            commandBuffer.present(drawable)
            commandBuffer.commit()
            drawCount += 1
            lastBarInstanceCount = barCount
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
        let result = encodeBars(into: encoder, target: texture, engine: engine, respectBusyTestHook: false)
        encoder.endEncoding()
        if case .encoded(_, let rectSlot, let barSlot) = result {
            if let rectSlot {
                _ = rectRing?.bindCompletion(to: commandBuffer, slot: rectSlot)
            }
            if let barSlot {
                _ = barRing?.bindCompletion(to: commandBuffer, slot: barSlot)
            }
        }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        return MetalCaptureHelper.cgImage(from: texture)
    }

    func encodeBars(
        into encoder: MTLRenderCommandEncoder,
        target: MTLTexture,
        engine: MetalChartEngine,
        respectBusyTestHook: Bool
    ) -> EncodeResult {
        let vpW = Float(max(bounds.width, 1))
        let vpH = Float(max(bounds.height, 1))
        var uniforms = ChartUniforms(viewportSize: SIMD2<Float>(vpW, vpH))

        let rect = plotRect
        let yTicks = cachedYTicks.isEmpty ? yTickValues() : cachedYTicks
        let transitionSample = activeTransition?.sample(at: CACurrentMediaTime())
        let barCount = series.count
        let slotW = contentSlotWidth > 0 ? contentSlotWidth : (barCount > 0 ? rect.width / CGFloat(barCount) : 0)
        let offset = scrollOffset
        let visibleLeft = offset
        let visibleRight = offset + rect.width

        // Build rect instances: gridlines, baseline, selection/hover column bands, dashed average line.
        reusableRects.removeAll(keepingCapacity: true)
        if reusableRects.capacity < yTicks.count + 5 {
            reusableRects.reserveCapacity(yTicks.count + 5)
        }

        for tick in yTicks {
            let frac = CGFloat(tick / yAxisUpperBound)
            let y = Float(rect.maxY - frac * rect.height)
            let isBase = tick <= 0.5
            reusableRects.append(RectInstance(
                rect: SIMD4<Float>(Float(rect.minX), y - 0.5, Float(rect.width), isBase ? 1.0 : 0.7),
                color: isBase ? palette.baseColor : palette.gridColor,
                params: SIMD4<Float>(0, 0, 0, 0)
            ))
        }

        let activeSelected = (granularity == .day) ? selectedIndex : nil

        // Persistent selection column band + baseline accent underline (independent from hover).
        if let sIdx = activeSelected, sIdx >= 0, sIdx < series.count, rect.width > 0, slotW > 0 {
            let colLeft = CGFloat(sIdx) * slotW
            if colLeft + slotW >= visibleLeft && colLeft <= visibleRight {
                let colX = rect.minX + colLeft - offset
                reusableRects.append(RectInstance(
                    rect: SIMD4<Float>(Float(colX), Float(rect.minY), Float(slotW), Float(rect.height)),
                    color: palette.selectedBandColor,
                    params: SIMD4<Float>(0, 0, 4, 0)
                ))
                reusableRects.append(RectInstance(
                    rect: SIMD4<Float>(Float(colX + 1), Float(rect.maxY - 1.5), Float(max(2, slotW - 2)), 2.5),
                    color: palette.selectedIndicatorColor,
                    params: SIMD4<Float>(0, 0, 1.25, 0)
                ))
            }
        }

        // Hover vertical soft band behind the hovered bar (skipped only if same slot as selected).
        if let hIdx = hoveredIndex, hIdx >= 0, hIdx < series.count, hIdx != activeSelected, rect.width > 0, slotW > 0 {
            let colLeft = CGFloat(hIdx) * slotW
            if colLeft + slotW >= visibleLeft && colLeft <= visibleRight {
                let colX = rect.minX + colLeft - offset
                reusableRects.append(RectInstance(
                    rect: SIMD4<Float>(Float(colX), Float(rect.minY), Float(slotW), Float(rect.height)),
                    color: palette.hoverBandColor,
                    params: SIMD4<Float>(0, 0, 4, 0)
                ))
            }
        }

        // Build bar instances (visible viewport window only for long series).
        reusableBars.removeAll(keepingCapacity: true)

        if barCount > 0 && rect.width > 0 && rect.height > 0 && slotW > 0 {
            let firstVisible = max(0, Int(floor(visibleLeft / slotW)) - 1)
            let lastVisibleExclusive = min(barCount, Int(ceil(visibleRight / slotW)) + 1)
            let visibleCount = max(0, lastVisibleExclusive - firstVisible)
            if reusableBars.capacity < visibleCount {
                reusableBars.reserveCapacity(visibleCount)
            }
            let ratio: CGFloat
            switch granularity {
            case .month: ratio = 0.54
            case .year: ratio = 0.40
            case .day:
                if range == .days7 {
                    ratio = 0.40
                } else if range == .days30 {
                    ratio = 0.62
                } else if range == .days90 || range == .allTime {
                    ratio = 0.72
                } else {
                    // Custom N-day ranges keep comfortable bars.
                    ratio = 0.62
                }
            }
            let maxBarW: CGFloat = granularity == .day ? .greatestFiniteMagnitude : (granularity == .month ? 40 : 48)
            let barW = min(maxBarW, max(2.0, slotW * ratio))
            let topRadius: Float = (granularity == .day && range == .days90) ? 2.5 : (granularity == .day ? 4.5 : 3.5)
            let hasHover = hoveredIndex != nil
            let hasSelection = activeSelected != nil
            let peakMs = cachedPeakMilliseconds

            let axisMilliseconds = yAxisUpperBound * 60_000.0
            if visibleCount > 0 {
            for idx in firstVisible..<lastVisibleExclusive {
                let pt = series[idx]
                let displayedMilliseconds = transitionSample?.milliseconds[idx] ?? Double(pt.milliseconds)
                guard displayedMilliseconds > 0 else { continue }
                let frac = CGFloat(displayedMilliseconds / axisMilliseconds)
                let h = max(2.0, frac * rect.height)
                let x = rect.minX + (CGFloat(idx) + 0.5) * slotW - barW * 0.5 - offset
                let y = rect.maxY - h
                let isHovered = (hoveredIndex == idx)
                let isSelected = (activeSelected == idx)
                let isPeak = peakMs > 0 && pt.milliseconds == peakMs && series.count > 1

                let alpha: Float
                if isSelected {
                    alpha = 1.0
                } else if isHovered {
                    alpha = 1.0
                } else if hasSelection && hasHover {
                    alpha = 0.28
                } else if hasSelection {
                    alpha = 0.42
                } else if hasHover {
                    alpha = 0.32
                } else {
                    alpha = 1.0
                }

                let topCol: SIMD4<Float>
                let botCol: SIMD4<Float>
                if isSelected {
                    topCol = palette.selectedTop
                    botCol = palette.selectedBottom
                } else if isHovered {
                    topCol = palette.hoverTop
                    botCol = palette.hoverBottom
                } else if isPeak {
                    topCol = palette.peakTop
                    botCol = palette.peakBottom
                } else {
                    topCol = palette.barTop
                    botCol = palette.barBottom
                }

                reusableBars.append(BarInstance(
                    rect: SIMD4<Float>(Float(x), Float(y), Float(barW), Float(h)),
                    topColor: topCol,
                    bottomColor: botCol,
                    params: SIMD4<Float>(topRadius, alpha, (isHovered || isSelected) ? 1.0 : 0.0, 0.0)
                ))
            }
            }
        }

        if respectBusyTestHook, forceBusyFrameForTesting?() == true {
            return .busy
        }

        var rectSlot: Int?
        var barSlot: Int?
        var rectBuffer: MTLBuffer?
        var barBuffer: MTLBuffer?
        if !reusableRects.isEmpty {
            guard let ring = rectRing,
                  let slot = ring.acquire(minimumLength: reusableRects.count * MemoryLayout<RectInstance>.stride),
                  let buffer = ring.buffer(at: slot) else {
                return .busy
            }
            rectSlot = slot
            rectBuffer = buffer
        }
        if !reusableBars.isEmpty {
            guard let ring = barRing,
                  let slot = ring.acquire(minimumLength: reusableBars.count * MemoryLayout<BarInstance>.stride),
                  let buffer = ring.buffer(at: slot) else {
                return .busy
            }
            barSlot = slot
            barBuffer = buffer
        }

        // The scroll buffer includes offscreen neighbors. Keep bars and hover
        // bands out of the fixed y-axis gutter at any display or capture scale.
        let scale = CGFloat(target.width) / max(1, bounds.width)
        let left = min(target.width - 1, max(0, Int(ceil(rect.minX * scale))))
        let right = min(target.width, max(left + 1, Int(floor(rect.maxX * scale))))
        encoder.setScissorRect(MTLScissorRect(x: left, y: 0, width: right - left, height: target.height))

        // 1. Draw gridlines, baseline, selection/hover column bands.
        if let rBuf = rectBuffer {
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

        // 2. Draw instanced GPU rounded bars.
        if let bBuf = barBuffer {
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

        // 3. Draw dashed average reference line on top so it stays readable across bars.
        let displayedAverage = transitionSample.map { $0.averageMilliseconds / 60_000.0 } ?? dailyAverage
        if displayedAverage > 0 && rect.width > 0 && rect.height > 0 {
            let avgFrac = CGFloat(min(1.0, displayedAverage / yAxisUpperBound))
            let avgY = Float(rect.maxY - avgFrac * rect.height)
            var avgLine = RectInstance(
                rect: SIMD4<Float>(Float(rect.minX), avgY - 0.6, Float(rect.width), 1.2),
                color: palette.averageColor,
                params: SIMD4<Float>(7.0, 4.0, 0.0, 1.0)
            )
            encoder.setRenderPipelineState(engine.rectPipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<ChartUniforms>.stride, index: 0)
            encoder.setVertexBytes(&avgLine, length: MemoryLayout<RectInstance>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1)
        }

        return .encoded(barCount: reusableBars.count, rectSlot: rectSlot, barSlot: barSlot)
    }
}

// MARK: - Native Floating Tooltip Card

final class BarTooltipView: NSView {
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
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0
        layer?.shadowColor = Theme.cardShadowColor.cgColor
        layer?.shadowOpacity = 0.45
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        dateLabel.font = FontSupport.system(size: 11, weight: .semibold)
        dateLabel.textColor = Theme.textSecondary

        valueLabel.font = FontSupport.monospacedDigit(size: 16.5, weight: .bold)
        valueLabel.textColor = Theme.textPrimary

        divider.wantsLayer = true

        topArtistLabel.font = FontSupport.system(size: 11, weight: .medium)
        topArtistLabel.textColor = Theme.textPrimary
        topArtistLabel.lineBreakMode = .byTruncatingTail

        detailLabel.font = FontSupport.system(size: 10.5, weight: .regular)
        detailLabel.textColor = Theme.textTertiary

        [dateLabel, valueLabel, divider, topArtistLabel, detailLabel].forEach { addSubview($0) }
        refreshAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refreshAppearance() {
        setLayerBackground(Theme.surface.withAlphaComponent(0.98))
        setLayerBorder(Theme.border)
        layer?.shadowColor = Theme.cardShadowColor.cgColor
        layer?.shadowOpacity = 0.45
        divider.layer?.backgroundColor = resolvedCGColor(Theme.borderSubtle)
        dateLabel.textColor = Theme.textSecondary
        valueLabel.textColor = Theme.textPrimary
        topArtistLabel.textColor = Theme.textPrimary
        detailLabel.textColor = Theme.textTertiary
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
