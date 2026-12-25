import AppKit

/// Pure geometry helpers for the horizontally scrollable daily bar chart.
/// Keeping this math free of AppKit state lets regression tests cover the
/// fit/overflow threshold, clamping, and selection reveal deterministically.
enum ChartScrollMetrics {
    /// Fixed, comfortable bar slot width used when the series overflows.
    static let minimumBarSlotWidth: CGFloat = 40
    /// Desired horizontal distance between scrolling date tick labels.
    static let xLabelTargetSpacing: CGFloat = 148
    /// Points moved per line for non-precise mouse wheels (trackpads report
    /// precise deltas in points and are applied 1:1).
    static let nonPreciseWheelLineDelta: CGFloat = 14

    /// Horizontal distance to scroll for a wheel/trackpad event, matching
    /// NSScrollView's native subtraction from the content offset. AppKit has
    /// already applied the user's natural-scrolling preference to
    /// `scrollingDeltaX/Y`, so `isDirectionInvertedFromDevice` must not be
    /// applied a second time. Returns nil when the event is a vertical scroll
    /// that should pass through to the enclosing page scroll view.
    /// Locked axis for a single trackpad gesture so diagonal drift mid-swipe
    /// never switches between horizontal chart panning and vertical page scrolling.
    enum ScrollAxis: Equatable {
        case horizontal
        case vertical
    }

    /// Chooses an axis lock once movement exceeds a tiny deadzone. Horizontal
    /// requires a slight horizontal bias (1.2x) so casual vertical scrolling
    /// over the chart scrolls the page smoothly.
    static func lockedAxis(
        dx: CGFloat,
        dy: CGFloat,
        hasPreciseDeltas: Bool,
        shifted: Bool
    ) -> ScrollAxis? {
        if shifted, abs(dy) > 0 {
            return .horizontal
        }
        let adx = abs(dx)
        let ady = abs(dy)
        guard adx > 0 || ady > 0 else { return nil }
        let threshold: CGFloat = hasPreciseDeltas ? 1.5 : 0.1
        guard max(adx, ady) >= threshold else { return nil }
        if adx > ady * 1.2 {
            return .horizontal
        }
        if ady > adx * 1.2 {
            return .vertical
        }
        return adx >= ady ? .horizontal : .vertical
    }

    static func horizontalWheelDelta(
        dx: CGFloat,
        dy: CGFloat,
        hasPreciseDeltas: Bool,
        shifted: Bool
    ) -> CGFloat? {
        let scale = hasPreciseDeltas ? 1.0 : nonPreciseWheelLineDelta
        if abs(dx) > abs(dy), abs(dx) > 0 {
            return dx * scale
        }
        if shifted, abs(dy) > 0 {
            return dy * scale
        }
        return nil
    }

    static func isScrollable(bucketCount: Int, plotWidth: CGFloat) -> Bool {
        guard bucketCount > 0, plotWidth > 0 else { return false }
        return CGFloat(bucketCount) * minimumBarSlotWidth > plotWidth + 0.5
    }

    static func slotWidth(bucketCount: Int, plotWidth: CGFloat) -> CGFloat {
        guard bucketCount > 0, plotWidth > 0 else { return 0 }
        if isScrollable(bucketCount: bucketCount, plotWidth: plotWidth) {
            return minimumBarSlotWidth
        }
        return plotWidth / CGFloat(bucketCount)
    }

    static func contentWidth(bucketCount: Int, plotWidth: CGFloat) -> CGFloat {
        guard bucketCount > 0, plotWidth > 0 else { return 0 }
        if isScrollable(bucketCount: bucketCount, plotWidth: plotWidth) {
            return CGFloat(bucketCount) * minimumBarSlotWidth
        }
        return plotWidth
    }

    static func maxOffset(bucketCount: Int, plotWidth: CGFloat) -> CGFloat {
        max(0, contentWidth(bucketCount: bucketCount, plotWidth: plotWidth) - max(0, plotWidth))
    }

    static func clampedOffset(_ offset: CGFloat, bucketCount: Int, plotWidth: CGFloat) -> CGFloat {
        guard offset.isFinite else { return 0 }
        return min(max(0, offset), maxOffset(bucketCount: bucketCount, plotWidth: plotWidth))
    }

    /// Minimal scroll needed to make `index` fully visible; keeps the current
    /// offset when the slot is already inside the viewport.
    static func revealOffset(
        forBucket index: Int,
        currentOffset: CGFloat,
        bucketCount: Int,
        plotWidth: CGFloat,
        margin: CGFloat = 10
    ) -> CGFloat {
        let clamped = clampedOffset(currentOffset, bucketCount: bucketCount, plotWidth: plotWidth)
        guard isScrollable(bucketCount: bucketCount, plotWidth: plotWidth),
              index >= 0,
              index < bucketCount else {
            return clamped
        }
        let slot = minimumBarSlotWidth
        let left = CGFloat(index) * slot
        let right = left + slot
        let visibleLeft = clamped
        let visibleRight = clamped + plotWidth
        if left < visibleLeft {
            return clampedOffset(left - margin, bucketCount: bucketCount, plotWidth: plotWidth)
        }
        if right > visibleRight {
            let maxOff = maxOffset(bucketCount: bucketCount, plotWidth: plotWidth)
            return min(maxOff, max(0, right + margin - plotWidth))
        }
        return clamped
    }

    /// Ticked date indices visible in the current horizontal window. The count
    /// stays bounded by the plot width so large all-time series never create
    /// thousands of native text fields.
    static func visibleTickIndices(
        bucketCount: Int,
        plotWidth: CGFloat,
        offset: CGFloat,
        slot: CGFloat
    ) -> [Int] {
        guard bucketCount > 0, plotWidth > 0, slot > 0 else { return [] }
        let step = max(1, Int((xLabelTargetSpacing / slot).rounded()))
        let firstSlot = max(0, Int(floor((offset - slot) / slot)))
        let lastSlot = min(bucketCount - 1, Int(ceil((offset + plotWidth + slot) / slot)))
        guard firstSlot <= lastSlot else { return [] }
        var result: [Int] = []
        var idx = ((firstSlot + step - 1) / step) * step
        while idx <= lastSlot {
            result.append(idx)
            idx += step
        }
        if lastSlot == bucketCount - 1, result.last != bucketCount - 1 {
            if let last = result.last, (bucketCount - 1 - last) * Int(slot.rounded()) < 70 {
                result[result.count - 1] = bucketCount - 1
            } else {
                result.append(bucketCount - 1)
            }
        }
        return result
    }
}

/// Transparent document view that gives NSScrollView a full-width coordinate
/// space without backing it with a huge Metal drawable or layer tree.
final class ChartScrollDocumentView: NSView {
    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// NSScrollView that only accepts pointer interaction on its scroller; the
/// chart view above it owns hover, clicks, and keyboard focus and forwards
/// horizontal wheel events here so native rubber-band/momentum work.
final class ChartScrollContainer: NSScrollView {
    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let scroller = horizontalScroller, !scroller.isHidden else { return nil }
        let local = convert(point, from: superview)
        guard scroller.frame.width > 0, scroller.frame.intersects(bounds) else { return nil }
        if scroller.frame.contains(local) {
            return scroller
        }
        return nil
    }
}

/// Custom native NSScroller painted with the app's graphite/iris palette so
/// the horizontal indicator matches the dark editorial chrome instead of the
/// stock gray overlay knob.
final class GraphiteHorizontalScroller: NSScroller {
    private let knobTop = Theme.raspberrySoft
    private let knobBottom = Theme.raspberry
    private let trackColor = Theme.surfaceSubtle
    private let trackEdge = Theme.border

    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat {
        scrollerStyle == .overlay ? 12 : 12
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        let track = slotRect.insetBy(dx: 4, dy: 5)
        guard track.width > 1, track.height > 0 else { return }
        let path = NSBezierPath(roundedRect: track, xRadius: track.height * 0.5, yRadius: track.height * 0.5)
        trackColor.withAlphaComponent(0.85).setFill()
        path.fill()
        trackEdge.withAlphaComponent(0.45).setStroke()
        path.lineWidth = 0.75
        path.stroke()
    }

    override func drawKnob() {
        let raw = rect(for: .knob)
        var knob = raw
        // Very long custom ranges can make the proportional knob sub-pixel;
        // keep a minimum grabbable pill inside the track.
        let minimumWidth: CGFloat = 28
        if knob.width < minimumWidth, bounds.width > minimumWidth + 12 {
            knob.size.width = minimumWidth
            knob.origin.x = min(max(0, raw.origin.x), bounds.width - minimumWidth)
        }
        let rect = knob.insetBy(dx: 3, dy: 2.5)
        guard rect.width > 1, rect.height > 1 else { return }
        let radius = rect.height * 0.5
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        if let ctx = NSGraphicsContext.current?.cgContext,
           let gradient = CGGradient(
               colorsSpace: CGColorSpaceCreateDeviceRGB(),
               colors: [
                   knobTop.withAlphaComponent(0.92).cgColor,
                   knobBottom.withAlphaComponent(0.90).cgColor
               ] as CFArray,
               locations: [0, 1]
           ) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: rect.minX, y: rect.maxY),
                end: CGPoint(x: rect.minX, y: rect.minY),
                options: []
            )
        } else {
            knobTop.setFill()
            path.fill()
        }
        // Soft top highlight for a glassy native knob edge.
        let gloss = NSBezierPath(
            roundedRect: CGRect(
                x: rect.minX + 2,
                y: rect.minY + rect.height * 0.5,
                width: max(0, rect.width - 4),
                height: max(0, rect.height * 0.35)
            ),
            xRadius: radius * 0.4,
            yRadius: radius * 0.4
        )
        NSColor.white.withAlphaComponent(0.14).setFill()
        gloss.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Clips scrolling date labels to the plot viewport so labels slide naturally
/// under the sticky y-axis while never drawing over the left gutters.
final class ChartAxisClipView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }
}
